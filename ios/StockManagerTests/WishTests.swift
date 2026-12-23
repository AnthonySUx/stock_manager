import XCTest
@testable import StockManager

/// 想吃清单（#116）：提、投票（三种和撤回）、排进餐计划（投票跟过去）、不采纳，以及连服务器时发出去的请求。
/// 服务器用 StubProtocol 回放：在 ServerModeTests.household 的家庭（成员 1 = 妈妈，菜谱 359）上加 /api/wishes 和 /api/meals。
@MainActor
final class WishTests: XCTestCase {

    private var requests: [(method: String, path: String, body: [String: Any])] = []
    private var serverWishes: [String] = []
    private var serverMeals: [Int: String] = [:]
    private var nextWishID = 70
    private var nextMealID = 40
    /// 依次回给 PUT/DELETE …/vote、POST …/plan、POST /api/wishes 的响应；用完了回正常的
    private var voteResponses: [(Int, String)] = []
    private var planResponses: [(Int, String)] = []
    private var createResponses: [(Int, String)] = []

    override func tearDown() {
        StubProtocol.handler = nil
        super.tearDown()
    }

    // MARK: 本机（不连服务器）

    func testVotingGoesThroughTheThreeValuesAndTappingAgainRemovesIt() throws {
        let store = localStore()
        XCTAssertTrue(store.addWish(recipeID: nil, text: "想出去吃"))
        let id = try XCTUnwrap(store.wishes.first?.id)
        XCTAssertEqual(store.wish(id)?.light, .yellow, "no votes yet")

        store.voteWish(id, .want)
        XCTAssertEqual(store.wish(id)?.reactions[store.meID], .want)
        XCTAssertEqual(store.wish(id)?.light, .green)
        store.voteWish(id, .fine)
        XCTAssertEqual(store.wish(id)?.reactions[store.meID], .fine, "a different vote replaces mine")
        XCTAssertEqual(store.wish(id)?.light, .yellow)
        store.voteWish(id, .pass)
        XCTAssertEqual(store.wish(id)?.reactions[store.meID], .pass)
        XCTAssertEqual(store.wish(id)?.light, .red)
        store.voteWish(id, .pass)
        XCTAssertNil(store.wish(id)?.reactions[store.meID], "tapping the same vote again removes it")
        XCTAssertEqual(store.wish(id)?.reactions.count, 0)
    }

    func testARecipeIsOnTheListOnlyOnceAndEmptyTextIsIgnored() {
        let store = localStore()
        let recipe = store.recipes[0].id
        XCTAssertTrue(store.addWish(recipeID: recipe, text: nil))
        XCTAssertFalse(store.addWish(recipeID: recipe, text: nil))
        XCTAssertFalse(store.addWish(recipeID: nil, text: "   "))
        XCTAssertEqual(store.wishes.count, 1)
        XCTAssertEqual(store.wishes[0].proposedBy, store.meID)
    }

    func testPlanningANewMealCarriesTheVotesOver() throws {
        let store = localStore()
        let recipe = store.recipes[0].id
        store.addWish(recipeID: recipe, text: nil, day: .day(1), slot: .dinner)
        let id = try XCTUnwrap(store.wishes.first?.id)
        store.voteWish(id, .want)

        XCTAssertTrue(store.planWish(id, day: .day(1), slot: .dinner))
        XCTAssertTrue(store.wishes.isEmpty, "a planned wish leaves the list")
        let meal = try XCTUnwrap(store.meals(on: .day(1)).first)
        XCTAssertEqual(meal.slot, .dinner)
        XCTAssertEqual(meal.dishes.map(\.recipeID), [recipe])
        XCTAssertEqual(meal.dishes[0].reactions[store.meID], .want, "the votes come along")
    }

    func testPlanningJoinsAnExistingMealAndReopensADoneOne() throws {
        let store = localStore()
        let other = store.recipes[1].id
        store.addDish(recipeID: other, text: nil, day: .now, slot: .lunch)
        let mealID = try XCTUnwrap(store.todayMeal(.lunch)?.id)
        let i = try XCTUnwrap(store.meals.firstIndex { $0.id == mealID })
        store.meals[i].status = .done

        store.addWish(recipeID: nil, text: "饺子")
        let id = try XCTUnwrap(store.wishes.first?.id)
        XCTAssertTrue(store.planWish(id, day: .now, slot: .lunch))
        XCTAssertEqual(store.meals.count, 1, "no second lunch")
        XCTAssertEqual(store.plannedMeal(mealID)?.dishes.map { store.dishTitle($0) }.last, "饺子")
        XCTAssertEqual(store.plannedMeal(mealID)?.status, .planned, "a new dish reopens a finished meal")
    }

