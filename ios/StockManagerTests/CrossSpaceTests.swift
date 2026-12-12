import XCTest
@testable import StockManager

/// Copy and move between spaces (#208, part 3), and the `moved` item status.
/// The server is replayed by StubProtocol; account mode, signed in to the shared space 12.
@MainActor
final class CrossSpaceTests: XCTestCase {

    private var defaults: UserDefaults!
    private var savedDefaults: UserDefaults!
    private var savedSession: URLSession!
    private var requests: [URLRequest] = []
    /// The eggs (item 7) as the server has them now.
    private var eggs = (quantity: 6.0, status: "active")
    /// Answer for POST /api/items/7/move when set.
    private var moveFailure: (Int, String)?

    private static let token = String(repeating: "C", count: 43)
    private static let category = #"{"id": 9, "name": "蔬菜", "slug": "veg", "parent_id": 1, "recipe_usage": "always", "is_system": true, "sort_order": 0}"#

    private static var stubSession: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: config)
    }

    override func setUp() {
        super.setUp()
        savedDefaults = SavedAccounts.defaults
        savedSession = SavedAccounts.urlSession
        defaults = UserDefaults(suiteName: "CrossSpaceTests")
        defaults.removePersistentDomain(forName: "CrossSpaceTests")
        SavedAccounts.defaults = defaults
        SavedAccounts.urlSession = Self.stubSession
        StubProtocol.handler = server
    }

    override func tearDown() {
        for a in SavedAccounts.all { SessionVault.remove(a.id) }
        defaults.removePersistentDomain(forName: "CrossSpaceTests")
        SavedAccounts.defaults = savedDefaults
        SavedAccounts.urlSession = savedSession
        StubProtocol.handler = nil
        super.tearDown()
    }

    private func json(_ request: URLRequest) -> [String: Any] {
        let data = request.bodyStreamData ?? request.httpBody ?? Data()
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func spaceHeader(_ request: URLRequest) -> String? { request.value(forHTTPHeaderField: "X-Space-Id") }

    private func item(id: Int, name: String, quantity: Double, location: String, status: String) -> String {
        #"""
        {"id": \#(id), "name": "\#(name)", "category_id": 9, "category": \#(Self.category), "owner": "", "owner_member_id": null,
         "purchase_date": "2026-11-27", "quantity_value": \#(quantity), "quantity_unit": "个", "location": "\#(location)",
         "unopened_expiration_date": "\#(ServerModeTests.freshUntil)", "opened_expiration_date": null, "opened_date": null,
         "current_expiration_date": "\#(ServerModeTests.freshUntil)", "status": "\#(status)", "notes": null,
         "created_at": null, "updated_at": null}
        """#
    }

    private var server: (URLRequest) -> (Int, String) {
        { [unowned self] request in
            self.requests.append(request)
            let path = request.url!.path
            switch (request.httpMethod ?? "GET", path, self.spaceHeader(request)) {
            case ("GET", "/api/items", "11"):
                // The personal space: two things in 柜子, one in 冰箱
                return (200, "[" + [
                    self.item(id: 21, name: "大米", quantity: 1, location: "柜子", status: "active"),
                    self.item(id: 22, name: "面条", quantity: 2, location: "柜子", status: "active"),
                    self.item(id: 23, name: "牛奶", quantity: 1, location: "冰箱", status: "active"),
                    self.item(id: 24, name: "移走的", quantity: 0, location: "阳台", status: "moved"),
                ].joined(separator: ",") + "]")
            case ("GET", "/api/items", _):
                return (200, "[" + self.item(id: 7, name: "鸡蛋", quantity: self.eggs.quantity, location: "冰箱", status: self.eggs.status) + "]")
            case ("GET", "/api/members", "11"):
                return (200, #"""
                [{"id": 31, "name": "妈妈", "color": "#C0532E", "archived": false, "position": 0, "has_pin": false},
                 {"id": 32, "name": "旧的", "color": "#3F7AA6", "archived": true, "position": 1, "has_pin": false}]
                """#)
            case ("POST", "/api/items/7/move", _):
                if let failure = self.moveFailure { return failure }
                let body = self.json(request)
                let moved = (body["quantity_value"] as? Double) ?? self.eggs.quantity
                self.eggs.quantity -= moved
                if self.eggs.quantity == 0 { self.eggs.status = "moved" }
                return (201, self.item(id: 40, name: "鸡蛋", quantity: moved, location: body["location"] as? String ?? "", status: "active"))
            case ("POST", "/api/recipes/359/copy", _):
                var copy = URLRequest(url: URL(string: "http://stub.local/api/recipes/359")!)
                copy.httpMethod = "GET"
                return ServerModeTests.household(copy)
            default:
                return ServerModeTests.household(request)
            }
        }
    }

    private func signedIn() async throws -> AppStore {
        let a = SavedAccount(serverURL: "http://stub.local/api", accountID: 42, email: "mom@example.com", displayName: "妈妈", lastSpaceID: 12)
        SavedAccounts.upsert(a)
        SessionVault.save(Self.token, for: a.id)
        let store = AppStore()
        try await store.openAccount(a)
        requests = []
        return store
    }

    private var eggsID: UUID { RemoteID.uuid(.item, 7) }

    // MARK: moved

    func testMovedStatusDecodesAndCountsAsGone() throws {
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(API.ItemStatus.self, from: Data(#""moved""#.utf8)), .moved)
        XCTAssertTrue(API.ItemStatus.moved.isGone)
        XCTAssertTrue(API.ItemStatus.consumed.isGone)
        XCTAssertFalse(API.ItemStatus.expired.isGone)
    }

    func testAMovedItemIsNotShownAsStock() async throws {
        eggs = (0, "moved")
        let store = try await signedIn()
        XCTAssertNil(store.item(eggsID), "a moved item is only a past purchase")
        XCTAssertTrue(store.items.isEmpty)
    }

    // MARK: Spaces to pick

    func testTheOnlyTargetsAreTheAccountsOtherSpaces() async throws {
        let store = try await signedIn()
        XCTAssertEqual(store.otherSpaces.map(\.id), [11])
    }

    // MARK: Copy a recipe

    func testCopyingARecipeAsksTheCurrentSpaceToWriteIntoTheTarget() async throws {
        let store = try await signedIn()
        let personal = try XCTUnwrap(store.otherSpaces.first)
        await store.copyRecipe(RemoteID.uuid(.recipe, 359), to: personal)

        let copy = try XCTUnwrap(requests.first { $0.url?.path == "/api/recipes/359/copy" })
        XCTAssertEqual(copy.httpMethod, "POST")
        XCTAssertEqual(spaceHeader(copy), "12", "sent from the space the recipe is in")
        XCTAssertEqual(json(copy)["target_space_id"] as? Int, 11)
        XCTAssertEqual(store.toast?.text, "已复制到「妈妈」")
        XCTAssertEqual(store.toast?.isError, false)
        XCTAssertEqual(store.server?.spaceID, 12, "copying does not switch space")
    }

    func testARecipeNotOnTheServerYetIsNotCopied() async throws {
        let store = try await signedIn()
        let personal = try XCTUnwrap(store.otherSpaces.first)
        await store.copyRecipe(UUID(), to: personal)
        XCTAssertFalse(requests.contains { $0.url?.path.hasSuffix("/copy") == true })
        XCTAssertEqual(store.toast?.isError, true)
    }

    // MARK: Move stock

    func testMovingPartOfAnItemSendsTheChoicesAndKeepsTheRest() async throws {
        let store = try await signedIn()
        try await store.moveItem(eggsID, to: 11, quantity: 2, location: "柜子", categoryID: 30, ownerID: 31)

        let move = try XCTUnwrap(requests.first { $0.url?.path == "/api/items/7/move" })
        XCTAssertEqual(spaceHeader(move), "12")
        let body = json(move)
        XCTAssertEqual(body["target_space_id"] as? Int, 11)
        XCTAssertEqual(body["quantity_value"] as? Double, 2)
        XCTAssertEqual(body["location"] as? String, "柜子")
        XCTAssertEqual(body["category_id"] as? Int, 30)
        XCTAssertEqual(body["owner_member_id"] as? Int, 31)
        XCTAssertEqual(store.item(eggsID)?.quantity, 4, "the rest stays here after the refresh")
    }

    func testMovingEverythingLeavesOnlyThePurchaseRecord() async throws {
        let store = try await signedIn()
        try await store.moveItem(eggsID, to: 11, quantity: nil, location: "冰箱", categoryID: nil, ownerID: nil)

        let body = json(try XCTUnwrap(requests.first { $0.url?.path == "/api/items/7/move" }))
        XCTAssertNil(body["quantity_value"], "no quantity moves all of it")
        XCTAssertNil(body["category_id"], "the server matches the category")
        XCTAssertNil(body["owner_member_id"])
        XCTAssertNil(store.item(eggsID))
    }

    func testAFailedMoveShowsTheServerReason() async throws {
        moveFailure = (409, #"{"code": "item_not_movable", "params": {}, "detail": "Item is already consumed or moved"}"#)
        let store = try await signedIn()
        do {
            try await store.moveItem(eggsID, to: 11, quantity: 1, location: "冰箱", categoryID: nil, ownerID: nil)
            XCTFail("expected the move to fail")
        } catch {
            XCTAssertEqual(error.localizedDescription, "这件已经用完或移走了")
        }
        XCTAssertEqual(store.item(eggsID)?.quantity, 6)
    }

    func testMoveOptionsComeFromTheTargetSpace() async throws {
        let store = try await signedIn()
        let options = try await store.moveTargetOptions(space: 11)

        for path in ["/api/categories", "/api/members", "/api/items"] {
            let r = try XCTUnwrap(requests.first { $0.url?.path == path }, path)
            XCTAssertEqual(spaceHeader(r), "11", path)
        }
        XCTAssertEqual(options.categories.map(\.name), ["食品 · 蔬菜", "食品 · 未细分"])
        XCTAssertEqual(options.categories.map(\.id), [9, 1])
        XCTAssertEqual(options.members.map(\.name), ["妈妈"], "archived members are left out")
        XCTAssertEqual(options.locations, ["柜子", "冰箱"], "most used first; moved stock does not count")
        XCTAssertEqual(store.server?.spaceID, 12, "reading the target does not switch space")
    }

    func testAllUsesTheLatestAvailableQuantityWithoutSendingANumber() throws {
        let selection = MoveAmount.all
        for quantity in [0.25, 1.25, 0.04, 0.333, 8] {
            XCTAssertNil(try selection.request(available: quantity), "available: \(quantity)")
        }
    }

    func testHalfRoundsToThreePlacesAndNeverRoundsSmallestAmountToZero() throws {
        for (available, expected) in [(0.25, 0.125), (1.25, 0.625), (0.04, 0.02), (0.333, 0.167), (7, 3.5)] {
            XCTAssertEqual(try MoveAmount.half(of: available).request(available: available), expected)
        }
        XCTAssertNil(try MoveAmount.half(of: 0.001).request(available: 0.001))
    }

    func testManualQuantityKeepsPrecisionAndTreatsExactMatchAsAll() throws {
        XCTAssertEqual(try MoveAmount.partial(0.04).request(available: 0.25), 0.04)
        XCTAssertEqual(try MoveAmount.partial(0.333).request(available: 1.25), 0.333)
        XCTAssertNil(try MoveAmount.partial(0.333).request(available: 0.333))
        XCTAssertEqual(try MoveAmount.partial(2).request(available: 4), 2)
    }

    func testManualQuantityAboveLatestLimitOrBelowMinimumIsRejected() {
        XCTAssertThrowsError(try MoveAmount.partial(2.001).request(available: 2)) {
            XCTAssertEqual($0 as? MoveAmount.ValidationError, .aboveAvailable)
        }
        XCTAssertThrowsError(try MoveAmount.partial(0.251).request(available: 0.25)) {
            XCTAssertEqual($0 as? MoveAmount.ValidationError, .aboveAvailable)
        }
        XCTAssertThrowsError(try MoveAmount.partial(0).request(available: 0.333)) {
            XCTAssertEqual($0 as? MoveAmount.ValidationError, .invalid)
        }
    }
}
