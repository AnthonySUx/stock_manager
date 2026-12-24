import XCTest
@testable import StockManager

/// 餐计划（#115）：今日菜单是餐计划里今天的那几顿；分组、改日子、红绿灯、投票，以及连服务器时发出去的请求。
/// 服务器用 StubProtocol 回放：在 ServerModeTests.household 的家庭（成员 1 = 妈妈，菜谱 359）上加 /api/meals。
@MainActor
final class MealPlanTests: XCTestCase {

    private var requests: [(method: String, path: String, body: [String: Any], query: String?)] = []
    private var serverMeals: [String] = []
    private var nextMealID = 40
    /// GET /api/meals/{id} 回的那顿（拿掉最后一道菜后重新读）
    private var freshMeal: String?
    private var afterDeleteEntry: (() -> Void)?
    private var failCreate = false
    /// 新加的菜，服务器回话里带的上次做的日期
    private var addedCookedOn: String?
    /// 依次回给 POST …/cook、DELETE /api/meals… 的响应；用完了回正常的
    private var cookResponses: [(Int, String)] = []
    private var deleteResponses: [(Int, String)] = []

    override func tearDown() {
        StubProtocol.handler = nil
        super.tearDown()
    }

    // MARK: 本机（不连服务器）

    func testTrafficLightRule() {
        let a = UUID(), b = UUID()
        XCTAssertEqual(VoteLight([:]), .yellow, "no votes yet")
        XCTAssertEqual(VoteLight([a: .fine, b: .fine]), .yellow, "only 无所谓")
        XCTAssertEqual(VoteLight([a: .want, b: .fine]), .green, "someone wants it and nobody objects")
        XCTAssertEqual(VoteLight([a: .want, b: .pass]), .red, "anyone voting 不想吃 turns it red")
        XCTAssertEqual(VoteLight([a: .pass]), .red)
    }

    func testTodayMenuIsTodaysPartOfThePlan() {
        let store = localStore()
        let soup = store.recipes[0].id, rice = store.recipes[1].id
        store.meals = [
            PlannedMeal(day: .day(0), slot: .lunch, dishes: [MenuEntry(recipeID: soup, proposedBy: nil)]),
            PlannedMeal(day: .day(0), slot: .afternoonTea, dishes: [MenuEntry(recipeID: nil, text: "水果", proposedBy: nil)]),
            PlannedMeal(day: .day(0), slot: .dinner, status: .skipped, dishes: [MenuEntry(recipeID: rice, proposedBy: nil)]),
            PlannedMeal(day: .day(1), slot: .dinner, dishes: [MenuEntry(recipeID: rice, proposedBy: nil)]),
            PlannedMeal(day: .day(-2), slot: .lunch, dishes: [MenuEntry(recipeID: rice, proposedBy: nil)]),
            PlannedMeal(day: .day(-1), slot: .dinner, status: .done, dishes: [MenuEntry(recipeID: rice, proposedBy: nil)]),
        ]
        XCTAssertEqual(store.menu.count, 2, "skipped meals and other days are not on today's menu")
        XCTAssertEqual(store.menu.map(\.meal), [.lunch, .afternoonTea])
        XCTAssertEqual(store.todaySlots, [.breakfast, .lunch, .afternoonTea, .dinner], "afternoon tea shows up because today has one")
        XCTAssertTrue(store.isOnMenu(soup))
        XCTAssertFalse(store.isOnMenu(rice), "tomorrow's dinner is not today's menu")
        XCTAssertEqual(store.unfinishedEarlierMeals.map(\.day), [Date.day(-2, hour: 0)], "only earlier meals still planned")

        let week = store.planWeek(from: .now)
        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(week[0].meals.map(\.slot), [.lunch, .afternoonTea, .dinner], "today first, in slot order")
        XCTAssertEqual(week[1].meals.count, 1)
    }

    func testAddingToTheSameDayAndSlotJoinsThatMeal() {
        let store = localStore()
        let soup = store.recipes[0].id, rice = store.recipes[1].id
        store.propose(soup, origin: .library, meal: .dinner, day: .day(1))
        store.addDish(recipeID: rice, text: nil, day: .day(1), slot: .dinner)
        store.addDish(recipeID: nil, text: "  想出去吃  ", day: .day(1), slot: .dinner)
        XCTAssertEqual(store.meals.count, 1)
        XCTAssertEqual(store.meals[0].dishes.map(store.dishTitle), [store.recipes[0].name, store.recipes[1].name, "想出去吃"])
        XCTAssertFalse(store.addDish(recipeID: soup, text: nil, day: .day(1), slot: .dinner), "the same recipe twice in one meal is refused")
        store.addDish(recipeID: soup, text: nil, day: .day(1), slot: .lunch)
        XCTAssertEqual(store.meals.count, 2, "another slot is another meal")
    }

    func testMovingAMealToTheNextDay() {
        let store = localStore()
        store.propose(store.recipes[0].id, origin: .library, meal: .dinner, day: .now)
        let id = store.meals[0].id
        store.moveMeal(id, to: .day(1), slot: .lunch)
        XCTAssertTrue(store.menu.isEmpty, "moved off today's menu")
        XCTAssertEqual(store.meals(on: .day(1)).map(\.slot), [.lunch])
        XCTAssertEqual(store.meals[0].dishes.map(\.meal), [.lunch], "dishes follow the meal's slot")
    }

