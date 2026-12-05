import XCTest
@testable import StockManager

@MainActor
final class RecommendationCacheTests: XCTestCase {
    private static let ingredientNames = [
        "土鸡蛋", "西红柿", "猪肉丝", "里脊", "燕麦奶", "牛奶", "高筋面粉", "红富士苹果",
        "无盐黄油", "低钠生抽", "冰糖", "鸡胸肉", "彩椒", "青椒", "小米椒", "鸡腿",
        "意面", "面条", "手擀面", "棕色蘑菇", "草鸡蛋", "云耳", "红小豆", "有机小葱",
        "进口橄榄油", "带皮五花肉", "海盐", "黄心土豆", "淡奶油", "圣女果", "洋葱", "南瓜",
    ]
    private static let member = UUID()
    private static let midnight = Date(timeIntervalSince1970: 1_777_680_000)
    private static let utc = TimeZone(secondsFromGMT: 0)!

    private func makeStore() -> AppStore {
        let store = AppStore()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.utc
        store.recommendationCalendar = { calendar }
        store.recommendationNow = { Self.midnight.addingTimeInterval(12 * 3600) }
        store.categories = [CategoryGroup(name: "食品", emoji: "", subs: [
            Subcategory(name: "蔬菜", emoji: "", entersRecipes: true),
        ])]
        store.currentMemberID = Self.member
        store.tastePrefs = []
        return store
    }

    private func item(_ store: AppStore, name: String = "鸡蛋", quantity: Double = 6) -> InventoryItem {
        InventoryItem(name: name, quantity: quantity, unit: "个",
                      subcategoryID: store.categories[0].subs[0].id, createdBy: Self.member)
    }

    private func recipe(_ names: [String] = ["鸡蛋"], index: Int = 0) -> Recipe {
        Recipe(name: "测试菜谱 \(index)", emoji: "", category: ["家常菜", "早餐", "甜品", "酱料"][index % 4],
               source: .user, minutes: 5, servings: 2, difficulty: "简单",
               ingredients: names.map { RecipeIngredient(name: $0, amount: 3, unit: "个") },
               tools: [RecipeTool(name: "烤箱或空气炸锅")], steps: [], tastes: ["家常"])
    }

    @discardableResult
    private func assertParity(_ store: AppStore, file: StaticString = #filePath, line: UInt = #line) -> [RecipeEval] {
        let expected = store.referenceRecommendations()
        let actual = store.recommendations
        XCTAssertEqual(actual, expected, file: file, line: line)
        XCTAssertEqual(actual.map(\.tier), expected.map(\.tier), file: file, line: line)
        for scene in RecipeScene.allCases {
            let filtered = scene == .all ? expected : expected.filter { $0.recipe.scene == scene }
            XCTAssertEqual(store.recommendations(for: scene), filtered, file: file, line: line)
        }
        for slot in MealSlot.allCases {
            let picks = expected.filter { $0.recipe.scene == .for(slot) && !store.isOnMenu($0.id) }.prefix(3)
            XCTAssertEqual(store.mealPicks(for: slot), Array(picks), file: file, line: line)
        }
        for result in expected {
            XCTAssertEqual(store.evaluate(result.recipe), result, file: file, line: line)
        }
        return actual
    }

    private func assertChange(_ store: AppStore, file: StaticString = #filePath, line: UInt = #line,
                              _ change: () -> Void) {
        let before = assertParity(store, file: file, line: line)
        change()
        XCTAssertNotEqual(assertParity(store, file: file, line: line), before, file: file, line: line)
    }

    func testInventoryAndCategoryInvalidation() {
        let store = makeStore()
        store.recipes = [recipe(["鸡蛋", "猪肉丝"])]
        store.items = [item(store), item(store, name: "猪肉")]
        assertChange(store) { store.items[0].quantity = 1 }
        assertChange(store) { store.items[0].expiry = Self.midnight }
        XCTAssertTrue(store.recommendations[0].reasons.contains { $0.kind == .priority })
        assertChange(store) { store.items[0].quantity = 0 }
        XCTAssertFalse(store.recommendations[0].reasons.contains { $0.kind == .priority })
        assertChange(store) { store.items[0].quantity = 6 }
        assertChange(store) { store.items[0].openedAt = Self.midnight.addingTimeInterval(-86_400) }
        assertChange(store) { store.items[0].daysAfterOpen = 0 }
        assertChange(store) { store.items[1].spec = "切丝" }
        assertChange(store) { store.items[1].location = "冷藏" }
        assertChange(store) { store.items[1].unit = "g" }
        assertChange(store) { store.categories[0].subs[0].entersRecipes = false }
        assertChange(store) { store.categories[0].subs[0].entersRecipes = true }
        assertChange(store) { store.items.removeLast() }
    }

