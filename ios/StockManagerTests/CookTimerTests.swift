import XCTest
@testable import StockManager

/// 做饭模式（#113）：步骤计时、计时的开停加时取消、到点提醒、进度存到本机，以及做着做着加一道菜。
@MainActor
final class CookTimerTests: XCTestCase {

    /// 记下排了哪些通知、撤了哪些，响了几次
    final class FakeNotifier: CookTimerNotifier {
        var asked = 0
        var scheduled: [(id: UUID, after: TimeInterval)] = []
        var removed: [UUID] = []
        var rings = 0
        func requestPermissionIfNeeded() { asked += 1 }
        func schedule(_ timer: CookTimer, after seconds: TimeInterval) { scheduled.append((timer.id, seconds)) }
        func remove(_ timer: CookTimer) { removed.append(timer.id) }
        func ring() { rings += 1 }
    }

    private var savedState: Any?
    private var savedMember: Any?

    override func setUp() {
        super.setUp()
        savedState = UserDefaults.standard.object(forKey: AppStore.cookStateKey)
        savedMember = UserDefaults.standard.object(forKey: "server.memberID")
        UserDefaults.standard.removeObject(forKey: AppStore.cookStateKey)
        UserDefaults.standard.removeObject(forKey: "server.memberID")
    }

    override func tearDown() {
        StubProtocol.handler = nil
        UserDefaults.standard.set(savedState, forKey: AppStore.cookStateKey)
        UserDefaults.standard.set(savedMember, forKey: "server.memberID")
        super.tearDown()
    }

    private func recipe(_ name: String, steps: [String] = ["切好", "炖 20分钟"]) -> Recipe {
        Recipe(name: name, emoji: "🍲", category: "荤菜", source: .user, minutes: 30, servings: 2, difficulty: "简单",
               ingredients: [RecipeIngredient(name: "五花肉", amount: 500, unit: "克"), RecipeIngredient(name: "冰糖", amount: 20, unit: "克")],
               tools: [], steps: steps.map { RecipeStep(text: $0) })
    }

    private func localStore(_ recipes: [Recipe]) -> (AppStore, FakeNotifier) {
        let store = AppStore()
        let fake = FakeNotifier()
        store.timerNotifier = fake
        store.recipes = recipes
        return (store, fake)
    }

    // MARK: 步骤里认时长

    func testParsesDurationsFromStepText() {
        let range = StepTimer.parse("盖上锅盖，小火焖 20～30分钟")
        XCTAssertEqual(range, [StepTimer(seconds: 1800, minSeconds: 1200, text: "20～30分钟")])
        XCTAssertEqual(range.first?.startSeconds, 1200, "a range starts with the shorter time")
        XCTAssertEqual(StepTimer.parse("炖 1小时20分钟").map(\.seconds), [4800])
        XCTAssertEqual(StepTimer.parse("大火 30 秒，再转小火 5分钟").map(\.seconds), [30, 300])
        XCTAssertEqual(StepTimer.parse("加盐调味"), [])
        XCTAssertEqual(StepTimer.parse("搅拌 5秒"), [], "under 10 seconds is not a timer")
    }