    func testRemovingTheLastDishDropsTheMealAndUndoPutsItBack() {
        let store = localStore()
        let soup = store.recipes[0].id
        store.propose(soup, origin: .library, meal: .lunch, day: .now)
        store.removeDish(store.menu[0].id)
        XCTAssertTrue(store.meals.isEmpty, "an empty meal without a note goes away")
        store.toast?.action?.run()
        XCTAssertEqual(store.menu.map(\.recipeID), [soup])
        XCTAssertEqual(store.menu.map(\.meal), [.lunch])
    }

    func testVotingTogglesMyVoteOnlyOnPlannedMeals() {
        let store = localStore()
        store.propose(store.recipes[0].id, origin: .library, meal: .lunch, day: .now)
        let dish = store.menu[0].id
        store.react(dish, .want)
        XCTAssertEqual(store.dish(dish)?.reactions[store.meID], .want)
        XCTAssertEqual(store.dish(dish)?.light, .green)
        store.react(dish, .want)
        XCTAssertNil(store.dish(dish)?.reactions[store.meID], "tapping the same vote again removes it")
        store.setMealSkipped(store.meals[0].id, true)
        store.react(dish, .pass)
        XCTAssertNil(store.dish(dish)?.reactions[store.meID], "no votes on a skipped meal")
    }

    func testCookingEveryDishFinishesTheMeal() {
        let store = localStore()
        store.propose(store.recipes[0].id, origin: .library, meal: .dinner, day: .now)
        store.addDish(recipeID: nil, text: "水果", day: .now, slot: .dinner)
        let meal = store.meals[0]
        store.cookMeal(meal.id, entryIDs: meal.cookableDishes.map(\.id), deductions: [], addToShopping: [])
        XCTAssertEqual(store.cookSession(forMeal: meal.id)?.recipeIDs, [store.recipes[0].id], "free text is skipped")
        store.finishCook(CookSession.key(meal: meal.id))
        XCTAssertNil(store.cookSession(forMeal: meal.id))
        XCTAssertEqual(store.plannedMeal(meal.id)?.status, .done)
        XCTAssertTrue(store.menu.first { !$0.isFreeText }?.isCooked == true)
    }

    /// 加入今日菜单的选菜页：看的是选中的这一餐，不是今天任何一餐
    func testTodayDishLooksOnlyAtTheChosenMeal() {
        let store = localStore()
        let recipe = store.recipes[0].id
        store.propose(recipe, origin: .library, meal: .dinner)
        XCTAssertNotNil(store.todayDish(recipe, in: .dinner))
        XCTAssertNil(store.todayDish(recipe, in: .breakfast), "on dinner only, so breakfast can still add it")
    }

    // MARK: 连服务器

    func testServerMealsBecomeTheTodayMenuAndThePlan() async throws {
        let today = APIDate.string(.now), yesterday = APIDate.string(.day(-1))
        serverMeals = [
            meal(10, date: today, slot: "lunch", entries: [
                entry(100, recipe: 359, title: "西红柿炒鸡蛋", votes: [(1, "want"), (2, "not_want")]),
                entry(101, text: "想出去吃", votes: []),
            ]),
            meal(11, date: today, slot: "breakfast", status: "done", entries: [entry(102, recipe: 359, title: "西红柿炒鸡蛋", votes: [])]),
            meal(12, date: yesterday, slot: "dinner", entries: [entry(103, recipe: 359, title: "西红柿炒鸡蛋", lastCooked: yesterday, cooked: true, votes: [])]),
            meal(13, date: today, slot: "late_night", entries: []),
        ]
        let store = try await connected()

        XCTAssertEqual(store.todaySlots, [.breakfast, .lunch, .dinner, .lateNight])
        let lunch = try XCTUnwrap(store.todayMeal(.lunch))
        let local = try XCTUnwrap(store.recipe(RemoteID.uuid(.recipe, 359))?.name)
        XCTAssertEqual(lunch.dishes.map(store.dishTitle), [local, "想出去吃"], "recipes use the local recipe name")
        XCTAssertEqual(lunch.dishes[0].reactions[store.meID], .want)
        XCTAssertEqual(lunch.dishes[0].light, .red, "an archived member's 不想吃 still counts")
        XCTAssertTrue(lunch.dishes[1].isFreeText)
        XCTAssertTrue(store.todayMeal(.breakfast)?.dishes.allSatisfy(\.isCooked) == true, "a done meal's dishes are cooked")
        let earlier = try XCTUnwrap(store.unfinishedEarlierMeals.first)
        XCTAssertTrue(earlier.dishes[0].isCooked, "cooked in this meal, though the meal is still planned")
    }

    // MARK: 审查 #253 的回归测试

