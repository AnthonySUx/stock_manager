import XCTest
@testable import StockManager

/// 一顿饭几道菜合起来核对食材（#113）：连服务器时够不够、缺什么照 POST /api/recipes/cook-preview 说的，
/// 读不到就报错，不退回本机核对。
/// 家里：鸡蛋 6 个（item 7）。菜：359 西红柿炒鸡蛋（鸡蛋 3、番茄 2、盐适量）、360 蒸蛋（鸡蛋 4）、361 蛋花汤（鸡蛋 1）。
@MainActor
final class CookPreviewTests: XCTestCase {

    private var requests: [(method: String, path: String, body: [String: Any])] = []
    private var previewResponse: (Int, String) = (200, CookPreviewTests.preview)

    override func tearDown() {
        StubProtocol.handler = nil
        super.tearDown()
    }

    func testTheMealIsCheckedOnTheServerAsOneRequest() async throws {
        let store = try await connected()
        let dishes = try recipes(store, [359, 360, 361, 359])

        let result = try await store.checkMeal(dishes)

        let posts = requests.filter { $0.path == "/api/recipes/cook-preview" }
        XCTAssertEqual(posts.count, 1, "one combined check, not one per dish")
        XCTAssertEqual(posts.first?.method, "POST")
        XCTAssertEqual(posts.first?.body["recipe_ids"] as? [Int], [359, 360, 361], "each recipe once, in meal order")
        XCTAssertFalse(requests.contains { $0.path.hasSuffix("/consume-preview") })

        let eggs = try XCTUnwrap(result.lines.first { $0.item?.name == "鸡蛋" })
        XCTAssertEqual(eggs.uses.map(\.recipeName).count, 3, "蛋花汤's eggs, used up by the earlier dishes, join the same line")
        XCTAssertEqual(eggs.shortage, 5, "the gap is the server's combined shortage, not one computed here (8 - 6 = 2)")
        XCTAssertFalse(eggs.isMissing)

        let tomato = try XCTUnwrap(result.lines.first { $0.name == "番茄" })
        XCTAssertTrue(tomato.isMissing, "unmatched on the server means not at home")
        XCTAssertNil(tomato.shortage)

        XCTAssertEqual(result.unchecked, ["盐"], "seasonings the server skips are listed, without a verdict")
        XCTAssertEqual(result.lines.count, 2)
    }

    func testWhatTheServerFindsEnoughHasNoGapEvenIfLocalStockLooksShort() async throws {
        previewResponse = (200, #"""
        {"recipes": [\#(Self.recipe(360, suggestions: [Self.egg(4)]))], "shortages": []}
        """#)
        let store = try await connected()
        store.items[store.items.firstIndex { $0.name == "鸡蛋" }!].quantity = 1   // 本机还没刷新到最新的库存

        let result = try await store.checkMeal(try recipes(store, [360]))

        XCTAssertNil(result.lines.first?.shortage, "the server says there are enough; the stale local count does not matter")
    }

    func testAFailedCheckThrowsInsteadOfFallingBackToTheLocalList() async throws {
        previewResponse = (500, #"{"code": "internal_error"}"#)
        let store = try await connected()
        do {
            _ = try await store.checkMeal(try recipes(store, [359]))
            XCTFail("expected an error")
        } catch {}
    }

    func testARecipeNotOnTheServerYetCannotBeChecked() async throws {
        let store = try await connected()
        var local = try recipes(store, [359])[0]
        local.id = UUID()
        local.name = "本机新菜"
        do {
            _ = try await store.checkMeal([local])
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("本机新菜"))
        }
        XCTAssertFalse(requests.contains { $0.path == "/api/recipes/cook-preview" })
    }

    // MARK: 工具

    private func connected() async throws -> AppStore {
        StubProtocol.handler = { [unowned self] request in self.handle(request) }
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        requests.removeAll()
        return store
    }

    private func recipes(_ store: AppStore, _ ids: [Int]) throws -> [Recipe] {
        try ids.map { id in try XCTUnwrap(store.recipes.first { store.backendID($0.id, .recipe) == id }, "recipe \(id)") }
    }

    private func handle(_ request: URLRequest) -> (Int, String) {
        let method = request.httpMethod ?? "GET"
        let path = request.url!.path
        let body = request.bodyStreamData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        requests.append((method, path, body))
        switch (method, path) {
        case ("GET", "/api/recipes"):
            return (200, "[" + [
                Self.summary(359, "西红柿炒鸡蛋", [("鸡蛋", "3", "个", false), ("番茄", "2", "个", false), ("盐", "适量", nil, true)]),
                Self.summary(360, "蒸蛋", [("鸡蛋", "4", "个", false)]),
                Self.summary(361, "蛋花汤", [("鸡蛋", "1", "个", false)]),
            ].joined(separator: ",") + "]")
        case ("GET", "/api/meals"):
            return (200, "[]")
        case ("POST", "/api/recipes/cook-preview"):
            return previewResponse
        default:
            return ServerModeTests.household(request)
        }
    }

    private static func summary(_ id: Int, _ title: String, _ ingredients: [(String, String, String?, Bool)]) -> String {
        let ings = ingredients.enumerated().map { i, x in
            #"{"ingredient_name": "\#(x.0)", "quantity": "\#(x.1)", "unit": \#(x.2.map { "\"\($0)\"" } ?? "null"), "is_optional": false, "is_seasoning": \#(x.3), "sort_order": \#(i)}"#
        }.joined(separator: ",")
        return #"""
        {"id": \#(id), "source_type": "user", "source_name": "", "title": "\#(title)", "category": "vegetable_dish",
         "difficulty": null, "cook_time_minutes": null, "is_user_created": true, "base_recipe_id": null, "is_favorite": false,
         "has_been_cooked": false, "equipment": [], "missing_equipment": [], "cover_mode": "none", "cover": null, "created_at": null,
         "ingredients": [\#(ings)], "updated_at": "2026-12-01T00:00:00"}
        """#
    }

    private static func egg(_ allocated: Double) -> String {
        #"""
        {"ingredient_name": "鸡蛋", "item_id": 7, "item_name": "鸡蛋", "available_quantity": 6, "available_unit": "个",
         "recipe_quantity": "\#(Int(allocated))个", "suggested_quantity": \#(allocated), "unit": "个",
         "allocations": [{"item_id": 7, "quantity": \#(allocated)}], "needs_user_input": false,
         "status": "active", "current_expiration_date": null, "confidence": "high"}
        """#
    }

    private static func recipe(_ id: Int, suggestions: [String], unmatched: [String] = []) -> String {
        let names = unmatched.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"recipe_id": \#(id), "title": "菜", "suggestions": [\#(suggestions.joined(separator: ","))], "unmatched_ingredients": [\#(names)]}"#
    }

    /// 359 分到 3 个蛋、番茄家里没有；360 分到剩下的 3 个；361 时蛋已经分完。服务器算的缺口是 5（故意和本机能算出的 2 不同）
    private static let preview = #"""
    {"recipes": [\#(recipe(359, suggestions: [egg(3)], unmatched: ["番茄"])),
                 \#(recipe(360, suggestions: [egg(3)])),
                 \#(recipe(361, suggestions: [], unmatched: ["鸡蛋"]))],
     "shortages": [{"name": "鸡蛋", "unit": "个", "total_needed": 8, "total_available": 6, "total_missing": 5, "recipe_ids": [359, 360, 361]},
                   {"name": "番茄", "unit": "个", "total_needed": 2, "total_available": 0, "total_missing": 2, "recipe_ids": [359]}]}
    """#
}