    func testARecipeAlreadyInThatMealIsNotAddedTwice() throws {
        let store = localStore()
        let recipe = store.recipes[0].id
        store.addDish(recipeID: recipe, text: nil, day: .now, slot: .dinner)
        store.addWish(recipeID: recipe, text: nil)
        let id = try XCTUnwrap(store.wishes.first?.id)
        XCTAssertFalse(store.planWish(id, day: .now, slot: .dinner))
        XCTAssertEqual(store.wishes.count, 1, "the wish stays on the list")
        XCTAssertEqual(store.todayMeal(.dinner)?.dishes.count, 1)
    }

    func testDismissingTakesTheWishOffTheList() throws {
        let store = localStore()
        store.addWish(recipeID: nil, text: "火锅")
        store.dismissWish(try XCTUnwrap(store.wishes.first?.id))
        XCTAssertTrue(store.wishes.isEmpty)
        XCTAssertTrue(store.meals.isEmpty)
    }

    func testWishesWithADateComeFirstAndAPassedDateIsMarked() {
        let store = localStore()
        store.addWish(recipeID: nil, text: "没写日子")
        store.addWish(recipeID: nil, text: "后天", day: .day(2), slot: .lunch)
        store.addWish(recipeID: nil, text: "明天晚饭", day: .day(1), slot: .dinner)
        store.addWish(recipeID: nil, text: "明天午饭", day: .day(1), slot: .lunch)
        XCTAssertEqual(store.sortedWishes.map(\.text), ["明天午饭", "明天晚饭", "后天", "没写日子"])

        XCTAssertTrue(MealWish(recipeID: nil, text: "昨天", day: .day(-1), proposedBy: nil).isPastTarget())
        XCTAssertFalse(MealWish(recipeID: nil, text: "今天", day: .now, proposedBy: nil).isPastTarget())
        XCTAssertFalse(MealWish(recipeID: nil, text: "不限", proposedBy: nil).isPastTarget())
    }

    // MARK: 连服务器

    func testServerWishesAreReadWithTheirTargetsAndVotes() async throws {
        serverWishes = [
            wish(1, recipe: 359, title: "西红柿炒鸡蛋", date: APIDate.string(.day(1)), slot: "dinner", lastCooked: "2026-12-01",
                 votes: [(1, "want"), (2, "not_want")]),
            wish(2, text: "想出去吃", votes: []),
            wish(3, text: "已经排了", status: "planned", votes: []),
        ]
        let store = try await connected()
        XCTAssertEqual(store.wishes.count, 2, "only open wishes are on the list")
        let eggs = try XCTUnwrap(store.wish(RemoteID.uuid(.wish, 1)))
        XCTAssertEqual(eggs.recipeID, RemoteID.uuid(.recipe, 359))
        XCTAssertEqual(eggs.slot, .dinner)
        XCTAssertEqual(eggs.day, Calendar.current.startOfDay(for: .day(1)))
        XCTAssertEqual(eggs.proposedBy, RemoteID.uuid(.member, 1))
        XCTAssertEqual(eggs.light, .red)
        XCTAssertEqual(eggs.lastCookedOn, "2026-12-01")
        XCTAssertEqual(store.wish(RemoteID.uuid(.wish, 2))?.text, "想出去吃")
        XCTAssertEqual(store.wishTarget(eggs), store.mealLabel(.day(1), .dinner))
    }