    /// 1. 这台设备上新建的饭刷新后还用本机 id：做饭进度、投票表都还对得上
    func testRefreshKeepsLocalIDsOfMealsCreatedHere() async throws {
        let store = try await connected()
        let recipe = RemoteID.uuid(.recipe, 359)
        store.propose(recipe, origin: .library, meal: .dinner, day: .now)
        await store.waitForPendingWrites()
        let local = try XCTUnwrap(store.todayMeal(.dinner))
        let dish = try XCTUnwrap(local.dishes.first)
        XCTAssertEqual(store.backendID(local.id, .meal), 40)
        let key = CookSession.key(meal: local.id)
        store.startCookSession(key: key, title: "晚餐", meal: .dinner, mealID: local.id, recipeIDs: [recipe], entryIDs: [dish.id])
        defer { store.abandonCook(key); store.clearCookState() }

        serverMeals = [meal(40, date: APIDate.string(.now), slot: "dinner", entries: [entry(400, recipe: 359, title: "西红柿炒鸡蛋", votes: [])])]
        await store.refreshFromServer()
        XCTAssertEqual(store.todayMeal(.dinner)?.id, local.id, "the meal keeps the ID the cook session holds")
        XCTAssertEqual(store.todayMeal(.dinner)?.dishes.first?.id, dish.id)
        XCTAssertNotNil(store.cookSession(forMeal: local.id))
        XCTAssertEqual(store.meals.count, 1, "no second copy of the meal")

        // 重开 App：存下的进度换成服务器的 id
        let restored = try XCTUnwrap(store.cookSession(key)).remapped([local.id: 40, dish.id: 400])
        XCTAssertEqual(restored.mealID, RemoteID.uuid(.meal, 40))
        XCTAssertEqual(restored.key, CookSession.key(meal: RemoteID.uuid(.meal, 40)))
        XCTAssertEqual(restored.entryIDs, [RemoteID.uuid(.mealEntry, 400)])
    }

    func testRemovingTheLastDishKeepsADishSomeoneElseJustAdded() async throws {
        let store = try await connected()
        store.propose(RemoteID.uuid(.recipe, 359), origin: .library, meal: .lunch, day: .now)
        await store.waitForPendingWrites()
        let local = try XCTUnwrap(store.todayMeal(.lunch))
        let dish = try XCTUnwrap(local.dishes.first)
        XCTAssertEqual(store.backendID(local.id, .meal), 40)
        XCTAssertEqual(store.backendID(dish.id, .mealEntry), 400)
        requests.removeAll()
        afterDeleteEntry = { [unowned self] in
            self.freshMeal = self.meal(40, date: APIDate.string(.now), slot: "lunch", entries: [self.entry(405, text: "饺子", votes: [])])
        }
        store.removeDish(dish.id)
        await store.waitForPendingWrites()

        assertLastDishRequest(mealID: 40, entryID: 400)
        XCTAssertEqual(store.plannedMeal(local.id)?.dishes.map(\.id), [RemoteID.uuid(.mealEntry, 405)])
        XCTAssertNil(store.banner)
    }

    func testRemovingTheLastDishKeepsANoteSomeoneElseJustAdded() async throws {
        serverMeals = [meal(10, date: APIDate.string(.now), slot: "lunch", entries: [entry(100, text: "米饭", votes: [])])]
        let store = try await connected()
        afterDeleteEntry = { [unowned self] in
            self.freshMeal = self.meal(10, date: APIDate.string(.now), slot: "lunch", note: "不要放葱", entries: [])
        }
        store.removeDish(RemoteID.uuid(.mealEntry, 100))
        await store.waitForPendingWrites()

        assertLastDishRequest()
        XCTAssertEqual(store.plannedMeal(RemoteID.uuid(.meal, 10))?.note, "不要放葱")
        XCTAssertEqual(store.plannedMeal(RemoteID.uuid(.meal, 10))?.dishes, [])
        XCTAssertNil(store.banner)
    }

    func testRemovingTheLastDishAcceptsTheServerDeletingTheMeal() async throws {
        serverMeals = [meal(10, date: APIDate.string(.now), slot: "lunch", entries: [entry(100, text: "米饭", votes: [])])]
        let store = try await connected()
        store.removeDish(RemoteID.uuid(.mealEntry, 100))
        await store.waitForPendingWrites()

        assertLastDishRequest()
        XCTAssertNil(store.plannedMeal(RemoteID.uuid(.meal, 10)))
        XCTAssertNil(store.banner)
    }

    func testRemovingTheLastDishOnAnOlderServerLeavesTheEmptyMealAlone() async throws {
        serverMeals = [meal(10, date: APIDate.string(.now), slot: "lunch", entries: [entry(100, text: "米饭", votes: [])])]
        let store = try await connected()
        afterDeleteEntry = { [unowned self] in
            self.freshMeal = self.meal(10, date: APIDate.string(.now), slot: "lunch", entries: [])
        }
        store.removeDish(RemoteID.uuid(.mealEntry, 100))
        await store.waitForPendingWrites()

        assertLastDishRequest()
        XCTAssertNil(store.banner)
    }

    private func assertLastDishRequest(mealID: Int = 10, entryID: Int = 100, file: StaticString = #filePath, line: UInt = #line) {
        let writes = requests.filter { $0.method != "GET" }
        XCTAssertEqual(writes.map { "\($0.method) \($0.path)" }, ["DELETE /api/meals/\(mealID)/entries/\(entryID)"], file: file, line: line)
        XCTAssertEqual(writes.first?.query, "delete_empty_meal=true", file: file, line: line)
        XCTAssertTrue(requests.contains { $0.method == "GET" && $0.path == "/api/meals/\(mealID)" }, file: file, line: line)
    }

    /// 3. 没建成的饭不留在本机；点重试放回来再建
    func testAFailedCreateDoesNotLeaveALocalOnlyMeal() async throws {
        let store = try await connected()
        failCreate = true
        store.propose(RemoteID.uuid(.recipe, 359), origin: .library, meal: .dinner, day: .day(1))
        await store.waitForPendingWrites()
        XCTAssertTrue(store.meals.isEmpty, "the failed meal is gone")
        await store.refreshFromServer()
        XCTAssertTrue(store.meals.isEmpty, "a refresh does not bring it back")
        let retry = try XCTUnwrap(store.banner?.retry)

        failCreate = false
        retry()
        await store.waitForPendingWrites()
        XCTAssertEqual(store.meals.count, 1)
        XCTAssertEqual(store.backendID(store.meals[0].id, .meal), 40)
        XCTAssertTrue(store.mealsAwaitingCreate.isEmpty)
    }

