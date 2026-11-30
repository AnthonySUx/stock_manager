import XCTest
@testable import StockManager

/// 后端结构 ↔ App 模型的纯转换。样例 JSON 取自真实后端（0.9.0）的响应。
final class RemoteMappingTests: XCTestCase {

    private let mom = Member(name: "妈妈", emoji: "", colorHex: 0xC0532E, email: "")
    private let me = Member(name: "林晓", emoji: "", colorHex: 0x3F7AA6, email: "")
    private var mapper: RemoteMapper { RemoteMapper(members: [mom, me], actingMemberID: me.id) }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(T.self, from: Data(json.utf8))
    }

    private let categoryJSON = """
    {"id": 1, "name": "食品", "slug": "food", "parent_id": null, "recipe_usage": "conditional",
     "default_shelf_life_days": null, "is_system": true, "sort_order": 0,
     "created_at": "2026-11-16T15:35:25", "updated_at": "2026-11-16T15:35:25"}
    """

    private func itemJSON(owner: String = "妈妈", expiry: String = "2026-11-24",
                          opened: String = "null", openedExpiry: String = "null") -> String {
        """
        {"id": 2, "name": "鸡蛋", "category_id": 1, "category": \(categoryJSON), "owner": "\(owner)",
         "purchase_date": "2026-11-17", "quantity_value": 4.0, "quantity_unit": "个", "location": "冰箱",
         "unopened_expiration_date": "\(expiry)", "opened_expiration_date": \(openedExpiry), "opened_date": \(opened),
         "current_expiration_date": "\(expiry)", "status": "expired", "notes": null,
         "created_at": "2026-11-16T16:15:12", "updated_at": "2026-11-28T23:06:41"}
        """
    }

    // MARK: RemoteID

    func testRemoteIDRoundTripsAndIsStable() {
        let a = RemoteID.uuid(.item, 42)
        XCTAssertEqual(a, RemoteID.uuid(.item, 42))
        XCTAssertEqual(RemoteID.backendID(a, as: .item), 42)
        XCTAssertNil(RemoteID.backendID(a, as: .recipe), "the kind is part of the id")
        XCTAssertNil(RemoteID.backendID(UUID(), as: .item), "locally created records have no backend id")
        XCTAssertNotEqual(RemoteID.uuid(.step, 7, sub: 0), RemoteID.uuid(.step, 7, sub: 1))
    }

    // MARK: Dates

    func testAPIDateHandlesInfiniteAndTimestamps() {
        XCTAssertNil(APIDate.date("infinite"))
        XCTAssertNil(APIDate.date(nil))
        XCTAssertEqual(APIDate.string(nil), "infinite")
        let d = APIDate.date("2026-11-24")
        XCTAssertNotNil(d)
        XCTAssertEqual(APIDate.string(d), "2026-11-24")
        XCTAssertNotNil(APIDate.timestamp("2026-11-16T16:15:12"), "MySQL timestamps carry no time zone")
        XCTAssertNotNil(APIDate.timestamp("2026-11-16T16:15:12.123Z"))
        // 不带时区的是 UTC：和带 Z 的同一个时刻（不随手机所在时区变）
        XCTAssertEqual(APIDate.timestamp("2026-11-30T14:50:49"), APIDate.timestamp("2026-11-30T14:50:49Z"))
        XCTAssertEqual(APIDate.timestamp("2026-11-30T14:50:49.910680")?.timeIntervalSince1970,
                       APIDate.timestamp("2026-11-30T14:50:49Z")?.timeIntervalSince1970)
    }

    // MARK: Codes

    func testRecipeCategoryAndEquipmentCodes() {
        XCTAssertEqual(RecipeCategoryCode.title("vegetable_dish"), "素菜")
        XCTAssertEqual(RecipeCategoryCode.code("荤菜"), "meat_dish")
        XCTAssertNil(RecipeCategoryCode.code("家常菜"), "the backend has no such category")
        XCTAssertEqual(EquipmentCatalog.name("air_fryer"), "空气炸锅")
        XCTAssertEqual(EquipmentCatalog.code(forName: "电饭锅"), "rice_cooker")
        XCTAssertNil(EquipmentCatalog.code(forName: "炒锅"), "basic cookware is not recorded")
    }

    func testTextHelpers() {
        XCTAssertEqual(RemoteMapper.displayTitle("西红柿炒鸡蛋的做法"), "西红柿炒鸡蛋")
        XCTAssertEqual(RemoteMapper.displayTitle("的做法"), "的做法")
        XCTAssertEqual(RemoteMapper.number("1/2"), 0.5)
        XCTAssertEqual(RemoteMapper.number("500"), 500)
        XCTAssertNil(RemoteMapper.number("适量"))
        XCTAssertEqual(RemoteMapper.leadingInt("2人份"), 2)
        XCTAssertEqual(RemoteMapper.difficulty("★★★"), "中等")
        XCTAssertEqual(RemoteMapper.difficulty("easy"), "简单")
        XCTAssertEqual(RemoteMapper.difficulty(nil), "简单")
    }

    // MARK: Members and categories

    func testOwnerMapsToMembersOrSharedHousehold() {
        XCTAssertEqual(mapper.memberID(forOwner: "妈妈"), mom.id)
        XCTAssertNil(mapper.memberID(forOwner: "全家"))
        XCTAssertNil(mapper.memberID(forOwner: ""))
        XCTAssertNil(mapper.memberID(forOwner: "邻居"))
        XCTAssertEqual(mapper.ownerText(for: me.id), "林晓")
        XCTAssertEqual(mapper.ownerText(for: nil), "全家")
    }

    func testCategoryTreeAddsAnUnsplitBucketForTopLevelItems() throws {
        let tree = try decode([API.Category].self, """
        [{"id": 1, "name": "食品", "slug": "food", "parent_id": null, "recipe_usage": "conditional",
          "is_system": true, "sort_order": 0,
          "children": [{"id": 9, "name": "蔬菜", "slug": "veg", "parent_id": 1, "recipe_usage": "always",
                        "is_system": true, "sort_order": 0, "children": []}]},
         {"id": 8, "name": "其他", "slug": "other", "parent_id": null, "recipe_usage": "never",
          "is_system": true, "sort_order": 7, "children": []}]
        """)
        let groups = mapper.categories(tree)
        XCTAssertEqual(groups.map(\.name), ["食品", "其他"])
        XCTAssertEqual(groups[0].subs.map(\.name), ["蔬菜", "未细分"])
        XCTAssertEqual(groups[0].subs.last?.id, RemoteID.uuid(.category, 1), "items on the top level land here")
        XCTAssertTrue(groups[0].subs[0].entersRecipes)
        XCTAssertEqual(groups[1].subs.map(\.name), ["其他"])
        XCTAssertFalse(groups[1].subs[0].entersRecipes)
    }

    // MARK: Items

    func testItemDecodesAndMaps() throws {
        let item = try decode(API.Item.self, itemJSON())
        XCTAssertEqual(item.status, .expired)
        let mapped = mapper.item(item)
        XCTAssertEqual(mapped.id, RemoteID.uuid(.item, 2))
        XCTAssertEqual(mapped.quantity, 4)
        XCTAssertEqual(mapped.ownerID, mom.id)
        XCTAssertEqual(mapped.subcategoryID, RemoteID.uuid(.category, 1))
        XCTAssertNotNil(mapped.expiry)
        XCTAssertNil(mapped.daysAfterOpen)
    }

    func testItemWithoutExpiryAndWithOpeningDate() throws {
        let item = try decode(API.Item.self, itemJSON(owner: "全家", expiry: "infinite",
                                                     opened: "\"2026-11-20\"", openedExpiry: "\"2026-11-23\""))
        let mapped = mapper.item(item)
        XCTAssertNil(mapped.expiry)
        XCTAssertNil(mapped.ownerID)
        XCTAssertEqual(mapped.daysAfterOpen, 3)
    }

    func testItemCreateRequiresABackendCategory() throws {
        var local = mapper.item(try decode(API.Item.self, itemJSON()))
        XCTAssertEqual(try mapper.itemCreate(local).categoryId, 1)
        local.subcategoryID = UUID()
        XCTAssertThrowsError(try mapper.itemCreate(local))
    }

    // MARK: Shopping

    func testRestockStatesMapToShoppingStates() throws {
        func restock(status: String, checked: Bool) throws -> API.RestockItem {
            try decode(API.RestockItem.self, """
            {"id": 5, "name": "番茄", "category_id": null, "category": null, "quantity_value": 3.0, "quantity_unit": "个",
             "source_item_id": 2, "status": "\(status)", "notes": null, "created_at": "2026-11-16T16:45:54",
             "done_at": null, "shopping_checked_at": \(checked ? "\"2026-11-17T01:00:00\"" : "null"), "shopping_checked": \(checked)}
            """)
        }
        let pending = mapper.shopping(try restock(status: "pending", checked: false))
        XCTAssertFalse(pending.isDone)
        XCTAssertEqual(pending.linkedItemID, RemoteID.uuid(.item, 2))

        let checked = mapper.shopping(try restock(status: "pending", checked: true))
        XCTAssertTrue(checked.isDone)
        XCTAssertEqual(checked.unstockedQty, 3, "bought in the store, not stocked yet")

        let done = mapper.shopping(try restock(status: "done", checked: false))
        XCTAssertTrue(done.fullyStocked)
    }

    // MARK: Recipes

    func testRecipeDetailMaps() throws {
        let recipe = try decode(API.Recipe.self, """
        {"id": 359, "source_type": "howtocook", "source_name": "HowToCook", "source_url": null, "license_name": null,
         "title": "西红柿炒鸡蛋的做法", "category": "vegetable_dish", "description": null, "difficulty": null,
         "servings": null, "cook_time_minutes": null, "is_user_created": false, "base_recipe_id": null,
         "is_favorite": true, "has_been_cooked": true,
         "ingredients": [{"ingredient_name": "鸡蛋", "quantity": "3", "unit": "个", "is_optional": false, "is_seasoning": false, "sort_order": 1},
                         {"ingredient_name": "盐", "quantity": "适量", "unit": null, "is_optional": false, "is_seasoning": true, "sort_order": 2},
                         {"ingredient_name": "西红柿", "quantity": null, "unit": null, "is_optional": false, "is_seasoning": false, "sort_order": 0}],
         "steps": [{"step_number": 2, "instruction": "炒蛋"}, {"step_number": 1, "instruction": "西红柿洗净"}],
         "equipment": [["steamer", "rice_cooker"]], "missing_equipment": [], "cover_mode": "none", "cover": null,
         "created_at": "2026-11-17T00:33:23"}
        """)
        let r = mapper.recipe(recipe)
        XCTAssertEqual(r.name, "西红柿炒鸡蛋")
        XCTAssertEqual(r.category, "素菜")
        XCTAssertEqual(r.source, .howToCook)
        XCTAssertTrue(r.favorite)
        XCTAssertEqual(r.ingredients.map(\.name), ["西红柿", "鸡蛋", "盐"], "sorted by sort_order")
        XCTAssertEqual(r.ingredients[1].amount, 3)
        XCTAssertNil(r.ingredients[2].amount)
        XCTAssertEqual(r.ingredients[2].unit, "适量")
        XCTAssertTrue(r.ingredients[2].optional, "seasonings count as optional")
        XCTAssertEqual(r.steps.map(\.text), ["西红柿洗净", "炒蛋"])
        XCTAssertEqual(r.tools.map(\.name), ["蒸锅或电饭煲"])
    }

    func testRecipeSummaryDecodes() throws {
        let list = try decode([API.RecipeSummary].self, """
        [{"cover_mode": "none", "cover": null, "id": 359, "source_type": "howtocook", "source_name": "HowToCook",
          "title": "西红柿炒鸡蛋的做法", "category": "vegetable_dish", "difficulty": null, "cook_time_minutes": null,
          "is_user_created": false, "base_recipe_id": null, "is_favorite": false, "has_been_cooked": true,
          "equipment": [], "missing_equipment": [], "created_at": "2026-11-17T00:33:23"}]
        """)
        XCTAssertEqual(mapper.recipe(summary: list[0]).name, "西红柿炒鸡蛋")
    }

    func testRecipeWriteNeedsABackendCategory() throws {
        var r = Recipe(name: "番茄炒蛋", emoji: "", category: "荤菜", source: .user, minutes: 15, servings: 2,
                       difficulty: "简单", ingredients: [RecipeIngredient(name: "鸡蛋", amount: 3, unit: "个")],
                       tools: [RecipeTool(name: "炒锅"), RecipeTool(name: "烤箱")], steps: [RecipeStep(text: "炒")])
        let body = try mapper.recipeWrite(r)
        XCTAssertEqual(body.category, "meat_dish")
        XCTAssertEqual(body.equipment, [["oven"]], "basic cookware is dropped")
        XCTAssertEqual(body.ingredients.first?.quantity, "3")
        r.category = "家常菜"
        XCTAssertThrowsError(try mapper.recipeWrite(r))
    }

    // MARK: Settings

    func testSettingsDecode() throws {
        let s = try decode(API.Settings.self, """
        {"expiration_reminder_days": "2", "default_locale": null, "default_timezone": null,
         "kitchen_equipment": ["oven"], "kitchen_equipment_configured": true}
        """)
        XCTAssertEqual(s.expirationReminderDays, "2")
        XCTAssertEqual(mapper.cookware(s.kitchenEquipment).map(\.name), ["烤箱"])
    }
}