    func testAddingAWishSendsItAndARefreshKeepsTheLocalID() async throws {
        let store = try await connected()
        store.addWish(recipeID: RemoteID.uuid(.recipe, 359), text: nil, day: .day(1), slot: .lunch)
        store.addWish(recipeID: nil, text: "想出去吃")
        await store.waitForPendingWrites()

        let creates = requests.filter { $0.method == "POST" && $0.path == "/api/wishes" }.map(\.body)
        XCTAssertEqual(creates.count, 2)
        XCTAssertEqual(creates[0]["recipe_id"] as? Int, 359)
        XCTAssertEqual(creates[0]["target_date"] as? String, APIDate.string(.day(1)))
        XCTAssertEqual(creates[0]["target_slot"] as? String, "lunch")
        XCTAssertNil(creates[0]["text"])
        XCTAssertEqual(creates[1]["text"] as? String, "想出去吃")
        XCTAssertNil(creates[1]["target_date"])

        let local = store.wishes.map(\.id)
        XCTAssertEqual(local.compactMap { store.backendID($0, .wish) }, [70, 71])
        await store.refreshFromServer()
        XCTAssertEqual(store.wishes.map(\.id).sorted { $0.uuidString < $1.uuidString }, local.sorted { $0.uuidString < $1.uuidString },
                       "the wishes keep the IDs an open sheet holds, with no second copy")
        XCTAssertTrue(store.wishesAwaitingCreate.isEmpty)
    }