    /// 4. 「做好了」看的是这顿饭，不是菜谱最近一次哪天做的；同一餐有几顿时打开还有菜要做的那顿
    func testCookedStateBelongsToTheMealAndStartOpensAMealWithDishesLeft() async throws {
        let today = APIDate.string(.now)
        serverMeals = [
            meal(10, date: today, slot: "lunch", entries: [entry(100, recipe: 359, title: "米饭", lastCooked: today, cooked: true, votes: [])]),
            meal(11, date: today, slot: "dinner", status: "done", entries: [entry(110, recipe: 359, title: "米饭", lastCooked: today, votes: [])]),
            meal(12, date: today, slot: "dinner", entries: [entry(120, recipe: 359, title: "米饭", lastCooked: today, votes: [])]),
        ]
        let store = try await connected()
        XCTAssertTrue(store.plannedMeal(RemoteID.uuid(.meal, 10))?.dishes[0].isCooked == true)
        XCTAssertFalse(store.plannedMeal(RemoteID.uuid(.meal, 12))?.dishes[0].isCooked == true,
                       "rice cooked at lunch is not cooked in a planned dinner")
        XCTAssertEqual(store.todayMeal(.dinner)?.id, RemoteID.uuid(.meal, 11))
        XCTAssertEqual(store.todayMealToCook(.dinner)?.id, RemoteID.uuid(.meal, 12), "the done meal is skipped")
    }

    func testPlanningSendsCreateThenAddEntry() async throws {
        let store = try await connected()
        let recipe = store.recipes[0].id
        let tomorrow = APIDate.string(.day(1))
        store.propose(recipe, origin: .library, meal: .dinner, day: .day(1))
        store.addDish(recipeID: nil, text: "想出去吃", day: .day(1), slot: .dinner)
        await store.waitForPendingWrites()

        let create = try XCTUnwrap(requests.first { $0.method == "POST" && $0.path == "/api/meals" })
        XCTAssertEqual(create.body["date"] as? String, tomorrow)
        XCTAssertEqual(create.body["slot"] as? String, "dinner")
        XCTAssertEqual((create.body["entries"] as? [[String: Any]])?.first?["recipe_id"] as? Int, 359)
        let add = try XCTUnwrap(requests.first { $0.method == "POST" && $0.path == "/api/meals/40/entries" },
                                "the second dish goes into the meal the server just created")
        XCTAssertEqual(add.body["text"] as? String, "想出去吃")
        XCTAssertEqual(store.backendID(store.meals[0].id, .meal), 40)
        XCTAssertEqual(store.backendID(store.meals[0].dishes[1].id, .mealEntry), 401)
    }

    // MARK: 刚加的菜「N 天前吃过」（#189）

    func testADishAddedToANewMealShowsWhenItWasLastCookedWithoutARefresh() async throws {
        let store = try await connected()
        addedCookedOn = store.householdToday()
        store.propose(RemoteID.uuid(.recipe, 359), origin: .library, meal: .dinner, day: .day(1))
        XCTAssertNil(store.lastCookedText(store.meals[0].dishes[0]), "not known yet: say nothing, not 还没做过")
        await store.waitForPendingWrites()
        XCTAssertFalse(requests.contains { $0.method == "GET" }, "no refresh was needed")
        XCTAssertEqual(store.lastCookedText(store.meals[0].dishes[0]), L("今天吃过"))
    }

    func testADishAddedToAnExistingMealShowsWhenItWasLastCookedWithoutARefresh() async throws {
        serverMeals = [meal(10, date: APIDate.string(.now), slot: "lunch", entries: [entry(100, text: "米饭", votes: [])])]
        let store = try await connected()
        addedCookedOn = store.householdToday()
        store.addDish(recipeID: RemoteID.uuid(.recipe, 359), text: nil, day: .now, slot: .lunch)
        XCTAssertNil(store.lastCookedText(store.meals[0].dishes[1]), "not known yet")
        await store.waitForPendingWrites()
        XCTAssertFalse(requests.contains { $0.method == "GET" })
        XCTAssertEqual(store.lastCookedText(store.meals[0].dishes[1]), L("今天吃过"))
    }

    func testADishNeverCookedSaysSoOnlyOnceTheServerHasAnswered() async throws {
        let store = try await connected()
        store.propose(RemoteID.uuid(.recipe, 359), origin: .library, meal: .dinner, day: .day(1))
        XCTAssertNil(store.lastCookedText(store.meals[0].dishes[0]))
        await store.waitForPendingWrites()
        XCTAssertEqual(store.lastCookedText(store.meals[0].dishes[0]), L("还没做过"))

        // 没连服务器时，做饭记录都在这台设备上：没有就是没做过
        let local = localStore()
        local.cookHistory = [:]
        local.propose(local.recipes[0].id, origin: .library, meal: .dinner, day: .day(1))
        XCTAssertEqual(local.lastCookedText(local.meals[0].dishes[0]), L("还没做过"))
    }

    func testADishAddedAgainUsesTheDateItsOtherMealAlreadyHas() async throws {
        let today = APIDate.string(.now)
        serverMeals = [meal(10, date: today, slot: "lunch", entries: [entry(100, recipe: 359, title: "西红柿炒鸡蛋", lastCooked: "2026-12-01", votes: [])])]
        let store = try await connected()
        store.propose(RemoteID.uuid(.recipe, 359), origin: .library, meal: .dinner, day: .day(1))
        let added = try XCTUnwrap(store.meals(on: .day(1)).first?.dishes.first)
        XCTAssertEqual(store.lastCooked(added), "2026-12-01", "known from the lunch, before the server answers")
    }

