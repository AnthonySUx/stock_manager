import XCTest
@testable import StockManager

/// 和旧 App 对齐补上的四件事：复刻走服务器、做饭笔记、菜谱出处、分类默认保质期。
@MainActor
final class ParityTests: XCTestCase {

    struct Sent { let method: String; let path: String; let body: Data }
    nonisolated(unsafe) static var sent: [Sent] = []

    static let recipeJSON = #"{"id": 402, "source_type": "user", "source_name": "User", "source_url": null, "license_name": null, "title": "西红柿炒鸡蛋（我的版本）", "category": "vegetable_dish", "description": null, "difficulty": null, "servings": "2", "cook_time_minutes": null, "is_user_created": true, "base_recipe_id": 359, "is_favorite": false, "has_been_cooked": false, "ingredients": [], "steps": [], "equipment": [], "missing_equipment": [], "created_at": null}"#

    static func handler(_ req: URLRequest) -> (Int, String) {
        let method = req.httpMethod ?? "GET"
        let path = req.url!.path
        if method == "GET" { return ServerModeTests.household(req) }
        sent.append(Sent(method: method, path: path, body: body(of: req)))
        switch (method, path) {
        case ("POST", "/api/recipes/359/fork"), ("PATCH", "/api/recipes/402"), ("POST", "/api/recipes"): return (200, recipeJSON)
        case ("POST", let p) where p.hasSuffix("/cook"):
            return (200, #"{"usage_history_id": 1, "message": "ok", "recipe_id": 359, "title": "x", "lines": []}"#)
        case ("PATCH", let p) where p.hasPrefix("/api/categories/"):
            return (200, #"{"id": 9, "name": "蔬菜", "slug": "veg", "parent_id": 1, "recipe_usage": "always", "is_system": true, "sort_order": 0}"#)
        default: return (200, #"{"message": "ok"}"#)
        }
    }

    private static func body(of req: URLRequest) -> Data {
        if let b = req.httpBody { return b }
        guard let stream = req.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        return data
    }

    private var savedMember: Any?

    override func setUp() async throws {
        savedMember = UserDefaults.standard.object(forKey: "server.memberID")
        Self.sent = []
        StubProtocol.handler = Self.handler
    }

    override func tearDown() async throws {
        StubProtocol.handler = nil
        UserDefaults.standard.set(savedMember, forKey: "server.memberID")
    }

    private func connected() async throws -> AppStore {
        UserDefaults.standard.set(1, forKey: "server.memberID")
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        return store
    }

    private func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    func testForkGoesThroughTheServerForkThenSavesTheEdits() async throws {
        let store = try await connected()
        let source = store.recipes[0].id
        await store.loadRecipeDetail(source)
        var copy = try XCTUnwrap(store.forkDraft(source))
        copy.category = "素菜"
        copy.steps.append(RecipeStep(text: "撒葱花"))
        XCTAssertTrue(store.commit("保存菜谱", toast: nil) { store.saveRecipe(copy) })
        await store.waitForPendingWrites()

        XCTAssertEqual(Self.sent.map { "\($0.method) \($0.path)" }.prefix(2), ["POST /api/recipes/359/fork", "PATCH /api/recipes/402"])
        XCTAssertNil(Self.sent.first { $0.method == "POST" && $0.path == "/api/recipes" }, "a fork is not a plain create")
        let patch = json(Self.sent[1].body)
        XCTAssertEqual(patch["title"] as? String, "西红柿炒鸡蛋（我的版本）")
        XCTAssertEqual((patch["steps"] as? [Any])?.count, 2)
    }

    func testCopyingAHouseholdRecipeIsAPlainCreate() async throws {
        let store = try await connected()
        // 后端对自建菜谱的 fork 会原样返回原菜谱：自建菜谱的复刻必须是新建，不能去改原菜谱
        await store.loadRecipeDetail(store.recipes[0].id)
        var own = store.recipes[0]
        own.source = .user
        store.recipes[0] = own
        let copy = try XCTUnwrap(store.forkDraft(own.id))
        XCTAssertNil(copy.forkOf)
        var c = copy
        c.category = "素菜"
        XCTAssertTrue(store.commit("保存菜谱", toast: nil) { store.saveRecipe(c) })
        await store.waitForPendingWrites()
        XCTAssertEqual(Self.sent.map { "\($0.method) \($0.path)" }.first, "POST /api/recipes")
        XCTAssertFalse(Self.sent.contains { $0.path.hasSuffix("/fork") || $0.method == "PATCH" })
    }

    func testCookingNoteGoesOnTheFirstDish() async throws {
        let store = try await connected()
        let egg = store.items[0].id
        store.cookNote = "少放了糖"
        store.cookToTheEnd(recipeIDs: [store.recipes[0].id, store.recipes[0].id], deductions: [.init(itemID: egg, amount: 2)])
        await store.waitForPendingWrites()
        let cooks = Self.sent.filter { $0.path.hasSuffix("/cook") }
        XCTAssertEqual(cooks.count, 2)
        XCTAssertEqual(json(cooks[0].body)["notes"] as? String, "少放了糖")
        XCTAssertNil(json(cooks[1].body)["notes"])
        XCTAssertEqual(store.cookNote, "", "used once")
    }

    func testNoteIsDroppedWhenNothingIsDeducted() async throws {
        let store = try await connected()
        store.cookNote = "只看步骤"
        store.cookToTheEnd(recipeIDs: [store.recipes[0].id], deductions: [])
        await store.waitForPendingWrites()
        XCTAssertTrue(Self.sent.isEmpty)
        XCTAssertEqual(store.cookNote, "")
    }

    func testImportedRecipesKeepTheirOrigin() throws {
        func recipe(_ extra: String) throws -> API.Recipe {
            let s = #"{"id": 359, "source_type": "howtocook", "source_name": "HowToCook", "source_url": "https://github.com/Anduin2017/HowToCook", "license_name": "The Unlicense", "title": "西红柿炒鸡蛋的做法", "category": "vegetable_dish", "description": null, "difficulty": null, "servings": null, "cook_time_minutes": null, \#(extra), "base_recipe_id": null, "is_favorite": false, "has_been_cooked": false, "ingredients": [], "steps": [], "equipment": [], "missing_equipment": [], "created_at": null}"#
            let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
            return try d.decode(API.Recipe.self, from: Data(s.utf8))
        }
        let mapper = RemoteMapper(members: [], actingMemberID: UUID())
        let imported = mapper.recipe(try recipe(#""is_user_created": false"#))
        XCTAssertEqual(imported.origin, RecipeOrigin(name: "HowToCook", url: "https://github.com/Anduin2017/HowToCook", license: "The Unlicense"))
        XCTAssertNil(mapper.recipe(try recipe(#""is_user_created": true"#)).origin)
    }

    func testCategoryShelfLifeIsReadEditedAndUsed() async throws {
        let store = try await connected()
        let veg = RemoteID.uuid(.category, 9)
        XCTAssertNil(store.sub(veg)?.sub.shelfDays)

        let before = store.categories
        let gi = try XCTUnwrap(store.categories.firstIndex { g in g.subs.contains { $0.id == veg } })
        let si = try XCTUnwrap(store.categories[gi].subs.firstIndex { $0.id == veg })
        store.categories[gi].subs[si].shelfDays = 5
        XCTAssertNil(store.pushCategoryChanges(from: before))
        await store.waitForPendingWrites()
        let patch = try XCTUnwrap(Self.sent.first { $0.path == "/api/categories/9" })
        XCTAssertEqual(json(patch.body)["default_shelf_life_days"] as? Int, 5)
        XCTAssertNil(json(patch.body)["name"])

        store.categories[gi].subs[si].shelfDays = 5   // 刷新会按服务器回来的值覆盖；这里只看推算
        let est = try XCTUnwrap(store.estimatedExpiry(for: "西葫芦", existing: nil, subcategoryID: veg))
        XCTAssertEqual(est.date, Date.day(5))
        XCTAssertTrue(est.hint.contains("默认保质期 5 天"))

        Self.sent = []
        let withShelf = store.categories
        store.categories[gi].subs[si].shelfDays = nil
        XCTAssertNil(store.pushCategoryChanges(from: withShelf))
        await store.waitForPendingWrites()
        let cleared = try XCTUnwrap(Self.sent.first { $0.path == "/api/categories/9" })
        XCTAssertTrue(String(decoding: cleared.body, as: UTF8.self).contains(#""default_shelf_life_days":null"#), "clearing sends null")
    }
}
