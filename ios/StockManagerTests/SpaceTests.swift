import XCTest
@testable import StockManager

/// Spaces (#208, part 2): switch, create, join, invite, leave, remove a member, and a space that went away.
/// The server is replayed by StubProtocol; account mode, already signed in.
@MainActor
final class SpaceTests: XCTestCase {

    private var defaults: UserDefaults!
    private var savedDefaults: UserDefaults!
    private var savedSession: URLSession!
    private var requests: [URLRequest] = []
    /// What GET /api/spaces returns; tests change it as the server would.
    private var spaces: [String] = []
    private var failPersonalItems = false
    private var failSpaceList = false
    private var removeSpaceAfterDeletingDish = false

    private static let token = String(repeating: "S", count: 43)
    private static let personal = #"{"id": 11, "kind": "personal", "name": "妈妈", "member_count": 1, "can_remove": true}"#
    private static let shared = #"{"id": 12, "kind": "shared", "name": "我家", "member_count": 2, "can_remove": true}"#

    private static var stubSession: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: config)
    }

    override func setUp() {
        super.setUp()
        savedDefaults = SavedAccounts.defaults
        savedSession = SavedAccounts.urlSession
        defaults = UserDefaults(suiteName: "SpaceTests")
        defaults.removePersistentDomain(forName: "SpaceTests")
        SavedAccounts.defaults = defaults
        SavedAccounts.urlSession = Self.stubSession
        spaces = [Self.personal, Self.shared]
        StubProtocol.handler = server
    }

    override func tearDown() {
        for a in SavedAccounts.all { SessionVault.remove(a.id) }
        defaults.removePersistentDomain(forName: "SpaceTests")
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

    private var server: (URLRequest) -> (Int, String) {
        { [unowned self] request in
            self.requests.append(request)
            let path = request.url!.path
            let method = request.httpMethod ?? "GET"
            let known = self.spaces.compactMap { s -> String? in
                (try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any])?["id"].map { "\($0)" }
            }
            if !AccountAPI.isAccountPath(path), let space = self.spaceHeader(request), !known.contains(space) {
                return (404, #"{"code": "space_not_found", "params": {}, "detail": "Space not found"}"#)
            }
            switch (method, path) {
            case ("GET", "/api/spaces") where self.failSpaceList,
                 ("GET", "/api/items") where self.failPersonalItems && self.spaceHeader(request) == "11":
                return (500, "{}")
            case ("GET", "/api/spaces"):
                return (200, "[" + self.spaces.joined(separator: ",") + "]")
            case ("POST", "/api/spaces"):
                let name = self.json(request)["name"] as? String ?? ""
                let created = #"{"id": 13, "kind": "shared", "name": "\#(name)", "member_count": 1, "can_remove": true}"#
                self.spaces.append(created)
                return (201, created)
            case ("POST", "/api/spaces/join"):
                guard self.json(request)["code"] as? String == "ABCD2345" else {
                    return (422, #"{"code": "invite_invalid", "params": {}, "detail": "Invalid"}"#)
                }
                let joined = #"{"id": 14, "kind": "shared", "name": "奶奶家", "member_count": 3, "can_remove": false}"#
                self.spaces.append(joined)
                return (200, joined)
            case ("POST", "/api/spaces/12/invites"):
                return (201, #"{"code": "WXYZ6789"}"#)
            case ("PATCH", "/api/spaces/12"):
                let name = self.json(request)["name"] as? String ?? ""
                return (200, Self.shared.replacingOccurrences(of: "我家", with: name))
            case ("POST", "/api/spaces/12/leave"):
                self.spaces.removeAll { $0 == Self.shared }
                return (204, "")
            case ("DELETE", "/api/spaces/12/members/5"):
                return (204, "")
            case ("GET", "/api/meals") where self.removeSpaceAfterDeletingDish && self.spaceHeader(request) == "12":
                return (200, #"""
                [{"id": 10, "date": "\#(APIDate.string(.now))", "slot": "lunch", "status": "planned", "note": null,
                  "created_by_member_id": 1, "created_at": "2026-12-13T00:00:00", "updated_at": "2026-12-13T00:00:00",
                  "entries": [{"id": 100, "position": 0, "recipe_id": null, "text": "米饭", "title": "米饭", "votes": []}]}]
                """#)
            case ("DELETE", "/api/meals/10/entries/100") where self.removeSpaceAfterDeletingDish:
                self.spaces.removeAll { $0 == Self.shared }
                return (204, "")
            case ("GET", "/api/members") where self.spaceHeader(request) == "12":
                return (200, #"""
                [{"id": 1, "name": "妈妈", "color": "#C0532E", "archived": false, "position": 0, "has_pin": false,
                  "created_at": null, "updated_at": null, "archived_at": null},
                 {"id": 5, "name": "爸爸", "color": "#3F7AA6", "archived": false, "position": 1, "has_pin": false,
                  "created_at": null, "updated_at": null, "archived_at": null}]
                """#)
            default:
                return ServerModeTests.household(request)
            }
        }
    }

    private func signedIn(space: Int) async throws -> AppStore {
        let a = SavedAccount(serverURL: "http://stub.local/api", accountID: 42, email: "mom@example.com", displayName: "妈妈", lastSpaceID: space)
        SavedAccounts.upsert(a)
        SessionVault.save(Self.token, for: a.id)
        let store = AppStore()
        try await store.openAccount(a)
        requests = []
        return store
    }

    // MARK: Switch

    func testSpacesListThePersonalSpaceFirstAndSwitchingSendsTheNewSpace() async throws {
        spaces = [Self.shared, Self.personal]
        let store = try await signedIn(space: 12)
        XCTAssertEqual(store.orderedSpaces.map(\.id), [11, 12])
        XCTAssertEqual(store.family?.name, "我家")

        await store.switchSpace(to: 11)
        XCTAssertEqual(store.server?.spaceID, 11)
        XCTAssertEqual(store.currentSpace?.name, "妈妈")
        XCTAssertEqual(store.family?.name, "妈妈")
        XCTAssertEqual(store.phase, .main)
        let items = try XCTUnwrap(requests.first { $0.url?.path == "/api/items" })
        XCTAssertEqual(spaceHeader(items), "11")
        XCTAssertFalse(requests.contains { $0.url?.path.hasPrefix("/api/auth/") == true }, "no sign-in")
        XCTAssertEqual(SavedAccounts.all.first?.lastSpaceID, 11, "the last space is remembered for the account")
    }

    func testPendingWritesGoToTheOldSpaceBeforeSwitching() async throws {
        let store = try await signedIn(space: 12)
        var wroteTo: Int?
        store.enqueue("测试") { client, _ in
            try await Task.sleep(nanoseconds: 50_000_000)
            wroteTo = client.spaceID
        }
        await store.switchSpace(to: 11)
        XCTAssertEqual(wroteTo, 12)
        XCTAssertEqual(store.server?.spaceID, 11)
    }

    func testSwitchingToAnotherSpaceResolvesTheMemberThere() async throws {
        let store = try await signedIn(space: 11)
        await store.switchSpace(to: 12)
        XCTAssertEqual(store.familyMembers.map(\.name), ["妈妈", "爸爸"])
        XCTAssertEqual(store.me?.name, "妈妈", "the account's own member, by display name")
        XCTAssertEqual(SavedAccounts.all.first?.memberIDs[12], 1)
    }

    // MARK: Create, join, invite, rename

    func testCreateASharedSpaceAndOpenIt() async throws {
        let store = try await signedIn(space: 11)
        try await store.createSpace(name: "我们家")
        let create = try XCTUnwrap(requests.first { $0.url?.path == "/api/spaces" && $0.httpMethod == "POST" })
        XCTAssertEqual(json(create)["name"] as? String, "我们家")
        XCTAssertNil(spaceHeader(create))
        XCTAssertEqual(store.server?.spaceID, 13)
        XCTAssertEqual(store.family?.name, "我们家")
    }

    func testJoinWithACodeAndOpenTheSpace() async throws {
        let store = try await signedIn(space: 11)
        try await store.joinSpace(code: " ABCD2345\n")
        XCTAssertEqual(store.server?.spaceID, 14)
        XCTAssertEqual(store.currentSpace?.name, "奶奶家")

        do { try await store.joinSpace(code: "NOPE2345"); XCTFail("expected invite_invalid") }
        catch { XCTAssertEqual(error.localizedDescription, "邀请码不对、已过期或已经用过了") }
        XCTAssertEqual(store.server?.spaceID, 14, "a wrong code stays in the current space")
    }

    func testInviteCodeAndRename() async throws {
        let store = try await signedIn(space: 12)
        let code = try await store.inviteCode()
        XCTAssertEqual(code, "WXYZ6789")
        XCTAssertNil(spaceHeader(try XCTUnwrap(requests.first { $0.url?.path == "/api/spaces/12/invites" })))

        try await store.renameCurrentSpace("周家")
        XCTAssertEqual(store.currentSpace?.name, "周家")
        XCTAssertEqual(store.family?.name, "周家")
    }

    // MARK: Leave and remove

    func testLeavingASharedSpaceOpensThePersonalSpace() async throws {
        let store = try await signedIn(space: 12)
        try await store.leaveCurrentSpace()
        XCTAssertTrue(requests.contains { $0.url?.path == "/api/spaces/12/leave" && $0.httpMethod == "POST" })
        XCTAssertEqual(store.server?.spaceID, 11)
        XCTAssertEqual(store.spaces.map(\.id), [11])
        XCTAssertNil(SavedAccounts.all.first?.memberIDs[12])
    }

    /// 离开后就不是成员了，「正在用」的提示（#282）要先去掉
    func testLeavingReleasesWhatIsInUseFirst() async throws {
        let store = try await signedIn(space: 12)
        let cook = CookSession(key: "k", title: "菜", meal: nil, portions: [CookPortion(recipeID: UUID())])
        store.cookSessions = [cook]
        store.cookSessions[0].holdsDueAt = .distantFuture
        try await store.leaveCurrentSpace()
        let paths = requests.map { "\($0.httpMethod!) \($0.url!.path)" }
        let release = try XCTUnwrap(paths.firstIndex(of: "DELETE /api/stock-holds/\(cook.cookID.uuidString.lowercased())"))
        XCTAssertLessThan(release, try XCTUnwrap(paths.firstIndex(of: "POST /api/spaces/12/leave")))
        XCTAssertEqual(spaceHeader(requests[release]), "12")
    }

    func testRemovingAMemberSendsTheAuthKey() async throws {
        let store = try await signedIn(space: 12)
        let dad = try XCTUnwrap(store.familyMembers.first { $0.name == "爸爸" })
        let keys = try AuthKeys.derive(password: "密码 pässwörd", salt: Base64URL.decode("AAECAwQFBgcICQoLDA0ODw")!, iterations: 1000)
        try await store.removeSpaceMember(dad, keys: keys)
        let remove = try XCTUnwrap(requests.first { $0.httpMethod == "DELETE" })
        XCTAssertEqual(remove.url?.path, "/api/spaces/12/members/5")
        XCTAssertEqual(json(remove)["auth_key"] as? String, keys.authKeyText)
        XCTAssertNil(spaceHeader(remove))
    }

    // MARK: A space that went away

    func testARememberedSpaceThatIsGoneOpensThePersonalSpace() async throws {
        let store = try await signedIn(space: 99)
        XCTAssertEqual(store.phase, .main)
        XCTAssertEqual(store.server?.spaceID, 11)
        XCTAssertEqual(SavedAccounts.all.first?.lastSpaceID, 11)
    }

    func testRemovedFromTheCurrentSpaceOnAnotherDevice() async throws {
        let store = try await signedIn(space: 12)
        spaces.removeAll { $0 == Self.shared }
        await store.refreshFromServer()
        XCTAssertEqual(store.server?.spaceID, 11)
        XCTAssertEqual(store.toast?.text, "你已不在「我家」里了")
    }

    func testQueuedWriteDetectingRemovalOpensPersonalSpaceWithoutSigningOut() async throws {
        let store = try await signedIn(space: 12)
        spaces.removeAll { $0 == Self.shared }
        store.enqueue("write") { client, _ in try await client.deleteItem(7) }
        await store.waitForPendingWrites()
        XCTAssertEqual(store.server?.spaceID, 11)
        XCTAssertEqual(store.phase, .main)
        XCTAssertNil(store.reloginAccount)
        XCTAssertNil(store.banner)
        XCTAssertEqual(store.toast?.text, "你已不在「我家」里了")
    }

    func testLastDishReadDetectingSpaceRemovalOpensPersonalSpace() async throws {
        removeSpaceAfterDeletingDish = true
        let store = try await signedIn(space: 12)
        let dish = try XCTUnwrap(store.todayMeal(.lunch)?.dishes.first)
        store.removeDish(dish.id)
        await store.waitForPendingWrites()

        XCTAssertTrue(requests.contains { $0.httpMethod == "GET" && $0.url?.path == "/api/meals/10" })
        XCTAssertEqual(store.server?.spaceID, 11)
        XCTAssertEqual(store.phase, .main)
        XCTAssertNil(store.banner)
    }

    func testFailedPersonalSpaceRecoveryReturnsToAuthAndCanReopen() async throws {
        let store = try await signedIn(space: 12)
        let accountID = try XCTUnwrap(store.signedInAccount?.id)
        spaces.removeAll { $0 == Self.shared }
        failPersonalItems = true

        store.enqueue("write") { client, _ in try await client.deleteItem(7) }
        await store.waitForPendingWrites()

        XCTAssertEqual(store.phase, .auth)
        XCTAssertNil(store.server)
        XCTAssertNil(store.signedInAccount)
        XCTAssertEqual(store.reloginAccount?.id, accountID)
        XCTAssertEqual(store.reloginAccount?.lastSpaceID, 11)
        XCTAssertFalse(store.isChangingServerContext)
        XCTAssertEqual(store.toast?.text, "没能打开这个空间：请求失败（500）")
        XCTAssertEqual(store.toast?.isError, true)

        let saved = try XCTUnwrap(SavedAccounts.all.first { $0.id == accountID })
        XCTAssertTrue(saved.hasSession)
        XCTAssertEqual(saved.lastSpaceID, 11)
        failPersonalItems = false
        requests = []
        try await store.openAccount(saved)
        XCTAssertEqual(store.phase, .main)
        XCTAssertEqual(store.server?.spaceID, 11)
        XCTAssertNil(store.reloginAccount)
        XCTAssertFalse(requests.contains { spaceHeader($0) == "12" })
    }

    func testFailedSpaceListDuringRecoveryLeavesCurrentSpaceConnected() async throws {
        let store = try await signedIn(space: 12)
        let accountID = try XCTUnwrap(store.signedInAccount?.id)
        spaces.removeAll { $0 == Self.shared }
        failSpaceList = true

        store.enqueue("write") { client, _ in try await client.deleteItem(7) }
        await store.waitForPendingWrites()

        XCTAssertEqual(store.phase, .main)
        XCTAssertEqual(store.server?.spaceID, 12)
        XCTAssertEqual(store.signedInAccount?.id, accountID)
        XCTAssertEqual(SavedAccounts.current?.lastSpaceID, 12)
        XCTAssertNil(store.reloginAccount)
        XCTAssertFalse(store.isChangingServerContext)
        XCTAssertEqual(store.toast?.text, "没能打开这个空间：请求失败（500）")
        XCTAssertEqual(store.toast?.isError, true)
    }

    func testRemovalDiscardsTheRestOfTheQueueAndRecoversOnce() async throws {
        let store = try await signedIn(space: 12)
        spaces.removeAll { $0 == Self.shared }
        for id in [7, 8, 9] {
            store.enqueue("write") { client, _ in try await client.deleteItem(id) }
        }
        await store.waitForPendingWrites()
        let writes = requests.filter { $0.httpMethod == "DELETE" }
        XCTAssertEqual(writes.map { $0.url?.path }, ["/api/items/7"])
        XCTAssertEqual(writes.compactMap(spaceHeader), ["12"])
        let personalLoads = requests.filter { $0.url?.path == "/api/items" && spaceHeader($0) == "11" }
        XCTAssertEqual(personalLoads.count, 1)
        XCTAssertNil(store.banner)
        XCTAssertEqual(store.toast?.text, "你已不在「我家」里了")
    }

    func testSpaceMemberIDReplacesARememberedMemberDuringRefresh() async throws {
        let store = try await signedIn(space: 12)
        XCTAssertEqual(store.currentMemberID, RemoteID.uuid(.member, 1))
        spaces = [Self.personal, Self.shared.replacingOccurrences(of: "}", with: #", "member_id": 5}"#)]
        await store.refreshFromServer()
        XCTAssertEqual(store.currentMemberID, RemoteID.uuid(.member, 5))
        XCTAssertEqual(store.signedInAccount?.memberIDs[12], 5)
        XCTAssertEqual(SavedAccounts.all.first?.memberIDs[12], 5)
    }

    func testLegacySpaceUsesNameMatchingWithoutRememberingAGuess() async throws {
        let store = try await signedIn(space: 11)
        let id = try XCTUnwrap(store.signedInAccount?.id)
        SavedAccounts.update(id) { $0.displayName = "改名后" }
        store.signedInAccount?.displayName = "改名后"
        await store.switchSpace(to: 12)
        XCTAssertEqual(store.currentMemberID, RemoteID.uuid(.member, 1))
        XCTAssertNil(store.signedInAccount?.memberIDs[12])
        XCTAssertNil(SavedAccounts.all.first?.memberIDs[12])

        store.accountRenamed("爸爸")
        await store.switchSpace(to: 11)
        await store.switchSpace(to: 12)
        XCTAssertEqual(store.currentMemberID, RemoteID.uuid(.member, 5))
        XCTAssertEqual(SavedAccounts.all.first?.memberIDs[12], 5)
    }
}