    func testVoteMoveSkipNoteOrderAndDeleteRequests() async throws {
        let today = APIDate.string(.now), tomorrow = APIDate.string(.day(1))
        serverMeals = [meal(10, date: today, slot: "lunch", entries: [
            entry(100, recipe: 359, title: "西红柿炒鸡蛋", votes: []),
            entry(101, text: "汤", votes: []),
        ])]
        let store = try await connected()
        let mealID = RemoteID.uuid(.meal, 10)
        let dish = RemoteID.uuid(.mealEntry, 100)

        store.react(dish, .pass)
        store.react(dish, .pass)
        store.moveMeal(mealID, to: .day(1), slot: .dinner)
        store.setMealNote(mealID, "奶奶来吃饭")
        store.reorderDishes(mealID, [RemoteID.uuid(.mealEntry, 101), dish])
        store.setMealSkipped(mealID, true)
        store.deleteMeal(mealID)
        await store.waitForPendingWrites()

        let writes = requests.filter { $0.method != "GET" }
        XCTAssertEqual(writes.map { "\($0.method) \($0.path)" }, [
            "PUT /api/meals/10/entries/100/vote",
            "DELETE /api/meals/10/entries/100/vote",
            "PATCH /api/meals/10",
            "PATCH /api/meals/10",
            "PUT /api/meals/10/entries/order",
            "POST /api/meals/10/status",
            "DELETE /api/meals/10",
        ])
        XCTAssertEqual(writes[0].body["value"] as? String, "not_want")
        XCTAssertEqual(writes[2].body["date"] as? String, tomorrow)
        XCTAssertEqual(writes[2].body["slot"] as? String, "dinner")
        XCTAssertNil(writes[2].body["note"], "moving leaves the note alone")
        XCTAssertEqual(writes[3].body["note"] as? String, "奶奶来吃饭")
        XCTAssertEqual(writes[4].body["entry_ids"] as? [Int], [101, 100])
        XCTAssertEqual(writes[5].body["status"] as? String, "skipped")
        XCTAssertTrue(store.meals.isEmpty)
    }

    func testCookingAPlannedMealSendsItsID() async throws {
        serverMeals = [meal(10, date: APIDate.string(.now), slot: "dinner", entries: [entry(100, recipe: 359, title: "西红柿炒鸡蛋", votes: [])])]
        let store = try await connected()
        let mealID = RemoteID.uuid(.meal, 10)
        let egg = try XCTUnwrap(store.items.first { $0.name == "鸡蛋" })
        store.commit("开始做饭", toast: nil) {
            store.cookMeal(mealID, entryIDs: [RemoteID.uuid(.mealEntry, 100)],
                           deductions: [AppStore.Deduction(itemID: egg.id, amount: 2)], addToShopping: [])
        }
        store.finishCook(CookSession.key(meal: mealID))
        await store.waitForPendingWrites()
        // 烹饪进度存在设备上：别留给后面的测试
        defer { store.abandonCook(CookSession.key(meal: mealID)); store.clearCookState() }
        let cook = try XCTUnwrap(requests.first { $0.path == "/api/recipes/359/cook" })
        XCTAssertEqual(cook.body["meal_id"] as? Int, 10)
    }

    func testAnItemSplitBetweenDishesCountsAsOneInTheLog() async throws {
        serverMeals = [meal(10, date: APIDate.string(.now), slot: "dinner", entries: [entry(100, recipe: 359, title: "西红柿炒鸡蛋", votes: [])])]
        let store = try await connected()
        let mealID = RemoteID.uuid(.meal, 10)
        let egg = try XCTUnwrap(store.items.first { $0.name == "鸡蛋" })
        let recipe = RemoteID.uuid(.recipe, 359)
        let split = [AppStore.Deduction(itemID: egg.id, amount: 2, recipeID: recipe),
                     AppStore.Deduction(itemID: egg.id, amount: 1, recipeID: recipe, occurrence: 1)]
        XCTAssertEqual(AppStore.itemCount(split), 1)
        store.commit("开始做饭", toast: nil) {
            store.cookMeal(mealID, entryIDs: [RemoteID.uuid(.mealEntry, 100)], deductions: split, addToShopping: [])
        }
        store.finishCook(CookSession.key(meal: mealID))
        await store.waitForPendingWrites()
        defer { store.abandonCook(CookSession.key(meal: mealID)); store.clearCookState() }
        XCTAssertTrue(store.activities.contains { $0.text.contains("扣减 1 项") }, store.activities.map(\.text).joined(separator: "\n"))
    }

    func testCopyingAMealToAnotherSpace() async throws {
        serverMeals = [meal(10, date: APIDate.string(.now), slot: "dinner", entries: [entry(100, recipe: 359, title: "西红柿炒鸡蛋", votes: [])])]
        let store = try await connected()
        let space = API.Space(id: 5, kind: "personal", name: "我自己", memberCount: 1, canRemove: false)
        await store.copyMeal(RemoteID.uuid(.meal, 10), to: space)
        let copy = try XCTUnwrap(requests.first { $0.path == "/api/meals/10/copy" })
        XCTAssertEqual(copy.body["target_space_id"] as? Int, 5)
        XCTAssertEqual(copy.body["status"] as? String, "planned", "a planned meal stays planned in the other space")
        XCTAssertEqual(store.toast?.text, "已复制到「我自己」")
    }

