import XCTest
@testable import StockManager

/// 「正在用」的提示（#282）：开始做时告诉服务器，做好、放弃后去掉；别人在用的显示出来，超过时提醒。
@MainActor
final class StockHoldTests: XCTestCase {
    private var requests: [(method: String, path: String, body: [String: Any])] = []
    /// 库存的 in_use，照服务器的格式
    private var inUse = "[]"
    /// 另一份鸡蛋（10 个，过期更晚）的 in_use。nil = 没有这份
    private var otherInUse: String?
    private var holdStatus = 200
    private var holdCode = "internal_error"
    private var nothingConsumed = false

    private let recipe = RemoteID.uuid(.recipe, 359), egg = RemoteID.uuid(.item, 7)
    private var key: String { CookSession.key(recipe) }

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: AppStore.cookStateKey)
    }

    override func tearDown() {
        StubProtocol.handler = nil
        UserDefaults.standard.removeObject(forKey: AppStore.cookStateKey)
        super.tearDown()
    }

    // MARK: 告诉服务器

    func testStartingSendsTheAmountsOfEachDish() async throws {
        let store = try await cooking([3, 1])
        let hold = try XCTUnwrap(holds.first)
        let cook = try XCTUnwrap(store.cookSession(key)?.cookID)
        XCTAssertEqual(holds.count, 1)
        XCTAssertEqual(hold.method, "PUT")
        XCTAssertEqual(hold.path, path(cook))
        let lines = try XCTUnwrap(hold.body["lines"] as? [[String: Any]])
        XCTAssertEqual(lines.map { $0["dish_index"] as? Int }, [0, 1])
        XCTAssertEqual(lines.map { $0["quantity"] as? Double }, [3, 1])
        XCTAssertEqual(lines.map { $0["item_id"] as? Int }, [7, 7])
        XCTAssertEqual(lines.map { $0["recipe_id"] as? Int }, [359, 359])
        XCTAssertEqual(store.item(egg)?.quantity, 6, "a hint, stock does not change")
    }

    func testJustTheStepsSendsNothing() async throws {
        let store = try await connected()
        store.startCookSession(key: key, title: "菜", meal: nil, recipeIDs: [recipe], entryIDs: [nil])
        store.finishCook(key)
        await store.waitForPendingWrites()
        XCTAssertTrue(holds.isEmpty)
    }

    func testADoneDishNamesItsCookAndPlace() async throws {
        let store = try await cooking([3, 1])
        let session = try XCTUnwrap(store.cookSession(key))
        store.markDishDone(key, portionID: session.portions[1].id)
        await store.waitForPendingWrites()
        let cook = try XCTUnwrap(requests.last { $0.path.hasSuffix("/cook") })
        XCTAssertEqual(cook.body["cook_id"] as? String, session.cookID.uuidString.lowercased())
        XCTAssertEqual(cook.body["dish_index"] as? Int, 1)
        XCTAssertEqual(holds.count, 1, "the cook request releases that dish by itself")
        store.finishCook(key)
        await store.waitForPendingWrites()
        XCTAssertEqual(holds.last.map { "\($0.method) \($0.path)" }, "DELETE \(path(session.cookID))")
        XCTAssertTrue(store.pendingReleases.isEmpty)
    }

    func testAbandoningReleases() async throws {
        let store = try await cooking([3])
        let cook = try XCTUnwrap(store.cookSession(key)?.cookID)
        store.abandonCook(key)
        await store.waitForPendingWrites()
        XCTAssertEqual(holds.map { "\($0.method) \($0.path)" }, ["PUT \(path(cook))", "DELETE \(path(cook))"])
    }

    /// 服务器没扣成时提示还在：重新交一次，做好的那道不再占着
    func testADishThatDeductedNothingIsTakenOffTheHint() async throws {
        let store = try await cooking([3, 1])
        nothingConsumed = true
        store.markDishDone(key, portionID: store.cookSession(key)!.portions[0].id)
        await store.waitForPendingWrites()
        await store.waitForPendingWrites()   // 重新交的那次排在后面
        let lines = try XCTUnwrap(holds.last?.body["lines"] as? [[String: Any]])
        XCTAssertEqual(lines.map { $0["dish_index"] as? Int }, [1])
    }

    func testAFailedHintNeverInterruptsCookingAndIsTriedAgain() async throws {
        holdStatus = 500
        let store = try await cooking([3])
        XCTAssertNil(store.banner)
        XCTAssertNotEqual(store.toast?.text, L("正在保存"))
        store.saveCookProgress(key, dish: 0, step: 1)
        await store.waitForPendingWrites()
        XCTAssertEqual(holds.count, 1, "not on every page turn")
        store.cookSessions[0].holdsDueAt = .distantPast
        holdStatus = 200
        store.saveCookProgress(key, dish: 0, step: 2)
        await store.waitForPendingWrites()
        XCTAssertEqual(holds.count, 2)
        XCTAssertGreaterThan(try XCTUnwrap(store.cookSession(key)?.holdsDueAt), .now + 3000)
    }

    func testADeletedRecipeOrMealDoesNotLoseTheHint() async throws {
        holdStatus = 404; holdCode = "recipe_not_found"
        _ = try await cooking([3])
        XCTAssertEqual(holds.count, 2)
        let line = try XCTUnwrap((holds.last?.body["lines"] as? [[String: Any]])?.first)
        XCTAssertNil(line["recipe_id"])
        XCTAssertEqual(line["item_id"] as? Int, 7)
    }

    /// 断网时放弃：重开 App 后再告诉服务器
    func testAReleaseThatFailedSurvivesARelaunch() async throws {
        let first = try await cooking([3])
        let cook = try XCTUnwrap(first.cookSession(key)?.cookID)
        holdStatus = 503
        first.abandonCook(key)
        await first.waitForPendingWrites()
        XCTAssertEqual(first.pendingReleases, [cook])
        XCTAssertNil(first.banner)

        holdStatus = 200
        let store = try await connected(keepingRequests: true)
        await store.waitForPendingWrites()
        XCTAssertEqual(holds.last.map { "\($0.method) \($0.path)" }, "DELETE \(path(cook))")
        XCTAssertTrue(store.pendingReleases.isEmpty)
        XCTAssertNil(UserDefaults.standard.data(forKey: AppStore.cookStateKey))
    }

    func testTheCookKeepsItsIDAndPlacesAfterARelaunch() async throws {
        let first = try await cooking([3, 1])
        let before = try XCTUnwrap(first.cookSession(key))
        let store = try await connected()
        let after = try XCTUnwrap(store.cookSession(key))
        XCTAssertEqual(after.cookID, before.cookID)
        XCTAssertEqual(after.portions.map(\.index), [0, 1])
    }

    /// 前面的菜丢掉了：后面的编号不变，新加的不顶替
    func testPlacesNeverShift() {
        var s = CookSession(key: "k", title: "", meal: nil, portions: [CookPortion(recipeID: UUID()), CookPortion(recipeID: UUID())])
        s.portions.removeFirst()
        s.append(CookPortion(recipeID: UUID()))
        XCTAssertEqual(s.portions.map(\.index), [1, 2])
    }

    // MARK: 显示和提醒

    func testSomeoneElsesAmountIsShownAndKeptAside() async throws {
        inUse = "[\(use(4, name: "小明"))]"
        let store = try await connected()
        let item = try XCTUnwrap(store.item(egg))
        XCTAssertEqual(store.usingText(item), "小明正在用 4个")
        XCTAssertEqual(store.unusedQuantity(item), 2)
        let r = try XCTUnwrap(store.recipe(recipe))
        let lines = CookPlanner.leavingReserved(CookPlanner.deductions(CookPlanner.prep([r], store: store), store: store), store: store)
        XCTAssertEqual(lines.map(\.amount), [2], "the recipe needs 3, only 2 are not in use")
        XCTAssertNil(store.useWarning(item, amount: 2))
        XCTAssertEqual(store.useWarning(item, amount: 3), "会用到小明正在用的那份")
        // 提醒了也可以继续用
        store.commit("消耗", toast: nil) { store.consume(self.egg, amount: 5) }
        XCTAssertEqual(store.item(egg)?.quantity, 1)
        await store.waitForPendingWrites()
    }

    func testMyOwnCookIsNotCountedTwice() async throws {
        let store = try await cooking([3])
        let cook = try XCTUnwrap(store.cookSession(key)?.cookID)
        inUse = "[\(use(3, name: "妈妈", member: 1, cook: cook)), \(use(1, name: nil))]"
        await store.refreshFromServer()
        let item = try XCTUnwrap(store.item(egg))
        XCTAssertEqual(store.usingText(item), "我正在用 3个 · 家人正在用 1个")
        XCTAssertEqual(store.unusedQuantity(item), 2)
        // 放弃时核对自己用掉的：自己留的那份不算别人的
        XCTAssertNil(store.useWarning(item, amount: 3, excluding: key))
        store.abandonCook(key)
        XCTAssertEqual(store.usingText(item), "家人正在用 1个", "gone at once, before the server answers")
        await store.waitForPendingWrites()
    }

    func testExpiredOrOtherUnitHintsAreIgnored() async throws {
        inUse = "[\(use(4, name: "小明", expires: "2020-01-01T00:00:00"))]"
        let store = try await connected()
        XCTAssertNil(store.usingText(try XCTUnwrap(store.item(egg))))
        inUse = "[\(use(4, name: "小明"))]"
        await store.refreshFromServer()
        store.items[0].unit = "盒"
        XCTAssertNil(store.usingText(store.items[0]))
    }

    func testMealCheckSaysWhenItIsAllInUse() async throws {
        inUse = "[\(use(6, name: "小明"))]"
        let store = try await connected()
        let json = #"""
        {"recipes": [{"recipeId": 359, "title": "菜", "suggestions": [], "unmatchedIngredients": ["鸡蛋"]}],
         "shortages": [{"name": "鸡蛋", "unit": "个", "totalNeeded": 3, "totalAvailable": 0, "totalInUse": 6, "totalMissing": 3, "recipeIds": [359]}]}
        """#
        let preview = try JSONDecoder().decode(API.CookPreview.self, from: Data(json.utf8))
        let checked = try CookPlanner.prep([try XCTUnwrap(store.recipe(recipe))], preview: preview, store: store)
        XCTAssertEqual(checked.lines.map(\.inUseText), ["6个"])
        var lines = CookPlanner.leavingReserved(CookPlanner.deductions(checked, store: store), store: store)
        XCTAssertEqual(lines.map(\.itemID), [egg], "still listed, so it can be used anyway")
        XCTAssertEqual(lines.map(\.include), [false])
        XCTAssertTrue(CookPlanner.deductions(from: lines, store: store).isEmpty)
        lines[0].include = true; lines[0].amount = 2
        let used = CookPlanner.deductions(from: lines, store: store)
        XCTAssertEqual(used.map(\.amount), [2])
        XCTAssertEqual(used.map(\.recipeID), [recipe])
    }

    // MARK: 同样的食材有两份

    private let otherEgg = RemoteID.uuid(.item, 70)

    private func localLines(_ store: AppStore) throws -> [DeductLine] {
        let prep = CookPlanner.prep([try XCTUnwrap(store.recipe(recipe))], store: store)
        return CookPlanner.leavingReserved(CookPlanner.deductions(prep, store: store), store: store)
    }

    /// 单做一道、加一道菜不经过服务器分配：排第一的那份被占着时用另一份
    func testASingleDishUsesTheBatchNobodyIsUsing() async throws {
        otherInUse = "[]"
        let store = try await connected()
        XCTAssertEqual(try localLines(store).map(\.itemID), [egg], "nobody is cooking: the usual first choice")

        inUse = "[\(use(6, name: "小明"))]"
        await store.refreshFromServer()
        var lines = try localLines(store)
        XCTAssertEqual(lines.map(\.itemID), [otherEgg])
        XCTAssertEqual(lines.map(\.amount), [3])
        XCTAssertEqual(lines.map(\.include), [true])
        XCTAssertEqual(CookPlanner.deductions(from: lines, store: store).map(\.recipeID), [recipe])

        inUse = "[\(use(3, name: "小明"))]"
        await store.refreshFromServer()
        XCTAssertEqual(try localLines(store).map(\.itemID), [egg], "enough is left in the first one")

        inUse = "[\(use(6, name: "小明"))]"; otherInUse = "[\(use(8, name: "小明"))]"
        await store.refreshFromServer()
        lines = try localLines(store)
        XCTAssertEqual(lines.map(\.itemID), [otherEgg], "neither is enough: the one with more left")
        XCTAssertEqual(lines.map(\.amount), [2])

        otherInUse = "[\(use(10, name: "小明"))]"
        await store.refreshFromServer()
        XCTAssertEqual(try localLines(store).map(\.itemID), [egg], "no better choice: stay")
    }

    /// 我自己正在做的菜占着的也一样
    func testASingleDishAvoidsMyOwnOtherCook() async throws {
        otherInUse = "[]"
        let store = try await cooking([5])
        XCTAssertEqual(try localLines(store).map(\.itemID), [otherEgg])
    }

    /// 一份分完了还差，另一份全被占着：说清楚，并列在扣减页上
    func testAShortageSaysWhatElseIsInUse() async throws {
        otherInUse = "[\(use(10, name: "小明"))]"
        let store = try await connected()
        let checked = try mealCheck(store, needed: 8, inUse: 10)
        XCTAssertEqual(checked.lines.map(\.inUseText), ["10个"])
        XCTAssertEqual(checked.lines.first?.shortage, 2)
        var lines = CookPlanner.leavingReserved(CookPlanner.deductions(checked, store: store), store: store)
        XCTAssertEqual(lines.map(\.itemID), [egg, otherEgg])
        XCTAssertEqual(lines.map(\.include), [true, false])
        XCTAssertEqual(CookPlanner.deductions(from: lines, store: store).map(\.amount), [6])
        lines[1].include = true; lines[1].amount = 2
        let used = CookPlanner.deductions(from: lines, store: store)
        XCTAssertEqual(used.map(\.amount), [6, 2])
        XCTAssertEqual(used.map(\.recipeID), [recipe, recipe])
    }

    /// 占着的就是已经列出来的那份：那一行自己会写，不重复说「另有」
    func testAShortageInTheListedBatchIsNotSaidTwice() async throws {
        inUse = "[\(use(4, name: "小明"))]"
        let store = try await connected()
        let checked = try mealCheck(store, needed: 3, given: 2, inUse: 4)
        XCTAssertEqual(checked.lines.map(\.inUseText), [nil])
        XCTAssertEqual(CookPlanner.deductions(checked, store: store).map(\.itemID), [egg])
    }

    /// 菜谱要 needed 个，服务器从第一份分了 given 个
    private func mealCheck(_ store: AppStore, needed: Double, given: Double = 6, inUse: Double) throws -> CookPlanner.Checked {
        let json = """
        {"recipes": [{"recipeId": 359, "title": "菜", "suggestions": [{"ingredientName": "鸡蛋", "itemId": 7, "itemName": "鸡蛋",
           "availableQuantity": 6, "availableUnit": "个", "suggestedQuantity": \(given), "unit": "个", "needsUserInput": false,
           "status": "active", "confidence": "high", "allocations": [{"itemId": 7, "quantity": \(given)}]}], "unmatchedIngredients": []}],
         "shortages": [{"name": "鸡蛋", "unit": "个", "totalNeeded": \(needed), "totalAvailable": \(given), "totalInUse": \(inUse),
           "totalMissing": \(needed - given), "recipeIds": [359]}]}
        """
        let i = try XCTUnwrap(store.recipes.firstIndex { $0.id == recipe })
        store.recipes[i].ingredients[0].amount = needed
        return try CookPlanner.prep([store.recipes[i]], preview: JSONDecoder().decode(API.CookPreview.self, from: Data(json.utf8)), store: store)
    }

    // MARK: 自己的另一台设备

    func testMyOtherDeviceIsAddedToMyAmount() async throws {
        let store = try await cooking([3])
        inUse = "[\(use(2, name: "妈妈", member: 1))]"
        await store.refreshFromServer()
        let item = try XCTUnwrap(store.item(egg))
        XCTAssertEqual(store.usingText(item), "我正在用 5个")
        XCTAssertEqual(store.othersUsingText(item), "我正在用 2个")
        XCTAssertEqual(store.useWarning(item, amount: 2), "会用到正在做的菜留的那份", "not 我正在用的那份")
    }

    // MARK: 工具

    private var holds: [(method: String, path: String, body: [String: Any])] { requests.filter { $0.path.hasPrefix("/api/stock-holds/") } }
    private func path(_ cook: UUID) -> String { "/api/stock-holds/\(cook.uuidString.lowercased())" }

    private func use(_ n: Double, name: String?, member: Int = 9, cook: UUID = UUID(), expires: String = "2099-01-01T00:00:00") -> String {
        let holder = name.map { #"{"id": \#(member), "name": "\#($0)", "color": "red", "archived": false}"# } ?? "null"
        let memberID = name == nil ? "null" : "\(member)"
        return #"{"cook_id": "\#(cook.uuidString.lowercased())", "member_id": \#(memberID), "member": \#(holder), "quantity": \#(n), "expires_at": "\#(expires)"}"#
    }

    /// 同一道菜做几份，每份各用几个鸡蛋
    private func cooking(_ amounts: [Double]) async throws -> AppStore {
        let store = try await connected()
        store.commit("开始做饭", toast: "用量记下了") {
            store.startCookSession(key: self.key, title: "菜", meal: nil, recipeIDs: amounts.map { _ in self.recipe }, entryIDs: amounts.map { _ in nil },
                                   deductions: amounts.enumerated().map { .init(itemID: self.egg, amount: $1, recipeID: self.recipe, occurrence: $0) })
        }
        XCTAssertEqual(store.toast?.text, "用量记下了", "no 正在保存 for a hint")
        await store.waitForPendingWrites()
        return store
    }

    private func connected(keepingRequests: Bool = false) async throws -> AppStore {
        StubProtocol.handler = { [unowned self] r in self.handle(r) }
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        if !keepingRequests { requests.removeAll() }
        return store
    }

    private func handle(_ request: URLRequest) -> (Int, String) {
        let method = request.httpMethod ?? "GET", path = request.url!.path
        let body = request.bodyStreamData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        requests.append((method, path, body))
        if path.hasPrefix("/api/stock-holds/") {
            if holdStatus != 200 { return (holdStatus, #"{"code": "\#(holdCode)"}"#) }
            return method == "DELETE" ? (204, "") : (200, #"{"cook_id": "x", "expires_at": null, "lines": []}"#)
        }
        if path.hasSuffix("/cook") {
            if nothingConsumed { return (409, #"{"code": "cook_nothing_consumed", "params": {}, "detail": "x"}"#) }
            return (200, #"{"usage_history_id": 1, "message": "ok", "recipe_id": 359, "title": "菜", "lines": []}"#)
        }
        let (status, json) = ServerModeTests.household(request)
        guard method == "GET", path == "/api/items",
              var items = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] else { return (status, json) }
        items[0]["in_use"] = try! JSONSerialization.jsonObject(with: Data(inUse.utf8))
        if let otherInUse {
            var other = items[0]
            other["id"] = 70; other["quantity_value"] = 10
            other["unopened_expiration_date"] = "2099-01-01"; other["current_expiration_date"] = "2099-01-01"
            other["in_use"] = try! JSONSerialization.jsonObject(with: Data(otherInUse.utf8))
            items.append(other)
        }
        return (status, String(data: try! JSONSerialization.data(withJSONObject: items), encoding: .utf8)!)
    }
}