    func testSettingsAndCookHistoryInvalidation() {
        let store = makeStore()
        store.items = [item(store)]
        store.items[0].expiry = Self.midnight.addingTimeInterval(2 * 86_400)
        let dish = recipe()
        store.recipes = [dish]
        assertChange(store) { store.cookware = [Cookware(name: "烤箱", quantity: 1, addedBy: Self.member)] }
        assertChange(store) { store.cookware[0].name = "汤锅" }
        assertChange(store) { store.server = ServerModeTests.client() }
        assertChange(store) { store.serverEquipmentConfigured = true }
        assertChange(store) { store.cookHistory[dish.id] = store.recommendationNow() }
        assertChange(store) { store.tastePrefs = ["家常"] }
        assertChange(store) { store.expiringDays = 1 }

        // The existing scorer uses the device calendar. A server city setting
        // change invalidates the scores even when it has no effect on the rules.
        let before = assertParity(store)
        let count = store.recommendationCache.evaluationCount
        store.timezoneCity = "东京"
        XCTAssertEqual(assertParity(store), before)
        XCTAssertEqual(store.recommendationCache.evaluationCount - count, 1)
    }

    func testMidnightAndDeviceTimezoneInvalidateVisibleRecommendations() {
        let store = makeStore()
        let day = store.recommendationCalendar().startOfDay(for: Self.midnight)
        var now = day.addingTimeInterval(86_399)
        var calendar = store.recommendationCalendar()
        store.recommendationNow = { now }
        store.recommendationCalendar = { calendar }
        store.items = [item(store)]
        store.items[0].expiry = day.addingTimeInterval(12 * 3600)
        store.recipes = [recipe()]
        store.cookHistory[store.recipes[0].id] = day.addingTimeInterval(-3 * 86_400)
        assertChange(store) { now.addTimeInterval(2) }
        XCTAssertFalse(store.recommendations[0].canMake)
        assertChange(store) { calendar.timeZone = TimeZone(secondsFromGMT: -3600)! }
        XCTAssertTrue(store.recommendations[0].canMake)
    }

    func testRecipeChangesOnlyScoreNewOrEditedRecipes() throws {
        let store = makeStore()
        store.items = [item(store)]
        store.recipes = (0..<10).map { recipe(index: $0) }

        func assertIncremental(_ count: Int, _ change: () -> Void) {
            let evaluations = store.recommendationCache.evaluationCount
            assertChange(store, change)
            XCTAssertEqual(store.recommendationCache.evaluationCount - evaluations, count)
        }

        assertParity(store)
        let id = store.recipes[4].id
        assertIncremental(1) { store.toggleFavorite(id) }
        var edited = store.recipes[4]
        edited.ingredients[0].amount = 12
        assertIncremental(1) { store.saveRecipe(edited) }
        assertIncremental(1) { store.saveRecipe(recipe(index: 11)) }
        var copy = edited
        copy.id = UUID()
        assertIncremental(1) { store.saveRecipe(copy) }
        let fork = try XCTUnwrap(store.forkDraft(id))
        assertIncremental(1) { store.saveRecipe(fork) }
        assertIncremental(0) { store.deleteRecipe(id) }
        assertIncremental(1) { store.toast?.action?.run() }
        assertIncremental(0) { store.recipes.reverse() }
        var draft = edited
        draft.favorite.toggle()
        XCTAssertEqual(store.evaluate(draft), store.referenceEvaluate(draft))
        assertParity(store)
    }

    func testSeededMixedOperations() {
        let store = makeStore()
        store.recipes = (0..<50).map { index in
            recipe((0..<8).map { Self.ingredientNames[(index + $0) % Self.ingredientNames.count] }, index: index)
        }
        store.items = Self.ingredientNames.prefix(30).map { item(store, name: $0) }
        var rng = TestRandom(state: 0x90f0_0d78)
        for step in 0..<500 {
            let i = rng.index(store.items.count)
            let r = rng.index(store.recipes.count)
            let name = Self.ingredientNames[rng.index(Self.ingredientNames.count)]
            switch rng.index(14) {
            case 0: store.items.append(item(store, name: name))
            case 1:
                if store.items.count > 1 { store.items.remove(at: i) }
            case 2: store.items[i].name = name
            case 3: store.items[i].quantity = Double(rng.index(10))
            case 4: store.items[i].expiry = Self.midnight.addingTimeInterval(Double(rng.index(8) - 4) * 86_400)
            case 5: store.toggleFavorite(store.recipes[r].id)
            case 6: store.propose(store.recipes[r].id, origin: .recommendation, meal: .dinner)
            case 7: store.cookHistory[store.recipes[r].id] = Self.midnight.addingTimeInterval(-86_400 * Double(rng.index(5)))
            case 8: store.cookware = [Cookware(name: rng.index(2) == 0 ? "烤箱" : "汤锅", quantity: nil, addedBy: Self.member)]
            case 9: store.tastePrefs = rng.index(2) == 0 ? ["家常"] : []
            case 10: store.expiringDays = rng.index(5)
            case 11:
                var detail = store.recipes[r]
                detail.steps = [RecipeStep(text: "步骤 \(step)")]
                detail.ingredients[0].name = name
                store.recipes[r] = detail
            case 12: store.items[i].location = ["冷藏", "冷冻"][rng.index(2)]
            default: store.items[i].spec = ["切丝", "切片", ""][rng.index(3)]
            }
            assertParity(store)
        }
    }