    // MARK: 第二次审查 #253 的回归测试

    /// 从今日菜单单做一道（扣库存）：带上这顿饭的 meal_id，刷新后还是做好了
    func testCookingOneDishFromThePlanSendsItsMealID() async throws {
        serverMeals = [meal(10, date: APIDate.string(.now), slot: "dinner", entries: [
            entry(100, recipe: 359, title: "西红柿炒鸡蛋", votes: []), entry(101, text: "汤", votes: []),
        ])]
        let store = try await connected()
        let recipe = RemoteID.uuid(.recipe, 359)
        let egg = try XCTUnwrap(store.items.first { $0.name == "鸡蛋" })
        defer { store.abandonCook(CookSession.key(recipe)); store.clearCookState() }
        store.commit("开始做饭", toast: nil) {
            store.cook(recipe, deductions: [AppStore.Deduction(itemID: egg.id, amount: 1)], addToShopping: [],
                       menuEntryID: RemoteID.uuid(.mealEntry, 100))
        }
        store.markDishDone(CookSession.key(recipe), recipeID: recipe)
        await store.waitForPendingWrites()
        let cook = try XCTUnwrap(requests.first { $0.path == "/api/recipes/359/cook" })
        XCTAssertEqual(cook.body["meal_id"] as? Int, 10)
    }

