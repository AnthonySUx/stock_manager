import XCTest
@testable import StockManager

/// Recently deleted (#208, part 4): list, restore, and 撤销 that restores from the trash.
/// The server is replayed by StubProtocol; account mode, signed in to the shared space 12.
@MainActor
final class TrashTests: XCTestCase {

    private var defaults: UserDefaults!
    private var savedDefaults: UserDefaults!
    private var savedSession: URLSession!
    private var requests: [URLRequest] = []
    private var eggsDeleted = false
    private var recipeDeleted = false
    private var trashEntries = #"""
    [{"type": "item", "id": 7, "title": "鸡蛋", "deleted_at": "2026-12-12T03:00:00", "deleted_by_member_id": 1, "deleted_by_member_name": "妈妈"},
     {"type": "meal", "id": 4, "title": "2026-12-11 dinner", "deleted_at": "2026-12-11T10:30:00.123456", "deleted_by_member_id": null, "deleted_by_member_name": null},
     {"type": "future_kind", "id": 9, "title": "新东西", "deleted_at": "2026-12-01T00:00:00", "deleted_by_member_id": null, "deleted_by_member_name": null}]
    """#
    private var restoreFailure: (Int, String)?

    private static let token = String(repeating: "T", count: 43)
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
        defaults = UserDefaults(suiteName: "TrashTests")
        defaults.removePersistentDomain(forName: "TrashTests")
        SavedAccounts.defaults = defaults
        SavedAccounts.urlSession = Self.stubSession
        StubProtocol.handler = server
    }

    override func tearDown() {
        for a in SavedAccounts.all { SessionVault.remove(a.id) }
        defaults.removePersistentDomain(forName: "TrashTests")
        SavedAccounts.defaults = savedDefaults
        SavedAccounts.urlSession = savedSession
        StubProtocol.handler = nil
        super.tearDown()
    }

    private func spaceHeader(_ request: URLRequest) -> String? { request.value(forHTTPHeaderField: "X-Space-Id") }

    private var eggs: String {
        #"""
        {"id": 7, "name": "鸡蛋", "category_id": 9, "category": \#(Self.category), "owner": "", "owner_member_id": null,
         "purchase_date": "2026-11-27", "quantity_value": 6, "quantity_unit": "个", "location": "冰箱",
         "unopened_expiration_date": "\#(ServerModeTests.freshUntil)", "opened_expiration_date": null, "opened_date": null,
         "current_expiration_date": "\#(ServerModeTests.freshUntil)", "status": "active", "notes": null,
         "created_at": null, "updated_at": null}
        """#
    }

    private var server: (URLRequest) -> (Int, String) {
        { [unowned self] request in
            self.requests.append(request)
            switch (request.httpMethod ?? "GET", request.url!.path) {
            case ("GET", "/api/items"):
                return (200, self.eggsDeleted ? "[]" : "[" + self.eggs + "]")
            case ("DELETE", "/api/items/7"):
                self.eggsDeleted = true
                return (200, #"{"message": "Item deleted"}"#)
            case ("GET", "/api/recipes") where !self.recipeDeleted:
                // A recipe of the user's own: built-in recipes can only be hidden, not deleted
                let (status, body) = ServerModeTests.household(request)
                return (status, body
                    .replacingOccurrences(of: #""id": 359, "source_type": "howtocook""#, with: #""id": 500, "source_type": "user""#)
                    .replacingOccurrences(of: #""is_user_created": false"#, with: #""is_user_created": true"#))
            case ("GET", "/api/recipes"):
                return (200, "[]")
            case ("DELETE", "/api/recipes/500"):
                self.recipeDeleted = true
                return (200, #"{"message": "Recipe deleted"}"#)
            case ("GET", "/api/trash"):
                return (200, self.trashEntries)
            case ("POST", let path) where path.hasPrefix("/api/trash/"):
                if let failure = self.restoreFailure { return failure }
                if path == "/api/trash/item/7/restore" { self.eggsDeleted = false }
                if path == "/api/trash/recipe/500/restore" { self.recipeDeleted = false }
                return (200, #"{"message": "Record restored"}"#)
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

    /// 撤销 starts its own task: wait until a request with this path has gone out and the store is idle.
    private func waitFor(_ path: String, in store: AppStore) async throws {
        for _ in 0..<100 where !requests.contains(where: { $0.url?.path == path }) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        await store.waitForPendingWrites()
        try await Task.sleep(nanoseconds: 50_000_000)
    }

    private var eggsID: UUID { RemoteID.uuid(.item, 7) }

    // MARK: List

    func testTheTrashListsEveryTypeAndReadsUTC() async throws {
        let store = try await signedIn()
        let entries = try await store.loadTrash()

        let get = try XCTUnwrap(requests.first { $0.url?.path == "/api/trash" })
        XCTAssertEqual(spaceHeader(get), "12", "the trash belongs to the current space")
        XCTAssertEqual(entries.map(\.title), ["鸡蛋", "2026-12-11 dinner", "新东西"])
        XCTAssertEqual(entries.map(\.kind), [.item, .meal, nil], "an unknown type is still listed")
        XCTAssertEqual(entries[0].deletedByMemberName, "妈妈")
        XCTAssertEqual(entries[0].deletedDate, ISO8601DateFormatter().date(from: "2026-12-12T03:00:00Z"), "the server sends UTC without a zone")
        XCTAssertNotNil(entries[1].deletedDate, "fractional seconds are read too")
    }

    func testOnlyAccountModeHasATrash() async throws {
        XCTAssertNil(AppStore().restorableHint, "demo data has no 最近删除")
        let store = try await signedIn()
        XCTAssertTrue(store.hasTrash)
        XCTAssertEqual(store.restorableHint, "30 天内可以在 设置 › 最近删除 里恢复")
    }

    // MARK: Restore

    func testRestoringPostsTheTypeAndIdAndReloads() async throws {
        eggsDeleted = true
        let store = try await signedIn()
        XCTAssertNil(store.item(eggsID))
        let entries = try await store.loadTrash()
        let entry = try XCTUnwrap(entries.first)
        try await store.restoreTrash(entry)

        let post = try XCTUnwrap(requests.first { $0.url?.path == "/api/trash/item/7/restore" })
        XCTAssertEqual(post.httpMethod, "POST")
        XCTAssertEqual(spaceHeader(post), "12")
        XCTAssertNotNil(store.item(eggsID), "the space reloads with the restored item")
        XCTAssertEqual(store.toast?.text, "已恢复「鸡蛋」")
    }

    func testAMealIsRestoredByItsServerType() async throws {
        let store = try await signedIn()
        let entries = try await store.loadTrash()
        let meal = try XCTUnwrap(entries.first { $0.kind == .meal })
        try await store.restoreTrash(meal)
        XCTAssertTrue(requests.contains { $0.url?.path == "/api/trash/meal/4/restore" })
    }

    func testARestoreThatIsGoneSaysSo() async throws {
        restoreFailure = (404, #"{"code": "trash_not_found", "params": {}, "detail": "Not found"}"#)
        let store = try await signedIn()
        let entries = try await store.loadTrash()
        let entry = try XCTUnwrap(entries.first)
        do {
            try await store.restoreTrash(entry)
            XCTFail("expected the restore to fail")
        } catch {
            XCTAssertEqual(error.localizedDescription, "这条已经恢复过，或者已经彻底删除了")
        }
    }

    // MARK: Undo

    func testUndoAfterDeletingStockRestoresTheSameItem() async throws {
        let store = try await signedIn()
        let id = eggsID
        XCTAssertTrue(store.commit("删除", toast: nil) { store.deleteItem(id) })
        let undo = try XCTUnwrap(store.toast?.action)
        undo.run()
        try await waitFor("/api/trash/item/7/restore", in: store)

        let paths = requests.map { "\($0.httpMethod ?? "") \($0.url!.path)" }
        let delete = try XCTUnwrap(paths.firstIndex(of: "DELETE /api/items/7"))
        let restore = try XCTUnwrap(paths.firstIndex(of: "POST /api/trash/item/7/restore"))
        XCTAssertLessThan(delete, restore, "the delete reaches the server first")
        XCTAssertFalse(paths.contains("POST /api/items"), "no new copy is created")
        XCTAssertNotNil(store.item(eggsID))
        XCTAssertEqual(store.toast?.text, "已恢复「鸡蛋」")
    }

    func testUndoAfterDiscardingExpiredStockRestoresTheSameItem() async throws {
        let store = try await signedIn()
        let id = eggsID
        XCTAssertTrue(store.commit("扔掉 鸡蛋", toast: nil) { store.discardExpired(id) })
        let undo = try XCTUnwrap(store.toast?.action)
        undo.run()
        try await waitFor("/api/trash/item/7/restore", in: store)

        let paths = requests.map { "\($0.httpMethod ?? "") \($0.url!.path)" }
        let delete = try XCTUnwrap(paths.firstIndex(of: "DELETE /api/items/7"))
        let restore = try XCTUnwrap(paths.firstIndex(of: "POST /api/trash/item/7/restore"))
        XCTAssertLessThan(delete, restore, "the delete reaches the server first")
        XCTAssertFalse(paths.contains("POST /api/items"), "no new copy is created")
        XCTAssertNotNil(store.item(eggsID))
        XCTAssertEqual(store.toast?.text, "已恢复「鸡蛋」")
    }

    func testUndoAfterDeletingARecipeRestoresIt() async throws {
        let store = try await signedIn()
        let recipe = RemoteID.uuid(.recipe, 500)
        XCTAssertTrue(store.commit("删除菜谱", toast: nil) { store.deleteRecipe(recipe) })
        try XCTUnwrap(store.toast?.action).run()
        try await waitFor("/api/trash/recipe/500/restore", in: store)

        let paths = requests.map { "\($0.httpMethod ?? "") \($0.url!.path)" }
        XCTAssertTrue(paths.contains("DELETE /api/recipes/500"))
        XCTAssertTrue(paths.contains("POST /api/trash/recipe/500/restore"))
        XCTAssertNotNil(store.recipes.first { $0.id == recipe }, "the list reloads with the recipe")
    }
}