    func testLexiconCanonicalCacheKeepsStockSpecificationsIndependent() {
        let matcher = Matcher.Ingredients(householdLocale: "zh-CN")
        let cases: [(String, String, Canon)] = [
            ("新鲜 猪肉（有机）", "切片", Canon(base: "pork", form: "slice")),
            ("新鲜 猪肉（有机）", "肉馅", Canon(base: "pork", form: "mince")),
            ("猪肉丝", "片", Canon(base: "pork", form: "shred")),
            ("猪肉", "猪肉 · 切块", Canon(base: "pork", form: "chunk")),
        ]
        for (name, spec, expected) in cases + cases {
            XCTAssertEqual(matcher.canonical(name, spec: spec), expected)
        }
    }

    func testLargeRecommendationReadBudget() {
        let store = makeStore()
        store.recipes = (0..<400).map { index in
            recipe((0..<8).map { Self.ingredientNames[(index * 7 + $0) % Self.ingredientNames.count] }, index: index)
        }
        store.items = (0..<40).map { item(store, name: Self.ingredientNames[$0 % Self.ingredientNames.count]) }

        let clock = ContinuousClock()
        let start = clock.now
        let initial = store.recommendations
        for scene in RecipeScene.allCases { _ = store.recommendations(for: scene) }
        let initialTime = start.duration(to: clock.now)
        XCTAssertEqual(store.recommendationCache.evaluationCount, 400)

        store.items[0].quantity = 1
        let updateStart = clock.now
        let updated = store.recommendations
        let updateTime = updateStart.duration(to: clock.now)
        XCTAssertEqual(store.recommendationCache.evaluationCount, 800)

        // Report the same operation against the original unoptimized full scan.
        store.items[0].quantity = 6
        let oldStart = clock.now
        let reference = store.referenceRecommendations()
        for scene in RecipeScene.allCases {
            _ = store.referenceRecommendations().filter { scene == .all || $0.recipe.scene == scene }
        }
        let oldInitialTime = oldStart.duration(to: clock.now)
        store.items[0].quantity = 1
        let oldUpdateStart = clock.now
        let updatedReference = store.referenceRecommendations()
        let oldUpdateTime = oldUpdateStart.duration(to: clock.now)
        XCTAssertEqual(initial, reference)
        XCTAssertEqual(updated, updatedReference)
        XCTAssertNotEqual(updated, initial)
        print("400 recipes, four scene reads: reference \(oldInitialTime), cached \(initialTime)")
        print("400 recipes, after quantity edit: reference \(oldUpdateTime), cached \(updateTime)")
        #if DEBUG
        let budget = Duration.milliseconds(200)
        #else
        let budget = Duration.milliseconds(100)
        #endif
        XCTAssertLessThan(initialTime, budget)
        XCTAssertLessThan(updateTime, budget)
    }

    func testLoadRecipeDetailScoresOneRecipe() async throws {
        StubProtocol.handler = ServerModeTests.household
        defer { StubProtocol.handler = nil }
        let store = makeStore()
        try await store.connectServer(ServerModeTests.client())
        store.recipes += (0..<30).map { recipe(index: $0) }
        let initial = assertParity(store)
        let count = store.recommendationCache.evaluationCount
        let id = try XCTUnwrap(store.recipes.first?.id)
        let loaded = await store.loadRecipeDetail(id)
        XCTAssertTrue(loaded)
        let updated = assertParity(store)
        XCTAssertNotEqual(updated, initial)
        XCTAssertEqual(store.recommendationCache.evaluationCount - count, 1)
    }
}

private struct TestRandom {
    var state: UInt64

    mutating func index(_ count: Int) -> Int {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Int(state % UInt64(count))
    }
}