    func testServerTimersWinOverLocalParsing() async throws {
        StubProtocol.handler = { req in
            if req.url!.path == "/api/recipes/359" {
                return (200, #"""
                {"id": 359, "source_type": "howtocook", "source_name": "HowToCook", "source_url": null, "license_name": null,
                 "title": "红烧肉", "category": "meat_dish", "description": null, "difficulty": null, "servings": null,
                 "cook_time_minutes": null, "is_user_created": false, "base_recipe_id": null, "is_favorite": false, "has_been_cooked": false,
                 "ingredients": [],
                 "steps": [{"step_number": 1, "instruction": "小火焖 20～30分钟", "timers": [{"seconds": 1800, "min_seconds": 1200, "text": "20～30分钟"}]},
                           {"step_number": 2, "instruction": "收汁 5分钟", "timers": []}],
                 "equipment": [], "missing_equipment": [], "created_at": null}
                """#)
            }
            return ServerModeTests.household(req)
        }
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        let id = store.recipes[0].id
        await store.loadRecipeDetail(id)
        let steps = try XCTUnwrap(store.recipe(id)?.steps)
        XCTAssertEqual(steps[0].suggestedTimers, [StepTimer(seconds: 1800, minSeconds: 1200, text: "20～30分钟")])
        XCTAssertEqual(steps[1].suggestedTimers, [], "the server found no timer: don't guess one")

        // 写菜谱时不发 timers
        let encoder = JSONEncoder(); encoder.keyEncodingStrategy = .convertToSnakeCase
        let json = String(data: try encoder.encode(API.Step(stepNumber: 1, instruction: "炖 20分钟")), encoding: .utf8)!
        XCTAssertFalse(json.contains("timers"))
    }

    // MARK: 计时

    func testTimerStartPauseResumeExtendFinishAndDismiss() throws {
        let r = recipe("红烧肉")
        let (store, fake) = localStore([r])
        store.startCookSession(key: CookSession.key(r.id), title: r.name, meal: nil, recipeIDs: [r.id], entryIDs: [nil], deducted: false)
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

        let t = store.startCookTimer(sessionKey: CookSession.key(r.id), recipe: r, step: 1, seconds: 600, label: "20分钟", now: t0)
        XCTAssertEqual(fake.asked, 1, "asks for notification permission on the first timer")
        XCTAssertEqual(fake.scheduled.last?.after, 600)
        XCTAssertEqual(t.title, "红烧肉 · 第 2 步 · 20分钟")
        XCTAssertEqual(store.cookTimers[0].remaining(at: t0 + 100), 500)

        store.pauseCookTimer(t.id, now: t0 + 100)
        XCTAssertEqual(fake.removed, [t.id], "pausing removes the notification")
        XCTAssertTrue(store.cookTimers[0].isPaused)
        XCTAssertEqual(store.cookTimers[0].remaining(at: t0 + 400), 500, "a paused timer does not count down")

        store.resumeCookTimer(t.id, now: t0 + 400)
        XCTAssertEqual(fake.scheduled.last?.after, 500, "resuming reschedules for the time left")
        XCTAssertEqual(store.cookTimers[0].endDate, t0 + 900)

        store.extendCookTimer(t.id, now: t0 + 400)
        XCTAssertEqual(store.cookTimers[0].endDate, t0 + 960)
        XCTAssertEqual(fake.scheduled.last?.after, 560)

        XCTAssertEqual(store.checkCookTimers(now: t0 + 959), [])
        XCTAssertEqual(store.checkCookTimers(now: t0 + 961).map(\.id), [t.id])
        XCTAssertTrue(store.cookTimers[0].finished)
        XCTAssertEqual(fake.rings, 1)
        XCTAssertEqual(store.checkCookTimers(now: t0 + 970), [], "rings only once")
        XCTAssertEqual(fake.rings, 1)

        store.extendCookTimer(t.id, now: t0 + 970)
        XCTAssertTrue(store.cookTimers[0].isRunning, "+1 minute after it ended starts it again")
        XCTAssertEqual(store.cookTimers[0].endDate, t0 + 1030)

        store.cancelCookTimer(t.id)
        XCTAssertTrue(store.cookTimers.isEmpty)
        XCTAssertEqual(fake.removed.last, t.id, "cancel removes the notification request")
    }

    func testTimerThatEndedInTheBackgroundDoesNotRingAgain() {
        let r = recipe("红烧肉")
        let (store, fake) = localStore([r])
        store.startCookSession(key: CookSession.key(r.id), title: r.name, meal: nil, recipeIDs: [r.id], entryIDs: [nil], deducted: false)
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
        store.startCookTimer(sessionKey: CookSession.key(r.id), recipe: r, step: 1, seconds: 60, label: "1分钟", now: t0)
        XCTAssertEqual(store.checkCookTimers(now: t0 + 90), [])
        XCTAssertTrue(store.cookTimers[0].finished)
        XCTAssertEqual(fake.rings, 0, "the notification already told the cook")
    }

    func testTimersRunAcrossDishesAndEndWithTheSession() {
        let a = recipe("红烧肉"), b = recipe("炒青菜", steps: ["炒 2分钟"])
        let (store, fake) = localStore([a, b])
        let key = CookSession.key(meal: UUID())
        store.startCookSession(key: key, title: "晚餐", meal: .dinner, recipeIDs: [a.id, b.id], entryIDs: [nil, nil], deducted: false)
        store.startCookTimer(sessionKey: key, recipe: a, step: 1, seconds: 1200, label: "20分钟")
        store.startCookTimer(sessionKey: key, recipe: b, step: 0, seconds: 120, label: "2分钟")
        store.saveCookProgress(key, dish: 1, step: 0)
        XCTAssertEqual(store.cookTimers(in: key).count, 2, "switching dishes keeps both timers")

        store.finishCook(key)
        XCTAssertTrue(store.cookTimers.isEmpty)
        XCTAssertEqual(fake.removed.count, 2, "finishing cancels the timers and their notifications")
    }

    // MARK: 存到本机，重开 App 接回来

    func testSessionAndTimersAreRestoredAfterRelaunch() async throws {
        StubProtocol.handler = ServerModeTests.household
        let first = AppStore()
        first.timerNotifier = FakeNotifier()
        try await first.connectServer(ServerModeTests.client())
        let r = first.recipes[0]
        let key = CookSession.key(r.id)
        first.startCookSession(key: key, title: r.name, meal: nil, recipeIDs: [r.id], entryIDs: [nil], deducted: true)
        first.saveCookProgress(key, dish: 0, step: 2)
        first.toggleCookIngredient(key, recipeID: r.id, ingredientID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
        let timer = first.startCookTimer(sessionKey: key, recipe: r, step: 2, seconds: 3600, label: "1小时")
        // 一个菜谱已经不在服务器上的进度：重开后丢掉
        first.startCookSession(key: "dish:gone", title: "删掉的菜", meal: nil, recipeIDs: [UUID()], entryIDs: [nil], deducted: false)

        let second = AppStore()
        second.timerNotifier = FakeNotifier()
        try await second.connectServer(ServerModeTests.client())
        XCTAssertEqual(second.cookSessions.map(\.key), [key])
        XCTAssertEqual(second.cookSessions[0].step, 2)
        XCTAssertEqual(second.cookSessions[0].checkedIngredients[r.id]?.count, 1)
        XCTAssertEqual(second.cookTimers.map(\.id), [timer.id])
        XCTAssertEqual(second.cookTimers[0].endDate, timer.endDate, "the end date is kept, not a countdown")
        XCTAssertTrue(second.cookTimers[0].isRunning)
    }

    func testDemoHouseholdDoesNotSaveCookState() {
        let r = recipe("红烧肉")
        let (store, _) = localStore([r])
        store.startCookSession(key: CookSession.key(r.id), title: r.name, meal: nil, recipeIDs: [r.id], entryIDs: [nil], deducted: false)
        XCTAssertNil(UserDefaults.standard.data(forKey: AppStore.cookStateKey))
    }

    // MARK: 做着做着加一道、食材清单

    func testAddDishAndIngredientChecklist() {
        let a = recipe("红烧肉"), b = recipe("炒青菜")
        let (store, _) = localStore([a, b])
        let key = CookSession.key(a.id)
        store.startCookSession(key: key, title: a.name, meal: nil, recipeIDs: [a.id], entryIDs: [nil], deducted: false)

        store.addDishToCook(key, recipeID: b.id, deductions: [], addToShopping: [])
        store.addDishToCook(key, recipeID: b.id, deductions: [], addToShopping: [])
        XCTAssertEqual(store.cookSession(key)?.recipeIDs, [a.id, b.id], "added once, at the end")
        XCTAssertEqual(store.cookSession(key)?.entryIDs.count, 2)
        XCTAssertEqual(store.sessionRecipes(key).map(\.name), ["红烧肉", "炒青菜"])

        let pork = a.ingredients[0].id
        store.toggleCookIngredient(key, recipeID: a.id, ingredientID: pork)
        XCTAssertEqual(store.cookSession(key)?.checkedIngredients[a.id], [pork])
        store.toggleCookIngredient(key, recipeID: a.id, ingredientID: pork)
        XCTAssertEqual(store.cookSession(key)?.checkedIngredients[a.id], [])
    }
}