    func testAFailedCreateDoesNotLeaveALocalOnlyWishAndRetrySendsIt() async throws {
        let store = try await connected()
        createResponses = [(500, #"{"code":"internal_error"}"#)]
        store.addWish(recipeID: nil, text: "饺子")
        await store.waitForPendingWrites()
        XCTAssertTrue(store.wishes.isEmpty)
        let retry = try XCTUnwrap(store.banner?.retry)
        retry()
        await store.waitForPendingWrites()
        XCTAssertEqual(store.wishes.map(\.text), ["饺子"])
        XCTAssertEqual(store.backendID(store.wishes[0].id, .wish), 70)
    }

    func testVotingSendsTheValueAndTappingAgainDeletesIt() async throws {
        serverWishes = [wish(5, text: "火锅", votes: [])]
        let store = try await connected()
        let id = RemoteID.uuid(.wish, 5)
        store.voteWish(id, .fine)
        store.voteWish(id, .fine)
        store.voteWish(id, .pass)
        await store.waitForPendingWrites()
        let votes = requests.filter { $0.path == "/api/wishes/5/vote" }
        XCTAssertEqual(votes.map(\.method), ["PUT", "DELETE", "PUT"])
        XCTAssertEqual(votes.map { $0.body["value"] as? String }, ["neutral", nil, "not_want"])
        XCTAssertEqual(store.wish(id)?.reactions[store.meID], .pass)
    }

    func testAWishSomeoneElseAlreadyHandledLeavesTheListWithoutARetry() async throws {
        serverWishes = [wish(5, text: "火锅", votes: [])]
        let store = try await connected()
        voteResponses = [(409, #"{"code":"wish_not_open"}"#)]
        serverWishes = []
        store.voteWish(RemoteID.uuid(.wish, 5), .want)
        await store.waitForPendingWrites()
        XCTAssertTrue(store.wishes.isEmpty)
        XCTAssertNil(store.banner, "nothing to retry")
    }

    func testDismissingSendsDismissAndAnAlreadyHandledOneIsNotAnError() async throws {
        serverWishes = [wish(5, text: "火锅", votes: []), wish(6, text: "饺子", votes: [])]
        let store = try await connected()
        planResponses = []
        store.dismissWish(RemoteID.uuid(.wish, 5))
        await store.waitForPendingWrites()
        XCTAssertEqual(requests.filter { $0.method == "POST" }.map(\.path), ["/api/wishes/5/dismiss"])
        XCTAssertNil(store.banner)

        dismissConflict = true
        store.dismissWish(RemoteID.uuid(.wish, 6))
        await store.waitForPendingWrites()
        XCTAssertNil(store.banner, "someone else already took it off the list: that is what we wanted")
        XCTAssertTrue(store.wishes.isEmpty)
    }
    private var dismissConflict = false

    func testPlanningIntoANewMealSendsTheDayAndSlot() async throws {
        serverWishes = [wish(5, recipe: 359, title: "西红柿炒鸡蛋", votes: [(1, "want")])]
        let store = try await connected()
        XCTAssertTrue(store.planWish(RemoteID.uuid(.wish, 5), day: .day(1), slot: .dinner))
        await store.waitForPendingWrites()

        let plan = try XCTUnwrap(requests.first { $0.path == "/api/wishes/5/plan" })
        XCTAssertEqual(plan.body["date"] as? String, APIDate.string(.day(1)))
        XCTAssertEqual(plan.body["slot"] as? String, "dinner")
        XCTAssertNil(plan.body["meal_id"])
        let meal = try XCTUnwrap(store.meals(on: .day(1)).first)
        XCTAssertEqual(store.backendID(meal.id, .meal), 40)
        XCTAssertEqual(store.backendID(meal.dishes[0].id, .mealEntry), 400, "later votes on the dish reach the server")
        XCTAssertTrue(store.mealsAwaitingCreate.isEmpty)
        XCTAssertNil(store.banner)

        // 刷新后还是这一顿，不会多出一份
        await store.refreshFromServer()
        XCTAssertEqual(store.meals(on: .day(1)).map(\.id), [meal.id])
        XCTAssertTrue(store.wishes.isEmpty)
    }

    func testPlanningIntoAnExistingMealSendsItsIDAndReopensADoneMeal() async throws {
        serverMeals = [10: meal(10, date: APIDate.string(.now), slot: "lunch", status: "done", entries: [entry(100, recipe: 359, title: "西红柿炒鸡蛋")])]
        serverWishes = [wish(5, text: "饺子", votes: [])]
        let store = try await connected()
        XCTAssertTrue(store.planWish(RemoteID.uuid(.wish, 5), day: .now, slot: .lunch))
        await store.waitForPendingWrites()

        let writes = requests.filter { $0.method != "GET" }.map { "\($0.method) \($0.path)" }
        XCTAssertEqual(writes, ["POST /api/wishes/5/plan"], "one request: the server reopens the meal together with the plan")
        XCTAssertEqual(requests.first { $0.path == "/api/wishes/5/plan" }?.body["meal_id"] as? Int, 10)
        let lunch = try XCTUnwrap(store.plannedMeal(RemoteID.uuid(.meal, 10)))
        XCTAssertEqual(lunch.dishes.count, 2)
        XCTAssertEqual(lunch.status, .planned)
        XCTAssertEqual(store.backendID(lunch.dishes[1].id, .mealEntry), 101)
    }

    /// 家人先处理了这条想吃：那顿做完的饭不能被改动（服务器上和本机都是）
    func testARejectedPlanLeavesAFinishedMealDone() async throws {
        serverMeals = [10: meal(10, date: APIDate.string(.now), slot: "lunch", status: "done", entries: [entry(100, recipe: 359, title: "西红柿炒鸡蛋")])]
        serverWishes = [wish(5, text: "饺子", votes: [])]
        let store = try await connected()
        planResponses = [(409, #"{"code":"wish_not_open"}"#)]
        serverWishes = []
        store.planWish(RemoteID.uuid(.wish, 5), day: .now, slot: .lunch)
        await store.waitForPendingWrites()

        let writes = requests.filter { $0.method != "GET" }.map { "\($0.method) \($0.path)" }
        XCTAssertEqual(writes, ["POST /api/wishes/5/plan"], "no status change is sent")
        let lunch = try XCTUnwrap(store.plannedMeal(RemoteID.uuid(.meal, 10)))
        XCTAssertEqual(lunch.status, .done)
        XCTAssertEqual(lunch.dishes.count, 1)
        XCTAssertTrue(store.wishes.isEmpty)
        XCTAssertNil(store.banner)
    }

    /// 断网时刷新读不到服务器：本机自己退回「做完了」
    func testAPlanThatFailsOfflineLeavesAFinishedMealDone() async throws {
        serverMeals = [10: meal(10, date: APIDate.string(.now), slot: "lunch", status: "done", entries: [entry(100, recipe: 359, title: "西红柿炒鸡蛋")])]
        serverWishes = [wish(5, text: "饺子", votes: [])]
        let store = try await connected()
        offline = true
        store.planWish(RemoteID.uuid(.wish, 5), day: .now, slot: .lunch)
        XCTAssertEqual(store.plannedMeal(RemoteID.uuid(.meal, 10))?.status, .planned, "reopened while the request is on its way")
        await store.waitForPendingWrites()
        XCTAssertEqual(store.plannedMeal(RemoteID.uuid(.meal, 10))?.status, .done)
        XCTAssertEqual(store.wishes.count, 1)
    }

    /// 排进餐计划的菜接着用想吃清单上的日期，服务器回话后换成最新的；不用等刷新（#189）
    func testAPlannedWishKeepsItsLastCookedDateAndTakesTheServersNewerOne() async throws {
        serverWishes = [wish(5, recipe: 359, title: "西红柿炒鸡蛋", lastCooked: "2026-12-01", votes: [])]
        let store = try await connected()
        XCTAssertEqual(store.lastCookedText(try XCTUnwrap(store.wishes.first).asEntry),
                       AppStore.lastCookedText("2026-12-01", isRecipe: true, today: store.householdToday()), "same text as on a dish")
        plannedCookedOn = store.householdToday()
        store.planWish(RemoteID.uuid(.wish, 5), day: .day(1), slot: .dinner)
        XCTAssertEqual(store.lastCooked(store.meals[0].dishes[0]), "2026-12-01", "carried over right away")
        await store.waitForPendingWrites()
        XCTAssertFalse(requests.contains { $0.method == "GET" && $0.path == "/api/meals" }, "no refresh was needed")
        XCTAssertEqual(store.lastCookedText(store.meals[0].dishes[0]), L("今天吃过"))
    }

    func testAWishAddedHereSaysNothingUntilTheServerAnswers() async throws {
        let store = try await connected()
        store.addWish(recipeID: RemoteID.uuid(.recipe, 359), text: nil)
        store.planWish(store.wishes[0].id, day: .day(1), slot: .dinner)
        XCTAssertNil(store.lastCookedText(store.meals[0].dishes[0]), "not known yet: not 还没做过")
        await store.waitForPendingWrites()
        XCTAssertEqual(store.lastCookedText(store.meals[0].dishes[0]), L("还没做过"), "now the server has said so")
    }

    func testANewWishTakesItsLastCookedDateFromTheServersAnswer() async throws {
        let store = try await connected()
        plannedCookedOn = store.householdToday()
        store.addWish(recipeID: RemoteID.uuid(.recipe, 359), text: nil)
        XCTAssertNil(store.lastCookedText(store.wishes[0].asEntry))
        await store.waitForPendingWrites()
        XCTAssertEqual(store.lastCookedText(store.wishes[0].asEntry), L("今天吃过"))
        store.addWish(recipeID: nil, text: "想出去吃")
        await store.waitForPendingWrites()
        XCTAssertNil(store.lastCookedText(store.wishes[1].asEntry), "free text shows nothing")
    }
    private var plannedCookedOn: String?

    /// 连着排两条都没排成（断网，刷新也读不到）：这顿退回做完；只要有一条排成了，就还是打算做
    func testTwoFailedPlansIntoAFinishedMealLeaveItDone() async throws {
        let today = APIDate.string(.now)
        serverMeals = [10: meal(10, date: today, slot: "lunch", status: "done", entries: [entry(100, recipe: 359, title: "西红柿炒鸡蛋")])]
        serverWishes = [wish(5, recipe: 360, title: "蒸蛋", votes: []), wish(6, recipe: 361, title: "蛋花汤", votes: [])]
        let store = try await connected()
        let lunch = RemoteID.uuid(.meal, 10)
        offline = true
        store.planWish(RemoteID.uuid(.wish, 5), day: .now, slot: .lunch)
        store.planWish(RemoteID.uuid(.wish, 6), day: .now, slot: .lunch)
        XCTAssertEqual(store.plannedMeal(lunch)?.status, .planned)
        await store.waitForPendingWrites()
        XCTAssertEqual(store.plannedMeal(lunch)?.status, .done)
        XCTAssertEqual(store.plannedMeal(lunch)?.dishes.count, 1)
        XCTAssertEqual(store.wishes.count, 2)
        XCTAssertTrue(store.pendingReopens.isEmpty)
    }

    func testOneOfTwoPlansGoingThroughKeepsTheMealReopened() async throws {
        let today = APIDate.string(.now)
        serverMeals = [10: meal(10, date: today, slot: "lunch", status: "done", entries: [entry(100, recipe: 359, title: "西红柿炒鸡蛋")])]
        serverWishes = [wish(5, text: "饺子", votes: []), wish(6, text: "火锅", votes: [])]
        let store = try await connected()
        offlineAfterFirstPlan = true
        store.planWish(RemoteID.uuid(.wish, 5), day: .now, slot: .lunch)
        store.planWish(RemoteID.uuid(.wish, 6), day: .now, slot: .lunch)
        await store.waitForPendingWrites()
        let lunch = try XCTUnwrap(store.plannedMeal(RemoteID.uuid(.meal, 10)))
        XCTAssertEqual(lunch.status, .planned, "the server reopened it with the first wish")
        XCTAssertEqual(lunch.dishes.map(store.dishTitle).last, "饺子")
        XCTAssertEqual(store.wishes.map(\.text), ["火锅"])
    }
    private var offlineAfterFirstPlan = false

    func testAFailedPlanPutsTheWishBackAndRetryPlansIt() async throws {
        serverWishes = [wish(5, text: "饺子", votes: [(1, "want")])]
        let store = try await connected()
        planResponses = [(500, #"{"code":"internal_error"}"#)]
        store.planWish(RemoteID.uuid(.wish, 5), day: .day(1), slot: .dinner)
        await store.waitForPendingWrites()
        XCTAssertEqual(store.wishes.map(\.id), [RemoteID.uuid(.wish, 5)], "the wish is back on the list")
        XCTAssertTrue(store.meals.isEmpty, "no meal that exists only here")
        XCTAssertEqual(store.wishes.first?.reactions[RemoteID.uuid(.member, 1)], .want)

        let retry = try XCTUnwrap(store.banner?.retry)
        retry()
        await store.waitForPendingWrites()
        XCTAssertTrue(store.wishes.isEmpty)
        XCTAssertEqual(store.meals(on: .day(1)).count, 1)
        XCTAssertEqual(store.backendID(store.meals[0].id, .meal), 40)
    }

    /// 断网时刷新也读不到服务器：只能靠本机退回去
    func testAPlanThatFailsOfflinePutsTheWishBackWithoutARefresh() async throws {
        serverWishes = [wish(5, text: "饺子", votes: [])]
        let store = try await connected()
        offline = true
        store.planWish(RemoteID.uuid(.wish, 5), day: .day(1), slot: .dinner)
        await store.waitForPendingWrites()
        XCTAssertEqual(store.wishes.map(\.id), [RemoteID.uuid(.wish, 5)], "the wish is back on the list")
        XCTAssertTrue(store.meals(on: .day(1)).isEmpty, "no meal that exists only here")
        XCTAssertTrue(store.mealsAwaitingCreate.isEmpty)
        XCTAssertNotNil(store.banner?.retry)
    }
    private var offline = false

    /// 两条想吃排进同一顿新的饭，第一条没排成：第二条依赖那顿饭，不能用自己的错误盖掉第一条的「重试」
    func testASecondWishForTheSameNewMealKeepsTheFirstOnesRetry() async throws {
        serverWishes = [wish(5, text: "饺子", votes: []), wish(6, text: "火锅", votes: [])]
        let store = try await connected()
        planResponses = [(500, #"{"code":"internal_error"}"#)]
        store.planWish(RemoteID.uuid(.wish, 5), day: .day(1), slot: .dinner)
        store.planWish(RemoteID.uuid(.wish, 6), day: .day(1), slot: .dinner)
        await store.waitForPendingWrites()
        XCTAssertEqual(Set(store.wishes.map(\.id)), [RemoteID.uuid(.wish, 5), RemoteID.uuid(.wish, 6)], "both are back on the list")
        XCTAssertTrue(store.meals(on: .day(1)).isEmpty)
        let banner = try XCTUnwrap(store.banner)
        XCTAssertNotNil(banner.retry, "the first plan's retry survives: \(banner.message)")

        banner.retry?()
        await store.waitForPendingWrites()
        XCTAssertEqual(store.wishes.map(\.id), [RemoteID.uuid(.wish, 6)])
        XCTAssertEqual(store.meals(on: .day(1)).count, 1)
    }

    /// 想吃没建成，排在后面的排餐也就发不出去：不能把它当成「排失败」放回清单，留下一条只在本机的想吃
    func testAPlanQueuedBehindAFailedCreateLeavesNoLocalOnlyWish() async throws {
        let store = try await connected()
        createResponses = [(500, #"{"code":"internal_error"}"#)]
        offlineAfterCreateFails = true   // 刷新也读不到：只能靠本机不留下它
        store.addWish(recipeID: nil, text: "饺子")
        let id = try XCTUnwrap(store.wishes.first?.id)
        store.planWish(id, day: .day(1), slot: .dinner)
        await store.waitForPendingWrites()
        XCTAssertTrue(store.wishes.isEmpty)
        XCTAssertTrue(store.meals.isEmpty)
        XCTAssertNotNil(store.banner?.retry, "the create's retry is kept")
        XCTAssertFalse(requests.contains { $0.path.hasSuffix("/plan") })
    }

    /// 服务器已经排好了，只是之后读这顿饭没读到：不算失败，不退回，等刷新
    func testAPlanThatWentThroughIsKeptEvenIfReadingTheMealFails() async throws {
        serverWishes = [wish(5, text: "饺子", votes: [])]
        let store = try await connected()
        mealReadFails = true
        store.planWish(RemoteID.uuid(.wish, 5), day: .day(1), slot: .dinner)
        await store.waitForPendingWrites()
        XCTAssertNil(store.banner)
        XCTAssertTrue(store.wishes.isEmpty, "the wish stays planned")
        XCTAssertEqual(store.meals(on: .day(1)).count, 1)
        XCTAssertEqual(store.meals(on: .day(1)).first.flatMap { store.backendID($0.id, .meal) }, 40)
        XCTAssertTrue(store.refreshRequested || requests.contains { $0.path == "/api/wishes" && $0.method == "GET" },
                      "a refresh picks up the dish's ID")
    }
    private var mealReadFails = false
    private var offlineAfterCreateFails = false

    func testTheSameLineIsWishedOnlyOnce() {
        let store = localStore()
        XCTAssertTrue(store.addWish(recipeID: nil, text: "想出去吃"))
        XCTAssertFalse(store.addWish(recipeID: nil, text: " 想出去吃 "), "a double tap does not add it twice")
        XCTAssertEqual(store.wishes.count, 1)
    }

    func testPlanningAWishSomeoneElseHandledUndoesTheLocalMeal() async throws {
        serverWishes = [wish(5, text: "饺子", votes: [])]
        let store = try await connected()
        planResponses = [(409, #"{"code":"wish_not_open"}"#)]
        serverWishes = []
        store.planWish(RemoteID.uuid(.wish, 5), day: .day(1), slot: .dinner)
        await store.waitForPendingWrites()
        XCTAssertTrue(store.wishes.isEmpty)
        XCTAssertTrue(store.meals(on: .day(1)).isEmpty, "the meal we drew here was never made")
        XCTAssertNil(store.banner)
    }

    // MARK: 工具

    private func localStore() -> AppStore {
        let store = AppStore()
        store.apply(MockData.demoFamily(language: .chinese))
        store.meals = []
        store.wishes = []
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
        requests.append((method, path, body))
        if offline { return (503, #"{"code":"unavailable"}"#) }
        let parts = path.split(separator: "/").map(String.init)
        switch (method, path) {
        case ("GET", "/api/wishes"):
            return (200, "[" + serverWishes.joined(separator: ",") + "]")
        case ("POST", "/api/wishes"):
            if !createResponses.isEmpty {
                if offlineAfterCreateFails { offline = true }
                return createResponses.removeFirst()
            }
            let id = nextWishID
            nextWishID += 1
            let w = wish(id, recipe: body["recipe_id"] as? Int, text: body["text"] as? String,
                         title: (body["text"] as? String) ?? "西红柿炒鸡蛋",
                         date: body["target_date"] as? String, slot: body["target_slot"] as? String,
                         lastCooked: body["recipe_id"] == nil ? nil : plannedCookedOn, votes: [])
            serverWishes.append(w)
            return (201, w)
        case (_, let p) where p.hasPrefix("/api/wishes/") && p.hasSuffix("/vote"):
            if !voteResponses.isEmpty { return voteResponses.removeFirst() }
            return method == "DELETE" ? (204, "") : (200, wish(Int(parts[2])!, text: "x", votes: [(1, body["value"] as? String ?? "want")]))
        case ("POST", let p) where p.hasSuffix("/dismiss"):
            serverWishes.removeAll { $0.contains(#""id": \#(parts[2]),"#) }
            if dismissConflict { return (409, #"{"code":"wish_not_open"}"#) }
            return (200, wish(Int(parts[2])!, text: "x", status: "dismissed", votes: []))
        case ("POST", let p) where p.hasSuffix("/plan"):
            if !planResponses.isEmpty { return planResponses.removeFirst() }
            if offlineAfterFirstPlan { offline = true }
            let wid = Int(parts[2])!
            let planned = serverWishes.first { $0.contains(#""id": \#(wid),"#) }
            serverWishes.removeAll { $0.contains(#""id": \#(wid),"#) }
            if let m = body["meal_id"] as? Int {
                // 已有的那顿：加在最后
                serverMeals[m] = meal(m, date: APIDate.string(.now), slot: "lunch", entries: [
                    entry(m * 10, recipe: 359, title: "西红柿炒鸡蛋"), entry(m * 10 + 1, text: "饺子")])
                return (200, wish(wid, text: "x", status: "planned", mealID: m, votes: []))
            }
            let m = nextMealID
            nextMealID += 1
            serverMeals[m] = meal(m, date: body["date"] as! String, slot: body["slot"] as! String, entries: [
                planned?.contains(#""recipe_id": 359"#) == true ? entry(m * 10, recipe: 359, title: "西红柿炒鸡蛋", lastCooked: plannedCookedOn)
                    : entry(m * 10, text: "饺子")])
            return (200, wish(wid, text: "x", status: "planned", mealID: m, votes: []))
        case ("GET", "/api/meals"):
            return (200, "[" + serverMeals.keys.sorted().compactMap { serverMeals[$0] }.joined(separator: ",") + "]")
        case ("GET", let p) where p.hasPrefix("/api/meals/") && mealReadFails:
            return (503, #"{"code":"unavailable"}"#)
        case ("GET", let p) where p.hasPrefix("/api/meals/"):
            return serverMeals[Int(parts[2])!].map { (200, $0) } ?? (404, #"{"code":"meal_not_found"}"#)
        case ("POST", let p) where p.hasSuffix("/status"):
            let id = Int(parts[2])!
            return (200, meal(id, date: APIDate.string(.now), slot: "lunch", entries: []))
        default:
            return ServerModeTests.household(request)
        }
    }

    private func wish(_ id: Int, recipe: Int? = nil, text: String? = nil, title: String? = nil, date: String? = nil, slot: String? = nil,
                      lastCooked: String? = nil, status: String = "open", mealID: Int? = nil, votes: [(Int, String)]) -> String {
        func q(_ s: String?) -> String { s.map { "\"\($0)\"" } ?? "null" }
        let voteJSON = votes.map { #"{"member_id": \#($0.0), "value": "\#($0.1)", "updated_at": "2026-12-13T00:00:00", "member_archived": false}"# }
        return #"""
        {"id": \#(id), "recipe_id": \#(recipe.map(String.init) ?? "null"), "text": \#(q(text)), "title": "\#(title ?? text ?? "")",
         "last_cooked_on": \#(q(lastCooked)), "target_date": \#(q(date)), "target_slot": \#(q(slot)),
         "proposed_by_member_id": 1, "status": "\#(status)", "meal_id": \#(mealID.map(String.init) ?? "null"),
         "created_at": "2026-12-13T00:00:00", "past_target": false, "votes": [\#(voteJSON.joined(separator: ","))],
         "vote_counts": {"want": 0, "neutral": 0, "not_want": 0}}
        """#
    }

    private func meal(_ id: Int, date: String, slot: String, status: String = "planned", entries: [String]) -> String {
        #"""
        {"id": \#(id), "date": "\#(date)", "slot": "\#(slot)", "status": "\#(status)", "note": null, "created_by_member_id": 1,
         "created_at": "2026-12-13T00:00:00", "updated_at": "2026-12-13T00:00:00", "entries": [\#(entries.joined(separator: ","))]}
        """#
    }

    private func entry(_ id: Int, recipe: Int? = nil, text: String? = nil, title: String? = nil, lastCooked: String? = nil) -> String {
        #"""
        {"id": \#(id), "position": \#(id % 10), "recipe_id": \#(recipe.map(String.init) ?? "null"),
         "text": \#(text.map { "\"\($0)\"" } ?? "null"), "title": "\#(title ?? text ?? "")",
         "last_cooked_on": \#(lastCooked.map { "\"\($0)\"" } ?? "null"), "cooked": false, "votes": []}
        """#
    }
}