    /// 「记为做过」（选的食材都没扣成）也带上 meal_id
    func testRecordingWithoutDeductingKeepsTheMealID() async throws {
        serverMeals = [meal(10, date: APIDate.string(.now), slot: "dinner", entries: [entry(100, recipe: 359, title: "西红柿炒鸡蛋", votes: [])])]
        let store = try await connected()
        let recipe = RemoteID.uuid(.recipe, 359)
        let egg = try XCTUnwrap(store.items.first { $0.name == "鸡蛋" })
        defer { store.abandonCook(CookSession.key(recipe)); store.clearCookState() }
        cookResponses = [(409, #"{"code":"cook_nothing_consumed"}"#)]
        store.commit("开始做饭", toast: nil) {
            store.cook(recipe, deductions: [AppStore.Deduction(itemID: egg.id, amount: 1)], addToShopping: [],
                       menuEntryID: RemoteID.uuid(.mealEntry, 100))
        }
        store.markDishDone(CookSession.key(recipe), recipeID: recipe)
        await store.waitForPendingWrites()
        let record = try XCTUnwrap(store.banner?.retry, "asks whether to record it without deducting")
        record()
        await store.waitForPendingWrites()
        let cooks = requests.filter { $0.path == "/api/recipes/359/cook" }
        XCTAssertEqual(cooks.count, 2)
        XCTAssertEqual(cooks.last?.body["meal_id"] as? Int, 10)
        XCTAssertEqual((cooks.last?.body["consume_items"] as? [Any])?.count, 0)
    }

    /// 做着做着加的一道本来就在这顿饭里：算这顿饭的
    func testAddingAPlannedDishWhileCookingSendsTheMealID() async throws {
        serverMeals = [meal(10, date: APIDate.string(.now), slot: "dinner", entries: [entry(100, recipe: 359, title: "西红柿炒鸡蛋", votes: [])])]
        let store = try await connected()
        let mealID = RemoteID.uuid(.meal, 10)
        let key = CookSession.key(meal: mealID)
        let egg = try XCTUnwrap(store.items.first { $0.name == "鸡蛋" })
        defer { store.abandonCook(key); store.clearCookState() }
        store.startCookSession(key: key, title: "dinner", meal: .dinner, mealID: mealID, recipeIDs: [], entryIDs: [])
        store.commit("开始做饭", toast: nil) {
            store.addDishToCook(key, recipeID: RemoteID.uuid(.recipe, 359),
                                deductions: [AppStore.Deduction(itemID: egg.id, amount: 1)], addToShopping: [])
        }
        store.markDishDone(key, recipeID: RemoteID.uuid(.recipe, 359))
        await store.waitForPendingWrites()
        XCTAssertEqual(requests.first { $0.path == "/api/recipes/359/cook" }?.body["meal_id"] as? Int, 10)
        XCTAssertEqual(store.cookSession(key)?.entryIDs, [RemoteID.uuid(.mealEntry, 100)])
    }

    /// 没扣库存时服务器上没有做饭记录：做到一半刷新，点过「做好了」的菜还是做好了
    func testDishesDoneInACookSessionStayCookedAfterRefresh() async throws {
        serverMeals = [meal(10, date: APIDate.string(.now), slot: "dinner", entries: [
            entry(100, recipe: 359, title: "西红柿炒鸡蛋", votes: []), entry(101, recipe: 359, title: "西红柿炒鸡蛋", votes: []),
        ])]
        let store = try await connected()
        let mealID = RemoteID.uuid(.meal, 10)
        let key = CookSession.key(meal: mealID)
        defer { store.abandonCook(key); store.clearCookState() }
        store.cookMeal(mealID, entryIDs: [RemoteID.uuid(.mealEntry, 100)], deductions: [], addToShopping: [])
        store.markDishDone(key, recipeID: RemoteID.uuid(.recipe, 359))
        await store.refreshFromServer()
        XCTAssertEqual(store.plannedMeal(mealID)?.dishes.map(\.isCooked), [true, false])
    }

    /// 不扣库存做完：服务器记一次做过（不动库存），进度收掉后刷新也不会变回没做
    func testFinishingAPlannedDishWithoutDeductingRecordsItOnce() async throws {
        let today = APIDate.string(.now)
        func dinner(cooked: Bool) -> String {
            meal(10, date: today, slot: "dinner", entries: [
                entry(100, recipe: 359, title: "西红柿炒鸡蛋", cooked: cooked, votes: []), entry(101, recipe: 360, title: "米饭", votes: []),
            ])
        }
        serverMeals = [dinner(cooked: false)]
        let store = try await connected()
        let recipe = RemoteID.uuid(.recipe, 359), dish = RemoteID.uuid(.mealEntry, 100)
        let key = CookSession.key(recipe)
        defer { store.abandonCook(key); store.clearCookState() }
        store.cook(recipe, deductions: [], addToShopping: [], menuEntryID: dish)
        await store.waitForPendingWrites()
        XCTAssertFalse(requests.contains { $0.path.hasSuffix("/cook") }, "looking at the steps is not cooking")

        store.markDishDone(key, recipeID: recipe)
        store.finishCook(key)
        await store.waitForPendingWrites()
        let cooks = requests.filter { $0.path == "/api/recipes/359/cook" }
        XCTAssertEqual(cooks.count, 1)
        XCTAssertEqual(cooks.first?.body["meal_id"] as? Int, 10)
        XCTAssertEqual((cooks.first?.body["consume_items"] as? [Any])?.count, 0)
        serverMeals = [dinner(cooked: !cooks.isEmpty)]
        await store.refreshFromServer()
        XCTAssertEqual(store.dish(dish)?.isCooked, true)
    }

    /// 做好时记一次，收尾不再记第二次；单做、不在餐计划里的菜没扣库存也不记
    func testFinishingDoesNotRecordTwiceOrOutsideThePlan() async throws {
        serverMeals = [meal(10, date: APIDate.string(.now), slot: "dinner", entries: [entry(100, recipe: 359, title: "西红柿炒鸡蛋", votes: [])])]
        let store = try await connected()
        let recipe = RemoteID.uuid(.recipe, 359)
        let egg = try XCTUnwrap(store.items.first { $0.name == "鸡蛋" })
        defer { store.clearCookState() }
        store.cook(recipe, deductions: [], addToShopping: [], menuEntryID: nil)
        store.finishCook(CookSession.key(recipe))
        await store.waitForPendingWrites()
        XCTAssertFalse(requests.contains { $0.path.hasSuffix("/cook") })

        store.cook(recipe, deductions: [AppStore.Deduction(itemID: egg.id, amount: 1)], addToShopping: [],
                   menuEntryID: RemoteID.uuid(.mealEntry, 100))
        store.finishCook(CookSession.key(recipe))
        await store.waitForPendingWrites()
        XCTAssertEqual(requests.filter { $0.path.hasSuffix("/cook") }.count, 1)
    }

    /// 这顿饭已经被别人做完：以服务器为准，不留一个重试也清不掉的错误
    func testRecordingOnAMealSomeoneFinishedIsNotAnError() async throws {
        let entries = [entry(100, recipe: 359, title: "西红柿炒鸡蛋", votes: []), entry(101, recipe: 360, title: "米饭", votes: [])]
        serverMeals = [meal(10, date: APIDate.string(.now), slot: "dinner", entries: entries)]
        let store = try await connected()
        let recipe = RemoteID.uuid(.recipe, 359)
        defer { store.clearCookState() }
        store.cook(recipe, deductions: [], addToShopping: [], menuEntryID: RemoteID.uuid(.mealEntry, 100))
        serverMeals = [meal(10, date: APIDate.string(.now), slot: "dinner", status: "done", entries: entries)]
        cookResponses = [(409, #"{"code":"meal_not_planned"}"#)]
        store.finishCook(CookSession.key(recipe))
        await store.waitForPendingWrites()
        XCTAssertNil(store.banner)
        XCTAssertEqual(store.plannedMeal(RemoteID.uuid(.meal, 10))?.status, .done)
    }

    /// 拿掉最后一道菜时这顿饭已经被别人删了：不算失败
    func testRemovingTheLastDishOfAMealSomeoneDeletedIsNotAnError() async throws {
        serverMeals = [meal(10, date: APIDate.string(.now), slot: "lunch", entries: [entry(100, recipe: 359, title: "西红柿炒鸡蛋", votes: [])])]
        let store = try await connected()
        freshMeal = nil   // GET /api/meals/10 → 404 meal_not_found
        store.removeDish(RemoteID.uuid(.mealEntry, 100))
        await store.waitForPendingWrites()
        XCTAssertNil(store.banner)
        XCTAssertFalse(requests.contains { $0.method == "DELETE" && $0.path == "/api/meals/10" })

        // 删这道菜时整顿已经没了
        serverMeals = [meal(11, date: APIDate.string(.now), slot: "dinner", entries: [entry(110, recipe: 359, title: "西红柿炒鸡蛋", votes: [])])]
        await store.refreshFromServer()
        deleteResponses = [(404, #"{"code":"meal_not_found"}"#)]
        store.removeDish(RemoteID.uuid(.mealEntry, 110))
        await store.waitForPendingWrites()
        XCTAssertNil(store.banner)
    }

    /// 删一顿饭第一次没回来，重试时服务器说已经没有了：当作删成了（重试的 DELETE 回 404，204 的请求也认）
    func testARetriedMealDeleteThatFindsNothingSucceeds() async throws {
        serverMeals = [meal(10, date: APIDate.string(.now), slot: "lunch", entries: [entry(100, recipe: 359, title: "西红柿炒鸡蛋", votes: [])])]
        let store = try await connected()
        deleteResponses = [(500, #"{"code":"internal_error"}"#), (404, #"{"code":"meal_not_found"}"#)]
        store.deleteMeal(RemoteID.uuid(.meal, 10))
        await store.waitForPendingWrites()
        let retry = try XCTUnwrap(store.banner?.retry)
        serverMeals = []
        retry()
        await store.waitForPendingWrites()
        XCTAssertNil(store.banner, "the retry counts as done")
        XCTAssertEqual(requests.filter { $0.method == "DELETE" }.count, 2)
    }

    // MARK: 工具

    private func localStore() -> AppStore {
        let store = AppStore()
        store.apply(MockData.demoFamily(language: .chinese))
        store.meals = []
        return store
    }

    private func connected() async throws -> AppStore {
        StubProtocol.handler = { [unowned self] request in self.handle(request) }
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        requests.removeAll()
        return store
    }

    private func handle(_ request: URLRequest) -> (Int, String) {
        let method = request.httpMethod ?? "GET"
        let path = request.url!.path
        let body = request.bodyStreamData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        requests.append((method, path, body, request.url?.query))
        switch (method, path) {
        case ("GET", "/api/meals"):
            return (200, "[" + serverMeals.joined(separator: ",") + "]")
        case ("GET", let p) where p.hasPrefix("/api/meals/"):
            return freshMeal.map { (200, $0) } ?? (404, #"{"code":"meal_not_found"}"#)
        case ("POST", "/api/meals") where failCreate:
            return (500, #"{"code":"internal_error"}"#)
        case ("POST", "/api/meals"):
            let id = nextMealID
            nextMealID += 1
            let entries = (body["entries"] as? [[String: Any]] ?? []).enumerated().map { i, e in
                entry(id * 10 + i, recipe: e["recipe_id"] as? Int, text: e["text"] as? String, title: (e["text"] as? String) ?? "菜", lastCooked: addedCookedOn, votes: [])
            }
            let created = meal(id, date: body["date"] as! String, slot: body["slot"] as! String, entries: entries)
            serverMeals.append(created)   // 和真的服务器一样，之后的刷新读得到这顿
            return (201, created)
        case ("POST", let p) where p.hasSuffix("/entries"):
            let id = Int(p.split(separator: "/")[2])!
            return (201, meal(id, date: APIDate.string(.day(1)), slot: "dinner", entries: [
                entry(id * 10, recipe: 359, title: "西红柿炒鸡蛋", votes: []),
                entry(id * 10 + 1, recipe: body["recipe_id"] as? Int, text: body["text"] as? String, title: body["text"] as? String ?? "菜",
                      lastCooked: addedCookedOn, votes: []),
            ]))
        case ("PUT", let p) where p.hasSuffix("/vote"):
            return (200, entry(100, recipe: 359, title: "西红柿炒鸡蛋", votes: [(1, body["value"] as? String ?? "want")]))
        case ("DELETE", let p) where p.hasPrefix("/api/meals"):
            if p.contains("/entries/") { afterDeleteEntry?() }
            return deleteResponses.isEmpty ? (204, "") : deleteResponses.removeFirst()
        case ("PATCH", let p) where p.hasPrefix("/api/meals"),
             ("PUT", let p) where p.hasSuffix("/order"),
             ("POST", let p) where p.hasSuffix("/status"),
             ("POST", let p) where p.hasSuffix("/copy"):
            let id = Int(p.split(separator: "/")[2])!
            return (200, meal(id, date: APIDate.string(.now), slot: "dinner", entries: []))
        case ("POST", let p) where p.hasSuffix("/cook") && !cookResponses.isEmpty:
            return cookResponses.removeFirst()
        case ("POST", let p) where p.hasSuffix("/cook"):
            return (200, #"{"usage_history_id": 1, "message": "ok", "recipe_id": 359, "title": "西红柿炒鸡蛋的做法", "lines": []}"#)
        default:
            return ServerModeTests.household(request)
        }
    }

    private func meal(_ id: Int, date: String, slot: String, status: String = "planned", note: String? = nil, entries: [String]) -> String {
        #"""
        {"id": \#(id), "date": "\#(date)", "slot": "\#(slot)", "status": "\#(status)", "note": \#(note.map { "\"" + $0 + "\"" } ?? "null"), "created_by_member_id": 1,
         "created_at": "2026-12-13T00:00:00", "updated_at": "2026-12-13T00:00:00", "entries": [\#(entries.joined(separator: ","))]}
        """#
    }

    private func entry(_ id: Int, recipe: Int? = nil, text: String? = nil, title: String? = nil, lastCooked: String? = nil,
                       cooked: Bool = false, votes: [(Int, String)]) -> String {
        let voteJSON = votes.map { #"{"member_id": \#($0.0), "value": "\#($0.1)", "updated_at": "2026-12-13T00:00:00", "member_archived": \#($0.0 == 2)}"# }
        return #"""
        {"id": \#(id), "position": \#(id % 10), "recipe_id": \#(recipe.map(String.init) ?? "null"),
         "text": \#(text.map { "\"\($0)\"" } ?? "null"), "title": "\#(title ?? text ?? "")",
         "last_cooked_on": \#(lastCooked.map { "\"\($0)\"" } ?? "null"), "cooked": \#(cooked), "votes": [\#(voteJSON.joined(separator: ","))]}
        """#
    }
}
