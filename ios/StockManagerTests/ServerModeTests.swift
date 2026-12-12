import XCTest
@testable import StockManager

/// 连服务器时的加载、成员 PIN 校验和写入拦截。服务器用 StubProtocol 按路径回放真实格式的 JSON。
@MainActor
final class ServerModeTests: XCTestCase {

    static func client() -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return APIClient(baseURL: URL(string: "http://stub.local/api")!, token: "t0ken", session: URLSession(configuration: config))
    }

    /// 测试跑在 App 里、和 App 共用 UserDefaults：先存下真正记住的成员，测完放回去
    private var savedMember: Any?

    override func setUp() {
        super.setUp()
        savedMember = UserDefaults.standard.object(forKey: "server.memberID")
        UserDefaults.standard.removeObject(forKey: "server.memberID")
    }

    override func tearDown() {
        StubProtocol.handler = nil
        UserDefaults.standard.set(savedMember, forKey: "server.memberID")
        super.tearDown()
    }

    private static let category = #"{"id": 9, "name": "蔬菜", "slug": "veg", "parent_id": 1, "recipe_usage": "always", "is_system": true, "sort_order": 0}"#

    /// Thirty days from today. A fixed date made this stock expire on 2026-12-10, and with it every test
    /// that matches or deducts the eggs (explore ideas, Japanese tomato).
    static var freshUntil: String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date().addingTimeInterval(30 * 86_400))
    }

    /// 一个最小的家庭服务器：2 个成员（一个归档）、1 件库存、1 条待买、2 道菜
    static func household(_ req: URLRequest) -> (Int, String) {
        let path = req.url!.path
        switch path {
        case "/api/members":
            return (200, #"""
            [{"id": 1, "name": "妈妈", "color": "#C0532E", "archived": false, "position": 0, "has_pin": true,
              "created_at": "2026-11-29T00:00:00", "updated_at": "2026-11-29T00:00:00", "archived_at": null},
             {"id": 2, "name": "旧成员", "color": "#3F7AA6", "archived": true, "position": 1, "has_pin": false,
              "created_at": "2026-11-29T00:00:00", "updated_at": "2026-11-29T00:00:00", "archived_at": "2026-11-29T00:00:00"}]
            """#)
        case "/api/categories":
            return (200, #"[{"id": 1, "name": "食品", "slug": "food", "parent_id": null, "recipe_usage": "conditional", "is_system": true, "sort_order": 0, "children": ["# + Self.category + "]}]")
        case "/api/items":
            return (200, #"""
            [{"id": 7, "name": "鸡蛋", "category_id": 9, "category": \#(Self.category), "owner": "妈妈", "owner_member_id": 1,
              "purchase_date": "2026-11-27", "quantity_value": 6, "quantity_unit": "个", "location": "冰箱",
              "unopened_expiration_date": "\#(Self.freshUntil)", "opened_expiration_date": null, "opened_date": null,
              "current_expiration_date": "\#(Self.freshUntil)", "status": "active", "notes": null, "created_at": null, "updated_at": null},
             {"id": 8, "name": "用完的牛奶", "category_id": 9, "category": \#(Self.category), "owner": "", "owner_member_id": null,
              "purchase_date": "2026-11-20", "quantity_value": 1, "quantity_unit": "盒", "location": "冰箱",
              "unopened_expiration_date": "2026-11-25", "opened_expiration_date": null, "opened_date": null,
              "current_expiration_date": "2026-11-25", "status": "consumed", "notes": null, "created_at": null, "updated_at": null}]
            """#)
        case "/api/restock":
            return (200, #"[{"id": 3, "name": "番茄", "category_id": null, "category": null, "quantity_value": 2, "quantity_unit": "个", "source_item_id": null, "status": "pending", "notes": null, "created_at": null, "done_at": null, "shopping_checked_at": null, "shopping_checked": false}]"#)
        case "/api/recipes":
            return (200, #"""
            [{"id": 359, "source_type": "howtocook", "source_name": "HowToCook", "title": "西红柿炒鸡蛋的做法", "category": "vegetable_dish",
              "difficulty": null, "cook_time_minutes": null, "is_user_created": false, "base_recipe_id": null, "is_favorite": true,
              "has_been_cooked": false, "equipment": [], "missing_equipment": [], "cover_mode": "none", "cover": null, "created_at": null,
              "ingredients": [{"ingredient_name": "鸡蛋", "quantity": "3", "unit": "个", "is_optional": false, "is_seasoning": false, "sort_order": 0}],
              "updated_at": "2026-11-29T00:00:00.123456"}]
            """#)
        case "/api/settings":
            return (200, #"{"expiration_reminder_days": "3", "default_locale": null, "default_timezone": null, "kitchen_equipment": ["oven"], "kitchen_equipment_configured": true}"#)
        case "/api/recipes/359":
            return (200, #"""
            {"id": 359, "source_type": "howtocook", "source_name": "HowToCook", "source_url": null, "license_name": null,
             "title": "西红柿炒鸡蛋的做法", "category": "vegetable_dish", "description": null, "difficulty": null, "servings": null,
             "cook_time_minutes": null, "is_user_created": false, "base_recipe_id": null, "is_favorite": true, "has_been_cooked": false,
             "ingredients": [{"ingredient_name": "鸡蛋", "quantity": "3", "unit": "个", "is_optional": false, "is_seasoning": false, "sort_order": 0}],
             "steps": [{"step_number": 1, "instruction": "打蛋"}], "equipment": [], "missing_equipment": [], "created_at": null,
             "updated_at": "2026-11-29T00:00:00.123456"}
            """#)
        case "/api/capabilities":
            return (200, #"{"ai": {"text": true, "vision": true, "asr": false}}"#)
        case "/api/members/1/verify-pin":
            let body = String(data: req.bodyStreamData ?? req.httpBody ?? Data(), encoding: .utf8) ?? ""
            if body.contains("1234") { return (204, "") }
            if body.contains("9999") { return (429, #"{"code": "pin_locked", "params": {"retry_after": 240}, "detail": "locked"}"#) }
            return (422, #"{"code": "pin_incorrect", "params": {}, "detail": "wrong"}"#)
        default:
            return (404, #"{"code": "not_found", "params": {}, "detail": "\#(path)"}"#)
        }
    }

    func testConnectLoadsAndMapsTheHousehold() async throws {
        StubProtocol.handler = ServerModeTests.household
        let store = AppStore()
        try await store.connectServer(Self.client())

        XCTAssertTrue(store.isServerMode)
        XCTAssertEqual(store.phase, .profilePicker, "connected, nobody picked yet")
        XCTAssertEqual(store.members.map(\.name), ["妈妈"], "archived members are hidden")
        XCTAssertTrue(store.members[0].hasPin)
        XCTAssertEqual(store.items.map(\.name), ["鸡蛋"], "consumed items are not shown")
        XCTAssertEqual(store.items[0].ownerID, RemoteID.uuid(.member, 1))
        XCTAssertEqual(store.shopping.map(\.name), ["番茄"])
        XCTAssertEqual(store.recipes.map(\.name), ["西红柿炒鸡蛋"])
        XCTAssertEqual(store.expiringDays, 3)
        XCTAssertEqual(store.cookware.map(\.name), ["烤箱"])
        XCTAssertEqual(store.categories.first?.subs.map(\.name), ["蔬菜", "未细分"])
        XCTAssertNotNil(store.lastSync)
        XCTAssertTrue(store.serverAIText)
        XCTAssertTrue(store.serverAIVision)
        XCTAssertFalse(store.serverAISpeech)

        XCTAssertEqual(store.recipes[0].ingredients.map(\.name), ["鸡蛋"])
        XCTAssertTrue(store.recipes[0].steps.isEmpty)
        XCTAssertTrue(store.recipeDetailsLoaded.isEmpty)
        await store.loadRecipeDetail(store.recipes[0].id)
        XCTAssertEqual(store.recipes[0].steps.map(\.text), ["打蛋"])
        XCTAssertTrue(store.recipeDetailsLoaded.contains(store.recipes[0].id))
    }

    func testRefreshKeepsDetailsOnlyWhileTheirSummaryVersionMatches() async throws {
        StubProtocol.handler = Self.household
        let store = AppStore()
        try await store.connectServer(Self.client())
        let id = store.recipes[0].id
        await store.loadRecipeDetail(id)
        await store.refreshFromServer()
        XCTAssertTrue(store.recipeDetailsLoaded.contains(id))
        XCTAssertEqual(store.recipes[0].steps.map(\.text), ["打蛋"])

        StubProtocol.handler = { request in
            let (status, body) = Self.household(request)
            return (status, body.replacingOccurrences(of: "00:00:00.123456", with: "00:00:00.234567")
                .replacingOccurrences(of: "打蛋", with: "煎蛋"))
        }
        await store.refreshFromServer()
        XCTAssertFalse(store.recipeDetailsLoaded.contains(id))
        XCTAssertTrue(store.recipes[0].steps.isEmpty)
        XCTAssertEqual(store.recipes[0].ingredients.map(\.name), ["鸡蛋"])
        await store.loadRecipeDetail(id)
        XCTAssertEqual(store.recipes[0].steps.map(\.text), ["煎蛋"])
    }

    private static func householdWithEditableRecipe(_ request: URLRequest) -> (Int, String) {
        let (status, body) = Self.household(request)
        return (status, body.replacingOccurrences(of: #""source_type": "howtocook""#, with: #""source_type": "user""#)
            .replacingOccurrences(of: #""is_user_created": false"#, with: #""is_user_created": true"#)
            .replacingOccurrences(of: #""servings": null"#, with: #""servings": "4""#))
    }

    func testEditPreparesFormFromServerDetails() async throws {
        StubProtocol.handler = Self.householdWithEditableRecipe
        let store = AppStore()
        try await store.connectServer(Self.client())
        let summary = store.recipes[0]
        XCTAssertTrue(summary.steps.isEmpty)
        XCTAssertTrue(store.recipeNeedsServerDetails(summary.id))

        let result = await store.prepareRecipeEditor(.edit(summary.id))
        let form = try XCTUnwrap(result)
        XCTAssertEqual(form.id, summary.id)
        XCTAssertEqual(form.steps.map(\.text), ["打蛋"])
        XCTAssertEqual(form.servings, 4)
        XCTAssertFalse(store.recipeNeedsServerDetails(summary.id))
    }

    func testDetailLoadFailureBlocksFormAndRecipeWrites() async throws {
        StubProtocol.handler = { request in
            if request.httpMethod == "PATCH" {
                XCTFail("A recipe summary must never be sent as a PATCH")
            }
            if request.url?.path == "/api/recipes/359" {
                return (500, #"{"code":"internal_error","params":{},"detail":"Failed"}"#)
            }
            return Self.householdWithEditableRecipe(request)
        }
        let store = AppStore()
        try await store.connectServer(Self.client())
        let summary = store.recipes[0]
        let loaded = await store.loadRecipeDetail(summary.id)
        XCTAssertFalse(loaded)
        let form = await store.prepareRecipeEditor(.edit(summary.id))
        XCTAssertNil(form)

        var attempted = summary
        attempted.minutes = 30
        XCTAssertFalse(store.saveRecipe(attempted))
        XCTAssertFalse(store.commitRecipe(attempted, toast: nil))
        XCTAssertFalse(store.commit("菜谱", toast: nil) { store.recipes[0] = attempted })
        XCTAssertNotNil(store.banner)
        XCTAssertEqual(store.recipes[0], summary)
        await store.waitForPendingWrites()
    }

    func testForkFromLibraryLoadsHouseholdRecipeSteps() async throws {
        StubProtocol.handler = Self.householdWithEditableRecipe
        let store = AppStore()
        try await store.connectServer(Self.client())
        let summary = store.recipes[0]
        XCTAssertTrue(summary.steps.isEmpty)
        XCTAssertNil(store.forkDraft(summary.id))

        let result = await store.prepareRecipeEditor(.fork(summary.id))
        let fork = try XCTUnwrap(result)
        XCTAssertNotEqual(fork.id, summary.id)
        XCTAssertNil(fork.forkOf, "Household recipes are copied as new recipes")
        XCTAssertEqual(fork.steps.map(\.text), ["打蛋"])
        XCTAssertEqual(fork.servings, 4)
    }

    func testRememberedMemberSkipsThePicker() async throws {
        StubProtocol.handler = ServerModeTests.household
        UserDefaults.standard.set(1, forKey: "server.memberID")
        let store = AppStore()
        try await store.connectServer(Self.client())
        XCTAssertEqual(store.phase, .main)
        XCTAssertEqual(store.me?.name, "妈妈")
    }

    func testPinVerification() async throws {
        StubProtocol.handler = ServerModeTests.household
        let store = AppStore()
        try await store.connectServer(Self.client())
        let mom = store.members[0].id
        let right = try await store.verifyServerPin(mom, "1234")
        XCTAssertTrue(right)
        let wrong = try await store.verifyServerPin(mom, "0000")
        XCTAssertFalse(wrong)
        do {
            _ = try await store.verifyServerPin(mom, "9999")
            XCTFail("expected pin_locked")
        } catch {
            XCTAssertEqual(error as? APIError, .pinLocked(retryAfter: 240))
            XCTAssertEqual(error.localizedDescription, "密码错太多次，请 4 分钟后再试")
        }
    }

    func testServerWritesAreBlockedButLocalOnesAreNot() async throws {
        StubProtocol.handler = ServerModeTests.household
        let store = AppStore()
        try await store.connectServer(Self.client())
        var changed = false
        XCTAssertFalse(store.commit("转让管理权") { changed = true }, "the server has no creator role")
        XCTAssertFalse(changed)
        XCTAssertNotNil(store.banner)
        XCTAssertTrue(store.commit("表态", toast: nil) { changed = true }, "reactions only live on this device")
        XCTAssertTrue(changed)
    }

    func testFailedConnectLeavesDemoModeUntouched() async {
        StubProtocol.handler = { _ in (401, #"{"code":"unauthorized","params":{},"detail":"Missing or invalid API token"}"#) }
        let store = AppStore()
        do { try await store.connectServer(Self.client()); XCTFail("expected 401") }
        catch { XCTAssertEqual(error as? APIError, .unauthorized) }
        XCTAssertFalse(store.isServerMode)
        XCTAssertEqual(store.phase, .auth)
    }

    /// 先看演示家庭、退出、再连服务器：演示的今日菜单不能留下来（菜谱找不到，首页菜单卡是空的）
    func testConnectAfterDemoDropsTheDemoMenu() async throws {
        StubProtocol.handler = ServerModeTests.household
        let store = AppStore()
        store.loginDemo()
        XCTAssertFalse(store.menu.isEmpty, "demo household comes with a menu")
        store.logout()
        try await store.connectServer(Self.client())
        XCTAssertTrue(store.menu.isEmpty)
        XCTAssertTrue(store.activities.isEmpty)
        XCTAssertTrue(store.cookHistory.isEmpty)
    }

    /// 刷新时服务器上已经没有的菜谱，从本机菜单里拿掉
    func testRefreshDropsMenuEntriesForMissingRecipes() async throws {
        StubProtocol.handler = ServerModeTests.household
        let store = AppStore()
        try await store.connectServer(Self.client())
        let me = store.members[0].id
        let kept = MenuEntry(recipeID: store.recipes[0].id, meal: .lunch, proposedBy: me, proposedAt: .now, origin: .library)
        let gone = MenuEntry(recipeID: UUID(), meal: .dinner, proposedBy: me, proposedAt: .now, origin: .library)
        store.menu = [kept, gone]
        await store.refreshFromServer()
        XCTAssertEqual(store.menu.map(\.id), [kept.id])
    }

    func testCancelledRequestsAreCancellationNotErrors() async {
        StubProtocol.handler = nil
        StubProtocol.failure = URLError(.cancelled)
        defer { StubProtocol.failure = nil }
        do { _ = try await Self.client().settings(); XCTFail("expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError, "got \(error)") }
    }
}

extension URLRequest {
    /// URLProtocol 里 httpBody 会被换成流，读回来
    var bodyStreamData: Data? {
        guard let stream = httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}
