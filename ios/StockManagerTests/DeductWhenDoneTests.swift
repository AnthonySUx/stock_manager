import XCTest
@testable import StockManager

/// 开始做只确认用量，做好一道才扣一道、记一道（#273）。
/// 假服务器和真的一样：扣库存、记做饭记录、这顿饭的菜都做过了才改成 done。
@MainActor
final class DeductWhenDoneTests: XCTestCase {
    private var requests: [(method: String, path: String, body: [String: Any])] = []
    private var eggs = 6.0
    private var eggUnit = "个"
    /// 做饭记录：菜谱 + 带没带 meal_id
    private var cooked: [(recipe: Int, meal: Int?)] = []
    private var entries: [(id: Int, recipe: Int)] = [(100, 359), (101, 360)]
    private var mealStatus = "planned"
    private var failNextCook = false
    /// 断网：写入都失败，读也读不到
    private var offline = false
    private var failCooksOf: Set<Int> = []
    private var deletedRecipes: Set<Int> = []
    private var consumed: [String] = []

    private let mealID = RemoteID.uuid(.meal, 10)
    private let tomato = RemoteID.uuid(.recipe, 359), steamed = RemoteID.uuid(.recipe, 360)
    private let egg = RemoteID.uuid(.item, 7)
    private var key: String { CookSession.key(meal: mealID) }

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: AppStore.cookStateKey)
    }

    override func tearDown() {
        StubProtocol.handler = nil
        UserDefaults.standard.removeObject(forKey: AppStore.cookStateKey)
        super.tearDown()
    }

    // MARK: 开始、做好、收尾

    func testStartingAMealOnlyConfirmsTheAmounts() async throws {
        let store = try await cookingDinner()
        XCTAssertTrue(writes.isEmpty, "\(writes)")
        XCTAssertEqual(store.item(egg)?.quantity, 6)
        XCTAssertEqual(store.plannedMeal(mealID)?.dishes.map(\.isCooked), [false, false])
        XCTAssertEqual(store.cookSession(key)?.portions.map { $0.pendingAmounts.map(\.amount) }, [[3], [2]])
    }

    func testEachDishIsDeductedAndRecordedWhenItIsDone() async throws {
        let store = try await cookingDinner()
        store.commit("这道做好了", toast: nil) { store.markDishDone(self.key, recipeID: self.tomato) }
        XCTAssertEqual(store.item(egg)?.quantity, 3, "stock changes together with 做好了")
        await store.waitForPendingWrites()
        XCTAssertEqual(writes, ["POST /api/recipes/359/cook"])
        XCTAssertEqual(requests.last { $0.method == "POST" }?.body["meal_id"] as? Int, 10)
        XCTAssertEqual(eggs, 3)
        XCTAssertEqual(store.plannedMeal(mealID)?.dishes.map(\.isCooked), [true, false])
        XCTAssertEqual(mealStatus, "planned")
        XCTAssertEqual(store.plannedMeal(mealID)?.status, .planned)

        store.commit("这道做好了", toast: nil) { store.markDishDone(self.key, recipeID: self.steamed) }
        await store.waitForPendingWrites()
        XCTAssertEqual(eggs, 1)
        XCTAssertEqual(mealStatus, "done")
        store.commit("完成这顿饭", toast: nil) { store.finishCook(self.key) }
        await store.waitForPendingWrites()
        XCTAssertEqual(cooked.map(\.recipe), [359, 360], "exactly one record per dish")
        XCTAssertEqual(eggs, 1)
        XCTAssertEqual(store.item(egg)?.quantity, 1)
        XCTAssertEqual(store.plannedMeal(mealID)?.status, .done)
        XCTAssertNil(store.banner)
    }

    func testFinishingTheMealDoesTheSameForEveryDishLeft() async throws {
        let store = try await cookingDinner()
        store.markDishDone(key, recipeID: tomato)
        store.markDishDone(key, recipeID: tomato)   // 连点两下
        store.finishCook(key)
        await store.waitForPendingWrites()
        XCTAssertEqual(cooked.map(\.recipe), [359, 360])
        XCTAssertEqual(eggs, 1)
        XCTAssertEqual(mealStatus, "done")
        XCTAssertTrue(store.cookSessions.isEmpty)
    }

    func testCookingOneDishFollowsTheSameRule() async throws {
        let store = try await connected()
        store.commit("开始做饭", toast: nil) {
            store.cook(self.tomato, deductions: [.init(itemID: self.egg, amount: 3)], addToShopping: [], menuEntryID: RemoteID.uuid(.mealEntry, 100))
        }
        await store.waitForPendingWrites()
        XCTAssertTrue(writes.isEmpty)
        XCTAssertEqual(eggs, 6)
        store.finishCook(CookSession.key(tomato))
        await store.waitForPendingWrites()
        XCTAssertEqual(eggs, 3)
        XCTAssertEqual(cooked.map(\.meal), [10])
    }

    func testTheNoteGoesWithWhicheverDishIsDoneFirst() async throws {
        let store = try await connected()
        store.cookNote = "少放了糖"
        startDinner(store)
        XCTAssertEqual(store.cookNote, "")
        store.markDishDone(key, recipeID: steamed)
        store.finishCook(key)
        await store.waitForPendingWrites()
        let cooks = requests.filter { $0.path.hasSuffix("/cook") }
        XCTAssertEqual(cooks.map(\.path), ["/api/recipes/360/cook", "/api/recipes/359/cook"])
        XCTAssertEqual(cooks.map { $0.body["notes"] as? String }, ["少放了糖", nil])
    }

    func testJustTheStepsRecordsTheDishWithoutTouchingStock() async throws {
        let store = try await connected()
        store.cookMeal(mealID, entryIDs: entryIDs, deductions: [], addToShopping: [])
        store.saveCookProgress(key, dish: 0, step: 2)
        XCTAssertTrue(store.portionsToAskAbout(key).isEmpty, "nothing was confirmed, so there is nothing to ask")
        store.finishCook(key)
        await store.waitForPendingWrites()
        XCTAssertEqual(cooked.count, 2)
        XCTAssertEqual(eggs, 6)
        XCTAssertEqual(mealStatus, "done")
    }

    func testWithoutAServerEachDishIsAlsoDeductedWhenDone() throws {
        let store = AppStore()
        store.apply(MockData.demoFamily(language: .chinese))
        let recipes = Array(store.recipes.prefix(2)), item = store.items[0]
        store.items[0].quantity = 9
        store.meals = [PlannedMeal(day: .now, slot: .dinner, dishes: recipes.map { MenuEntry(recipeID: $0.id, proposedBy: nil) })]
        let meal = store.meals[0], key = CookSession.key(meal: meal.id)
        store.cookMeal(meal.id, entryIDs: meal.dishes.map(\.id), deductions: [
            .init(itemID: item.id, amount: 2, recipeID: recipes[0].id), .init(itemID: item.id, amount: 3, recipeID: recipes[1].id),
        ], addToShopping: [])
        XCTAssertEqual(store.items[0].quantity, 9)
        store.markDishDone(key, recipeID: recipes[0].id)
        XCTAssertEqual(store.items[0].quantity, 7)
        XCTAssertEqual(store.meals[0].status, .planned)
        store.finishCook(key)
        XCTAssertEqual(store.items[0].quantity, 4)
        XCTAssertEqual(store.meals[0].status, .done)
    }

    // MARK: 存下再读出来

    func testConfirmedAmountsSurviveARelaunchWithTheSameDishTwiceKeptApart() async throws {
        entries = [(100, 359), (101, 359)]
        let first = try await connected()
        first.cookMeal(mealID, entryIDs: entryIDs, deductions: [
            .init(itemID: egg, amount: 3, recipeID: tomato), .init(itemID: egg, amount: 1, recipeID: tomato, occurrence: 1),
        ], addToShopping: [])

        let store = try await connected()
        let portions = try XCTUnwrap(store.cookSession(key)?.portions)
        XCTAssertEqual(portions.map { $0.pendingAmounts.map(\.amount) }, [[3], [1]])
        store.markDishDone(key, portionID: portions[1].id)
        await store.waitForPendingWrites()
        XCTAssertEqual(eggs, 5, "only the second serving")
        XCTAssertEqual(store.cookSession(key)?.portions.map(\.done), [false, true])
        XCTAssertEqual(mealStatus, "planned")
        store.finishCook(key)
        await store.waitForPendingWrites()
        XCTAssertEqual(eggs, 2)
        XCTAssertEqual(cooked.count, 2)
        XCTAssertEqual(mealStatus, "done")
    }

    /// 旧版本：开始时已经扣过、发过记录的菜都在 recorded 里
    func testAnOldSavedSessionIsNotDeductedAgain() async throws {
        func set(_ ids: [UUID]) -> String { "[" + ids.map { "\"\($0)\"" }.joined(separator: ",") + "]" }
        let old = """
        {"sessions": [{"key": "\(key)", "title": "晚餐", "meal": "dinner", "mealID": "\(mealID)", "recipeIDs": \(set([tomato, steamed])),
          "entryIDs": \(set(entryIDs)), "dish": 1, "step": 2, "done": \(set([tomato])), "deducted": true, "recorded": \(set([tomato, steamed])),
          "startedAt": 0, "updatedAt": 0, "checkedIngredients": []}], "timers": []}
        """
        let slot = String(data: try JSONEncoder().encode(MealSlot.dinner), encoding: .utf8)!
        UserDefaults.standard.set(Data(old.replacingOccurrences(of: "\"dinner\"", with: slot).utf8), forKey: AppStore.cookStateKey)
        let store = try await connected()
        let session = try XCTUnwrap(store.cookSession(key), "the old progress still opens")
        XCTAssertEqual(session.portions.map(\.done), [true, false])
        XCTAssertEqual([session.dish, session.step], [1, 2])
        XCTAssertTrue(store.portionsToAskAbout(key).isEmpty, "already deducted: abandoning asks nothing")
        store.finishCook(key)
        await store.waitForPendingWrites()
        XCTAssertTrue(writes.isEmpty, "\(writes)")
        XCTAssertEqual(store.item(egg)?.quantity, 6)
    }

    // MARK: 放弃

    func testAbandoningAsksOnlyAboutDishesStartedButNotDone() async throws {
        let store = try await cookingDinner()
        XCTAssertTrue(store.portionsToAskAbout(key).isEmpty, "still on the first step, nothing ticked")
        store.saveCookProgress(key, dish: 0, step: 1)
        store.saveCookProgress(key, dish: 0, step: 0)
        XCTAssertEqual(store.portionsToAskAbout(key).map(\.recipeID), [tomato], "going back to step 1 still counts as started")
        store.toggleCookIngredient(key, recipeID: steamed, ingredientID: UUID())
        XCTAssertEqual(store.portionsToAskAbout(key).map(\.recipeID), [tomato, steamed], "a ticked ingredient counts too")
        store.markDishDone(key, recipeID: tomato)
        XCTAssertEqual(store.portionsToAskAbout(key).map(\.recipeID), [steamed])
    }

    func testAbandoningWithoutUsingTheIngredientsDeductsNothing() async throws {
        let store = try await cookingDinner()
        store.markDishDone(key, recipeID: tomato)
        store.saveCookProgress(key, dish: 1, step: 1)
        await store.waitForPendingWrites()
        store.abandonCook(key)
        await store.waitForPendingWrites()
        XCTAssertTrue(store.cookSessions.isEmpty)
        XCTAssertEqual(eggs, 3, "the finished dish stays deducted, the other is not")
        XCTAssertEqual(cooked.map(\.recipe), [359])
        XCTAssertEqual(mealStatus, "planned")
    }

    func testAbandoningAfterUsingTheIngredientsConsumesThemWithoutACookRecord() async throws {
        let store = try await cookingDinner()
        store.saveCookProgress(key, dish: 0, step: 1)
        store.saveCookProgress(key, dish: 1, step: 1)
        var lines = store.abandonedLines(key)
        XCTAssertEqual(lines.map(\.amount), [5], "both dishes' eggs on one line")
        XCTAssertTrue(lines[0].basis.contains("西红柿炒鸡蛋") && lines[0].basis.contains("蒸蛋"), lines[0].basis)
        lines[0].amount = 4   // 改过再确认
        XCTAssertTrue(store.abandonCook(key, using: CookPlanner.deductions(from: lines, store: store)))
        await store.waitForPendingWrites()
        XCTAssertEqual(writes, ["POST /api/items/7/consume"])
        XCTAssertEqual(eggs, 2)
        XCTAssertEqual(store.item(egg)?.quantity, 2)
        XCTAssertTrue(cooked.isEmpty, "not cooked")
        XCTAssertEqual(store.plannedMeal(mealID)?.dishes.map(\.isCooked), [false, false])
        XCTAssertTrue(store.cookSessions.isEmpty)
    }

    func testKeepCookingGoesBackToTheSameStep() async throws {
        let store = try await cookingDinner()
        store.saveCookProgress(key, dish: 1, step: 2)
        store.resumeCook(try XCTUnwrap(store.cookSession(key)))
        guard case .cookMeal(let id)? = store.sheet else { return XCTFail("\(String(describing: store.sheet))") }
        XCTAssertEqual(id, mealID)
        XCTAssertEqual(store.cookSession(key).map { [$0.dish, $0.step] }, [1, 2])
        XCTAssertTrue(writes.isEmpty)
    }

    func testAbandonedAmountsNeverExceedWhatIsLeft() async throws {
        let store = try await cookingDinner()
        store.saveCookProgress(key, dish: 0, step: 1)
        store.items[0].quantity = 2
        XCTAssertEqual(store.abandonedLines(key).map(\.amount), [2])
        store.items[0].quantity = 0
        XCTAssertTrue(store.abandonedLines(key).isEmpty)
    }

    // MARK: 中途加一道

    func testADishAddedWhileCookingIsDeductedOnlyWhenDone() async throws {
        let store = try await connected()
        store.cookMeal(mealID, entryIDs: [entryIDs[0]], deductions: [.init(itemID: egg, amount: 5, recipeID: tomato)], addToShopping: [])
        // 前一道留了 5 个，只剩 1 个能给新加的
        let fresh = try XCTUnwrap(store.recipe(steamed))
        let lines = CookPlanner.leavingReserved(CookPlanner.deductions(CookPlanner.prep([fresh], store: store), store: store), store: store)
        XCTAssertEqual(lines.map(\.amount), [1], "eggs kept for the first dish are not promised twice")
        XCTAssertTrue(lines[0].basis.contains("留了"), lines[0].basis)
        store.commit("加一道菜", toast: nil) {
            store.addDishToCook(self.key, recipeID: self.steamed, deductions: CookPlanner.deductions(from: lines, store: store), addToShopping: [])
        }
        await store.waitForPendingWrites()
        XCTAssertTrue(writes.isEmpty)
        XCTAssertEqual(eggs, 6)
        store.markDishDone(key, recipeID: steamed)
        await store.waitForPendingWrites()
        XCTAssertEqual(eggs, 5)
        XCTAssertEqual(cooked.map(\.meal), [10], "it was in this meal's plan")
        store.finishCook(key)
        await store.waitForPendingWrites()
        XCTAssertEqual(eggs, 0)
        XCTAssertEqual(mealStatus, "done")
    }

    // MARK: 做的时候情况变了

    /// 最后一道没记上：这顿饭不能先变成 done；点重试后才是
    func testTheMealIsNotDoneUntilTheLastCookIsRecorded() async throws {
        let store = try await cookingDinner()
        store.markDishDone(key, recipeID: tomato)
        await store.waitForPendingWrites()
        failNextCook = true
        store.finishCook(key)
        await store.waitForPendingWrites()
        XCTAssertEqual(mealStatus, "planned")
        XCTAssertEqual(store.item(egg)?.quantity, 3, "not deducted: back to the server's amount")
        try XCTUnwrap(store.banner?.retry)()
        await store.waitForPendingWrites()
        XCTAssertEqual(mealStatus, "done")
        XCTAssertEqual(eggs, 1)
        XCTAssertEqual(cooked.count, 2)
        XCTAssertEqual(store.plannedMeal(mealID)?.status, .done)
    }

    /// 食材被别人用完了：问要不要只记做过。答应以后这顿饭才算做完
    func testRecordingWithoutDeductingStillFinishesTheMeal() async throws {
        entries = [(100, 359)]
        let store = try await connected()
        store.cookMeal(mealID, entryIDs: entryIDs, deductions: [.init(itemID: egg, amount: 3, recipeID: tomato)], addToShopping: [])
        eggs = 1
        store.finishCook(key)
        await store.waitForPendingWrites()
        XCTAssertEqual(mealStatus, "planned")
        XCTAssertEqual(store.banner?.actionTitle, L("记为做过"))
        try XCTUnwrap(store.banner?.retry)()
        await store.waitForPendingWrites()
        XCTAssertEqual(cooked.count, 1)
        XCTAssertEqual(mealStatus, "done")
        XCTAssertEqual(store.plannedMeal(mealID)?.status, .done, "shown without a manual refresh")
        XCTAssertEqual(eggs, 1)
    }

    /// 家人先把这顿标成做完：菜确实做了，照样扣、照样记，不留一个重试不掉的错误
    func testADishDoneAfterSomeoneFinishedTheMealIsStillDeducted() async throws {
        let store = try await cookingDinner()
        mealStatus = "done"
        store.markDishDone(key, recipeID: tomato)
        await store.waitForPendingWrites()
        XCTAssertEqual(eggs, 3)
        XCTAssertEqual(cooked.count, 1)
        XCTAssertNil(cooked.first?.meal ?? nil)
        XCTAssertNil(store.banner)
    }

    // MARK: 几样同时没成

    func testFinishingOfflineKeepsARetryForEveryDish() async throws {
        let store = try await cookingDinner()
        offline = true
        store.finishCook(key)
        await store.waitForPendingWrites()
        let banner = try XCTUnwrap(store.banner)
        XCTAssertTrue(banner.message.contains("西红柿炒鸡蛋") && banner.message.contains("蒸蛋"), banner.message)
        offline = false
        try XCTUnwrap(banner.retry)()
        await store.waitForPendingWrites()
        XCTAssertEqual(cooked.map(\.recipe), [359, 360])
        XCTAssertEqual(eggs, 1)
        XCTAssertEqual(mealStatus, "done")
        XCTAssertNil(store.banner)
    }

    /// 一道没扣成、另一道没发成：两件事都要能处理，先后不论
    func testAnOfferAndAFailureAreBothHandledInTurn() async throws {
        for dismissFirst in [false, true] {
            eggs = 6; cooked = []; mealStatus = "planned"; failCooksOf = []
            UserDefaults.standard.removeObject(forKey: AppStore.cookStateKey)
            let store = try await cookingDinner()
            eggs = 2   // 第一道要 3 个，扣不成；第二道要 2 个
            failCooksOf = [360]
            store.finishCook(key)
            await store.waitForPendingWrites()
            failCooksOf = []
            XCTAssertEqual(store.banner?.actionTitle, L("重试"))
            if dismissFirst { store.dismissBanner() } else { try XCTUnwrap(store.banner?.retry)() }
            await store.waitForPendingWrites()
            XCTAssertEqual(store.banner?.actionTitle, L("记为做过"), "the other dish is asked about next")
            try XCTUnwrap(store.banner?.retry)()
            await store.waitForPendingWrites()
            XCTAssertNil(store.banner)
            XCTAssertEqual(cooked.map(\.recipe).sorted(), dismissFirst ? [359] : [359, 360])
            XCTAssertEqual(eggs, dismissFirst ? 2 : 0)
        }
    }

    /// 做饭的横幅被别的失败顶掉：那一条处理完，做饭的再出来
    func testAnotherFailedWriteDoesNotLoseTheCook() async throws {
        let store = try await cookingDinner()
        offline = true
        store.markDishDone(key, recipeID: tomato)
        store.enqueue("别的改动") { client, _ in _ = try await client.settings() }
        await store.waitForPendingWrites()
        XCTAssertTrue(store.banner?.message.contains("别的改动") == true, store.banner?.message ?? "")
        offline = false
        try XCTUnwrap(store.banner?.retry)()
        await store.waitForPendingWrites()
        XCTAssertTrue(store.banner?.message.contains("西红柿炒鸡蛋") == true, store.banner?.message ?? "nil")
        try XCTUnwrap(store.banner?.retry)()
        await store.waitForPendingWrites()
        XCTAssertEqual(eggs, 3)
        XCTAssertNil(store.banner)
    }

    func testAbandoningOfflineKeepsARetryForEveryIngredient() async throws {
        let store = try await connected()
        var milk = store.items[0]
        milk.id = RemoteID.uuid(.item, 8); milk.name = "牛奶"; milk.quantity = 4
        store.items.append(milk)
        store.cookMeal(mealID, entryIDs: entryIDs, deductions: [.init(itemID: egg, amount: 3, recipeID: tomato),
                                                                .init(itemID: milk.id, amount: 1, recipeID: tomato)], addToShopping: [])
        store.saveCookProgress(key, dish: 0, step: 1)
        offline = true
        XCTAssertTrue(store.abandonCook(key, using: CookPlanner.deductions(from: store.abandonedLines(key), store: store)))
        await store.waitForPendingWrites()
        offline = false
        try XCTUnwrap(store.banner?.retry)()
        await store.waitForPendingWrites()
        XCTAssertEqual(consumed.sorted(), ["7", "8"])
        XCTAssertNil(store.banner)
    }

    func testADishWhoseRecipeWasDeletedIsStillDeducted() async throws {
        let store = try await cookingDinner()
        deletedRecipes = [359]
        store.markDishDone(key, recipeID: tomato)
        await store.waitForPendingWrites()
        XCTAssertNil(store.banner, "a retry could never work")
        XCTAssertEqual(eggs, 3)
        XCTAssertTrue(cooked.isEmpty)
    }

    func testSwitchingToABatchKeptForAnotherDishLeavesItsShare() async throws {
        let store = try await connected()
        var box = store.items[0]
        box.id = UUID(); box.quantity = 9
        store.items.append(box)
        store.cookMeal(mealID, entryIDs: [entryIDs[0]], deductions: [.init(itemID: egg, amount: 5, recipeID: tomato)], addToShopping: [])
        let steamedEgg = try XCTUnwrap(store.recipe(steamed))
        var line = try XCTUnwrap(CookPlanner.deductions(CookPlanner.prep([steamedEgg], store: store), store: store).first)
        line = CookPlanner.switched(line, to: box, store: store)
        XCTAssertEqual(line.amount, 2)
        line = CookPlanner.switched(line, to: try XCTUnwrap(store.item(egg)), store: store)
        XCTAssertEqual(line.amount, 1, "5 of the 6 are kept for the other dish")
    }

    // MARK: 做到一半库存单位变了

    func testAUnitThatCannotBeConvertedIsNotDeductedAndTheUserIsTold() async throws {
        let store = try await cookingDinner()
        eggs = 500; eggUnit = "克"
        await store.refreshFromServer()
        XCTAssertTrue(store.reservedForCooking().isEmpty, "3 个 says nothing about how many 克 to keep")
        store.markDishDone(key, recipeID: tomato)
        XCTAssertEqual(store.item(egg)?.quantity, 500)
        await store.waitForPendingWrites()
        XCTAssertEqual(eggs, 500, "3 个 must not become 3 克")
        XCTAssertEqual(cooked.map(\.recipe), [359], "the dish still counts as cooked")
        let message = try XCTUnwrap(store.banner?.message)
        XCTAssertTrue(message.contains("鸡蛋 3"), message)
    }

    func testAUnitThatCanBeConvertedIsDeductedInTheNewUnit() async throws {
        eggs = 500; eggUnit = "克"
        let store = try await connected()
        store.cookMeal(mealID, entryIDs: [entryIDs[0]], deductions: [.init(itemID: egg, amount: 200, recipeID: tomato)], addToShopping: [])
        await store.waitForPendingWrites()
        eggs = 0.5; eggUnit = "千克"
        await store.refreshFromServer()
        XCTAssertEqual(try XCTUnwrap(store.reservedForCooking()[egg]), 0.2, accuracy: 0.0001)
        store.saveCookProgress(key, dish: 0, step: 1)
        XCTAssertEqual(try XCTUnwrap(store.abandonedLines(key).first?.amount), 0.2, accuracy: 0.0001)
        store.markDishDone(key, recipeID: tomato)
        await store.waitForPendingWrites()
        XCTAssertEqual(eggs, 0.3, accuracy: 0.0001)
        XCTAssertNil(store.banner)
    }

    /// 放弃、用掉了：不能把 3 个预填成 3 克。估得出就填估的量，由用户核对
    func testAbandoningAfterTheUnitChangedDoesNotPrefillTheOldNumber() async throws {
        let store = try await cookingDinner()
        store.saveCookProgress(key, dish: 0, step: 1)
        eggs = 500; eggUnit = "克"
        await store.refreshFromServer()
        let lines = store.abandonedLines(key)
        XCTAssertEqual(lines.map(\.itemID), [egg])
        XCTAssertEqual(lines.first?.amount, 150)
        XCTAssertEqual(lines.first?.approximate, true)
    }

    /// #302 早先的版本存下的进度没有单位：照旧按现在的单位扣
    func testAmountsSavedWithoutAUnitStillDecode() throws {
        let json = #"{"itemID": "\#(egg.uuidString)", "name": "鸡蛋", "amount": 3}"#
        let saved = try JSONDecoder().decode(CookAmount.self, from: Data(json.utf8))
        XCTAssertNil(saved.unit)
        XCTAssertEqual(AppStore().inCurrentUnit(saved)?.amount, 3)
    }

    /// 做饭横幅被带「重新编辑」的失败盖住：点了重新编辑，做饭的重试还在
    func testReeditingAnotherFailedWriteKeepsTheCookRetry() async throws {
        let store = try await cookingDinner()
        offline = true
        store.markDishDone(key, recipeID: tomato)
        store.enqueue("改表单", reedit: .menuPicker) { client, _ in _ = try await client.settings() }
        await store.waitForPendingWrites()
        store.reeditFromBanner(try XCTUnwrap(store.banner?.reedit))
        XCTAssertEqual(store.sheet?.id, "menuPicker")
        offline = false
        try XCTUnwrap(store.banner?.retry)()
        await store.waitForPendingWrites()
        XCTAssertEqual(eggs, 3)
        XCTAssertNil(store.banner)
    }

    // MARK: 工具

    private var entryIDs: [UUID] { entries.map { RemoteID.uuid(.mealEntry, $0.id) } }
    /// 不含「正在用」的提示，见 StockHoldTests
    private var writes: [String] { requests.filter { $0.method != "GET" && !$0.path.hasPrefix("/api/stock-holds/") }.map { "\($0.method) \($0.path)" } }

    private func cookingDinner() async throws -> AppStore {
        let store = try await connected()
        startDinner(store)
        await store.waitForPendingWrites()
        return store
    }

    private func startDinner(_ store: AppStore) {
        XCTAssertTrue(store.commit("开始做饭", toast: nil) {
            store.cookMeal(self.mealID, entryIDs: self.entryIDs, deductions: [
                .init(itemID: self.egg, amount: 3, recipeID: self.tomato), .init(itemID: self.egg, amount: 2, recipeID: self.steamed),
            ], addToShopping: [])
        })
    }

    private func connected() async throws -> AppStore {
        StubProtocol.handler = { [unowned self] r in self.handle(r) }
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        requests.removeAll()
        return store
    }

    private func handle(_ request: URLRequest) -> (Int, String) {
        let method = request.httpMethod ?? "GET", path = request.url!.path
        let body = request.bodyStreamData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        requests.append((method, path, body))
        if offline { return (503, #"{"code": "unavailable"}"#) }
        switch (method, path) {
        case ("GET", "/api/items"):
            let (status, list) = ServerModeTests.household(request)
            let json = list.replacingOccurrences(of: #""quantity_unit": "个""#, with: "\"quantity_unit\": \"\(eggUnit)\"")
            return (status, eggs > 0 ? json.replacingOccurrences(of: #""quantity_value": 6"#, with: "\"quantity_value\": \(eggs)") : "[]")
        case ("GET", "/api/recipes"):
            return (200, "[" + [(359, "西红柿炒鸡蛋", 3), (360, "蒸蛋", 2)].map { id, title, n in #"""
            {"id": \#(id), "source_type": "user", "source_name": "", "title": "\#(title)", "category": "vegetable_dish", "difficulty": null,
             "cook_time_minutes": null, "is_user_created": true, "base_recipe_id": null, "is_favorite": false, "has_been_cooked": false,
             "equipment": [], "missing_equipment": [], "cover_mode": "none", "cover": null, "created_at": null, "updated_at": "2026-12-01T00:00:00",
             "ingredients": [{"ingredient_name": "鸡蛋", "quantity": "\#(n)", "unit": "个", "is_optional": false, "is_seasoning": false, "sort_order": 0}]}
            """# }.joined(separator: ",") + "]")
        case ("GET", "/api/meals"):
            var left = Dictionary(cooked.filter { $0.meal == 10 }.map { ($0.recipe, 1) }, uniquingKeysWith: +)
            let list = entries.enumerated().map { i, e in
                let isCooked = left[e.recipe, default: 0] > 0
                left[e.recipe, default: 0] -= 1
                return #"{"id": \#(e.id), "position": \#(i), "recipe_id": \#(e.recipe), "text": null, "title": "菜", "last_cooked_on": null, "cooked": \#(isCooked), "votes": []}"#
            }.joined(separator: ",")
            return (200, #"[{"id": 10, "date": "\#(APIDate.string(.now))", "slot": "dinner", "status": "\#(mealStatus)", "note": null, "created_by_member_id": 1, "entries": [\#(list)]}]"#)
        case ("POST", "/api/items/8/consume"):
            consumed.append("8")
            return (200, handleItems().1)
        case ("POST", "/api/items/7/consume"):
            consumed.append("7")
            let q = (body["quantity"] as! NSNumber).doubleValue
            eggs -= q
            let (_, json) = handleItems()
            return (200, json)
        case ("POST", _) where path.hasSuffix("/cook"):
            let id = Int(path.split(separator: "/")[2])!
            if deletedRecipes.contains(id) { return (404, #"{"code": "recipe_not_found", "params": {}, "detail": "x"}"#) }
            if failCooksOf.contains(id) { return (500, #"{"code": "internal_error"}"#) }
            if failNextCook { failNextCook = false; return (500, #"{"code": "internal_error"}"#) }
            let recipe = Int(path.split(separator: "/")[2])!, meal = body["meal_id"] as? Int
            if meal != nil, mealStatus != "planned" { return (409, #"{"code": "meal_not_planned", "params": {}, "detail": "x"}"#) }
            let want = (body["consume_items"] as? [[String: Any]] ?? []).map { ($0["quantity"] as! NSNumber).doubleValue }.reduce(0, +)
            if want > eggs { return (409, #"{"code": "cook_nothing_consumed", "params": {}, "detail": "x"}"#) }
            eggs -= want
            cooked.append((recipe, meal))
            let done = Dictionary(cooked.filter { $0.meal == 10 }.map { ($0.recipe, 1) }, uniquingKeysWith: +)
            let needed = Dictionary(entries.map { ($0.recipe, 1) }, uniquingKeysWith: +)
            if meal != nil, needed.allSatisfy({ done[$0.key, default: 0] >= $0.value }) { mealStatus = "done" }
            return (200, #"{"usage_history_id": 1, "message": "ok", "recipe_id": \#(recipe), "title": "菜", "lines": []}"#)
        default:
            return ServerModeTests.household(request)
        }
    }

    /// consume 的回应就是那件库存
    private func handleItems() -> (Int, String) {
        let (_, list) = ServerModeTests.household(URLRequest(url: URL(string: "http://stub.local/api/items")!))
        let items = try! JSONSerialization.jsonObject(with: Data(list.utf8)) as! [[String: Any]]
        var item = items[0]
        item["quantity_value"] = eggs
        return (200, String(data: try! JSONSerialization.data(withJSONObject: item), encoding: .utf8)!)
    }
}
