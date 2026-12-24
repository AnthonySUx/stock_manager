import XCTest
@testable import StockManager

/// 一顿饭几道菜合起来核对食材（#113）：连服务器时够不够、缺什么照 POST /api/recipes/cook-preview 说的，
/// 读不到就报错，不退回本机核对。
/// 家里：鸡蛋 6 个（item 7）。菜：359 西红柿炒鸡蛋（鸡蛋 3、番茄 2、盐适量）、360 蒸蛋（鸡蛋 4）、361 蛋花汤（鸡蛋 1）。
@MainActor
final class CookPreviewTests: XCTestCase {

    private var requests: [(method: String, path: String, body: [String: Any])] = []
    private var previewResponse: (Int, String) = (200, CookPreviewTests.preview)
    private var itemResponses: [(Int, String)] = []
    /// 这几道菜第一次 POST /cook 回 409 cook_nothing_consumed
    private var nothingConsumed: Set<Int> = []
    /// 这几道菜的鸡蛋回「不够」
    private var shortOnEggs: Set<Int> = []
    private var checkPaths: [String] {
        requests.map(\.path).filter {
            ["/api/items", "/api/items/7/consume", "/api/recipes/cook-preview"].contains($0)
        }
    }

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
        XCTAssertEqual(eggs.uses.map(\.recipeName).count, 4, "Both servings of 西红柿炒鸡蛋 and the eggs used up before 蛋花汤 join the same line")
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
        store.items[store.items.firstIndex { $0.name == "鸡蛋" }!].quantity = 1
        // 即使刚刷新的库存数偏低，也以核对接口为准。
        itemResponses = [(200, "[" + Self.inventoryEgg(quantity: 1) + "]")]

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

    func testCheckWaitsForCommittedConsumptionBeforeRefreshingAndPosting() async throws {
        let store = try await connected()
        let egg = try XCTUnwrap(store.items.first)
        let dishes = try recipes(store, [359, 360, 361])
        XCTAssertTrue(store.commit("消耗", toast: nil) { store.consume(egg.id, amount: 1) })

        _ = try await store.checkMeal(dishes)
        await store.waitForPendingWrites()

        XCTAssertEqual(checkPaths, ["/api/items/7/consume", "/api/items", "/api/recipes/cook-preview"])
    }

    func testRefreshMapsAnItemMissingFromTheLocalInventory() async throws {
        let store = try await connected()
        XCTAssertFalse(store.items.contains { store.backendID($0.id, .item) == 70 })
        itemResponses = [(200, "[" + Self.inventoryEgg(id: 70) + "]")]
        previewResponse = (200, Self.eggPreview(itemID: 70))

        let result = try await store.checkMeal(try recipes(store, [361]))

        let line = try XCTUnwrap(result.lines.first)
        XCTAssertFalse(line.isMissing)
        XCTAssertEqual(line.item?.id, RemoteID.uuid(.item, 70))
        XCTAssertEqual(checkPaths, ["/api/items", "/api/recipes/cook-preview"])
    }

    func testMissingPreviewItemRefreshesAndChecksOnceMore() async throws {
        let store = try await connected()
        itemResponses = [(200, "[]"), (200, "[" + Self.inventoryEgg(id: 70) + "]")]
        previewResponse = (200, Self.eggPreview(itemID: 70))

        let result = try await store.checkMeal(try recipes(store, [361]))

        let line = try XCTUnwrap(result.lines.first)
        XCTAssertFalse(line.isMissing)
        XCTAssertEqual(line.item?.id, RemoteID.uuid(.item, 70))
        XCTAssertEqual(checkPaths, ["/api/items", "/api/recipes/cook-preview", "/api/items", "/api/recipes/cook-preview"])
    }

    func testMissingPreviewItemAfterTwoChecksThrows() async throws {
        let store = try await connected()
        itemResponses = [(200, "[]"), (200, "[]")]
        previewResponse = (200, Self.eggPreview(itemID: 70))

        do {
            _ = try await store.checkMeal(try recipes(store, [361]))
            XCTFail("expected an error")
        } catch {}
        XCTAssertEqual(checkPaths, ["/api/items", "/api/recipes/cook-preview", "/api/items", "/api/recipes/cook-preview"])
    }

    func testInventoryRefreshFailureThrowsWithoutPostingOrShowingAToast() async throws {
        let store = try await connected()
        itemResponses = [(500, #"{"code": "internal_error"}"#)]
        let previousToast = store.toast?.id

        do {
            _ = try await store.checkMeal(try recipes(store, [359]))
            XCTFail("expected an error")
        } catch APIError.server(let status, _, _) {
            XCTAssertEqual(status, 500)
        }
        XCTAssertEqual(checkPaths, ["/api/items"])
        XCTAssertEqual(store.toast?.id, previousToast)
    }

    func testDuplicateRecipeSendsOneIDButPreparesAndDeductsTwoServings() async throws {
        let store = try await connected()
        previewResponse = (200, Self.eggPreview())

        let result = try await store.checkMeal(try recipes(store, [361, 361]))

        let posts = requests.filter { $0.path == "/api/recipes/cook-preview" }
        XCTAssertEqual(posts.count, 1)
        XCTAssertEqual(posts.first?.body["recipe_ids"] as? [Int], [361])
        let line = try XCTUnwrap(result.lines.first)
        XCTAssertEqual(line.totalText, qtyText(2, "个", source: line.uses[0].ingredient.unitSource))
        XCTAssertEqual(CookPlanner.deductions(result.lines, store: store).first?.amount, 2)
    }

    // MARK: 扣多少照服务器分的，按道菜分开发

    func testTheDeductionPageUsesTheServersAllocationsPerDish() async throws {
        // 359 本机菜谱写 3 个蛋，服务器只分了 2 个：以服务器为准
        previewResponse = (200, #"""
        {"recipes": [\#(Self.recipe(359, suggestions: [Self.egg(2)], unmatched: ["番茄"])), \#(Self.recipe(360, suggestions: [Self.egg(4)]))],
         "shortages": []}
        """#)
        let store = try await connected()
        let result = try await store.checkMeal(try recipes(store, [359, 360]))

        let lines = CookPlanner.deductions(result, store: store)
        XCTAssertEqual(lines.count, 1)
        let eggs = try XCTUnwrap(lines.first)
        XCTAssertEqual(eggs.amount, 6, "2 + 4 from the server, not the recipe's 3 + 4 = 7")
        XCTAssertTrue(eggs.include)
        XCTAssertFalse(eggs.needsChoice)
        XCTAssertEqual(eggs.shares.map(\.amount), [2, 4])
        XCTAssertEqual(eggs.deductions.map(\.amount), [2, 4])
        XCTAssertEqual(eggs.deductions.map(\.recipeID), [dishes(store)[359], dishes(store)[360]])
    }

    func testADishTheServerCouldNotMeasureIsNamedOnTheRow() async throws {
        // 360 的鸡蛋服务器分不了量（needs_user_input，没有 allocations）
        previewResponse = (200, #"""
        {"recipes": [\#(Self.recipe(359, suggestions: [Self.egg(3)], unmatched: ["番茄"])),
                     \#(Self.recipe(360, suggestions: [Self.egg(0)]))], "shortages": []}
        """#)
        let store = try await connected()
        let result = try await store.checkMeal(try recipes(store, [359, 360]))
        let eggs = try XCTUnwrap(CookPlanner.deductions(result, store: store).first)
        XCTAssertEqual(eggs.amount, 3)
        XCTAssertTrue(eggs.basis.contains("蒸蛋"), eggs.basis)
    }

    func testEachDishSendsOnlyItsOwnShareWhenCooked() async throws {
        let store = try await connected()
        let meal = try recipes(store, [359, 360, 361])
        let result = try await store.checkMeal(meal)
        let lines = CookPlanner.deductions(result, store: store)
        XCTAssertEqual(lines.first?.amount, 6)

        store.cookToTheEnd(recipeIDs: meal.map(\.id), deductions: lines.flatMap(\.deductions))
        await store.waitForPendingWrites()

        XCTAssertEqual(consumed(359), [[7: 3]])
        XCTAssertEqual(consumed(360), [[7: 3]])
        XCTAssertEqual(consumed(361), [[:]], "蛋花汤 got no eggs: it is recorded as cooked without deducting")
    }

    func testTwoDishesThatDeductedNothingShareOneBannerAndAreBothRecorded() async throws {
        let store = try await connected()
        let meal = try recipes(store, [359, 360])
        let lines = CookPlanner.deductions(try await store.checkMeal(meal), store: store)
        nothingConsumed = [359, 360]

        store.cookToTheEnd(recipeIDs: meal.map(\.id), deductions: lines.flatMap(\.deductions))
        await store.waitForPendingWrites()

        let banner = try XCTUnwrap(store.banner)
        XCTAssertTrue(banner.message.contains("西红柿炒鸡蛋") && banner.message.contains("蒸蛋"), banner.message)
        try XCTUnwrap(banner.retry)()
        await store.waitForPendingWrites()
        XCTAssertEqual(consumed(359), [[7: 3], [:]], "recorded as cooked without deducting")
        XCTAssertEqual(consumed(360), [[7: 3], [:]])
        XCTAssertNil(store.banner)
    }

    func testShortfallsOfSeveralDishesAreReportedTogether() async throws {
        let store = try await connected()
        let meal = try recipes(store, [359, 360])
        let lines = CookPlanner.deductions(try await store.checkMeal(meal), store: store)
        shortOnEggs = [359, 360]

        store.cookToTheEnd(recipeIDs: meal.map(\.id), deductions: lines.flatMap(\.deductions))
        await store.waitForPendingWrites()

        let text = try XCTUnwrap(store.toast?.text)
        XCTAssertTrue(text.contains("西红柿炒鸡蛋") && text.contains("蒸蛋"), text)
    }

    func testChangingTheAmountKeepsEarlierDishesWholeAndPutsTheRestOnTheLast() async throws {
        let store = try await connected()
        let result = try await store.checkMeal(try recipes(store, [359, 360]))
        var eggs = try XCTUnwrap(CookPlanner.deductions(result, store: store).first)

        eggs.amount = 4
        XCTAssertEqual(eggs.deductions.map(\.amount), [3, 1])
        eggs.amount = 2
        XCTAssertEqual(eggs.deductions.map(\.amount), [2], "the second dish gets nothing")
        eggs.amount = 6.5
        XCTAssertEqual(eggs.deductions.map(\.amount), [3, 3.5], "extra goes on the last dish")
        eggs.include = false
        XCTAssertTrue(eggs.deductions.isEmpty)
    }

    func testAnIngredientSplitOverTwoBatchesGetsALinePerBatch() async throws {
        // 第一盒（7）只剩 2 个，服务器从第二盒（8）补 1 个
        previewResponse = (200, #"""
        {"recipes": [\#(Self.recipe(359, suggestions: [Self.egg(2, also: (8, 1))]))], "shortages": []}
        """#)
        let store = try await connected()
        itemResponses = [(200, "[" + Self.inventoryEgg(quantity: 2) + "," + Self.inventoryEgg(id: 8, quantity: 6) + "]")]
        let meal = try recipes(store, [359])
        let result = try await store.checkMeal(meal)

        let lines = CookPlanner.deductions(result, store: store)
        XCTAssertEqual(lines.map { store.backendID($0.itemID, .item) }, [7, 8])
        XCTAssertEqual(lines.map(\.amount), [2, 1])
        XCTAssertFalse(lines[0].basis.contains("菜谱"), "2 is only part of the recipe's 3: \(lines[0].basis)")
        XCTAssertTrue(lines[0].basis.contains("西红柿炒鸡蛋"), lines[0].basis)
        XCTAssertEqual(Set(lines.map(\.id)).count, 2)

        store.cookToTheEnd(recipeIDs: meal.map(\.id), deductions: lines.flatMap(\.deductions))
        await store.waitForPendingWrites()
        XCTAssertEqual(consumed(359), [[7: 2, 8: 1]])
    }

    /// 要 3 个：第一盒（7）2 个 + 第二盒（8）1 个；家里还有第三盒（9）10 个
    private func splitEggs() async throws -> (store: AppStore, meal: [Recipe], lines: [DeductLine], third: InventoryItem) {
        previewResponse = (200, #"""
        {"recipes": [\#(Self.recipe(359, suggestions: [Self.egg(2, also: (8, 1))]))], "shortages": []}
        """#)
        let store = try await connected()
        itemResponses = [(200, "[" + Self.inventoryEgg(quantity: 2) + "," + Self.inventoryEgg(id: 8, quantity: 6) + ","
                          + Self.inventoryEgg(id: 9, quantity: 10) + "]")]
        let meal = try recipes(store, [359])
        let lines = CookPlanner.deductions(try await store.checkMeal(meal), store: store)
        XCTAssertEqual(lines.map(\.amount), [2, 1])
        return (store, meal, lines, try XCTUnwrap(store.item(RemoteID.uuid(.item, 9))))
    }

    func testSwitchingOneOfTwoBatchesMovesOnlyThatPart() async throws {
        var (store, meal, lines, third) = try await splitEggs()
        lines[1] = CookPlanner.switched(lines[1], to: third, store: store)
        XCTAssertEqual(lines.map(\.amount), [2, 1], "still 3 in total, not 2 + 3")
        XCTAssertFalse(lines[1].basis.contains("菜谱"), lines[1].basis)
        XCTAssertTrue(lines[1].basis.contains("西红柿炒鸡蛋"), lines[1].basis)

        store.cookToTheEnd(recipeIDs: meal.map(\.id), deductions: CookPlanner.deductions(from: lines, store: store))
        await store.waitForPendingWrites()
        XCTAssertEqual(consumed(359), [[7: 2, 9: 1]])
        XCTAssertNil(store.banner)
    }

    func testAnEditedPartIsKeptWhenSwitchingAndASmallBatchDoesNotShrinkItForGood() async throws {
        var (store, _, lines, third) = try await splitEggs()
        let first = try XCTUnwrap(store.item(lines[0].itemID))
        var small = third
        small.id = UUID(); small.quantity = 1
        store.items.append(small)

        var line = CookPlanner.switched(lines[0], to: small, store: store)
        XCTAssertEqual(line.amount, 1, "capped at what the batch has")
        line = CookPlanner.switched(line, to: first, store: store)
        XCTAssertEqual(line.amount, 2, "back to the full part")

        lines[1].amount = 4
        line = CookPlanner.switched(lines[1], to: third, store: store)
        XCTAssertEqual(line.amount, 4, "the amount I set moves along")
        XCTAssertEqual(line.deductions.map(\.amount), [4])
    }

    func testAPartSwitchedToAnotherUnitConvertsOnlyThatPart() async throws {
        var (store, _, lines, third) = try await splitEggs()
        third.id = UUID(); third.unit = "g"; third.quantity = 1000
        store.items.append(third)
        let line = CookPlanner.switched(lines[1], to: third, store: store)
        XCTAssertEqual(line.amount, 50, "one egg, not three")
        XCTAssertEqual(line.deductions.map(\.recipeID), lines[1].deductions.map(\.recipeID), "still that dish's share")
        lines[1] = line
        XCTAssertEqual(CookPlanner.switched(line, to: try XCTUnwrap(store.item(RemoteID.uuid(.item, 9))), store: store).amount, 1)
    }

    func testABatchAnotherLineUsesIsNotOfferedAndIsNeverSentTwice() async throws {
        var (store, meal, lines, _) = try await splitEggs()
        XCTAssertEqual(CookPlanner.choices(for: lines[0], in: lines).compactMap { store.backendID($0.item.id, .item) }.sorted(), [7, 9])

        // 设成不扣的那行不占着它那盒：别的行可以换过去
        var off = lines
        off[1].include = false
        XCTAssertEqual(CookPlanner.choices(for: off[0], in: off).compactMap { store.backendID($0.item.id, .item) }.sorted(), [7, 8, 9])

        // 就算两行落到同一盒，发出去也只有一条
        lines[0] = CookPlanner.switched(lines[0], to: try XCTUnwrap(store.item(lines[1].itemID)), store: store)
        let merged = CookPlanner.deductions(from: lines, store: store)
        XCTAssertEqual(merged.map(\.amount), [3])
        store.cookToTheEnd(recipeIDs: meal.map(\.id), deductions: lines.flatMap(\.deductions))
        await store.waitForPendingWrites()
        XCTAssertEqual(consumed(359), [[8: 3]])
        XCTAssertNil(store.banner, "the server would reject the same item twice")

        lines[0].amount = 6; lines[1].amount = 4
        XCTAssertEqual(CookPlanner.deductions(from: lines, store: store).map(\.amount), [6], "never more than the batch has")
    }

    func testThePrepListShowsEveryBatchAnIngredientIsTakenFrom() async throws {
        // 要 3 个：第一盒（7）2 个不够，服务器从第二盒（8）补 1 个。清单那行要说家里两盒，不只说 2 个
        previewResponse = (200, #"""
        {"recipes": [\#(Self.recipe(359, suggestions: [Self.egg(2, also: (8, 1))]))], "shortages": []}
        """#)
        let store = try await connected()
        itemResponses = [(200, "[" + Self.inventoryEgg(quantity: 2) + "," + Self.inventoryEgg(id: 8, quantity: 6) + "]")]
        let result = try await store.checkMeal(try recipes(store, [359]))

        XCTAssertEqual(result.lines.count, 1, "one prep line per ingredient, not per batch")
        let eggs = try XCTUnwrap(result.lines.first)
        XCTAssertEqual(eggs.otherBatches.map { store.backendID($0.id, .item) }, [8])
        XCTAssertEqual(eggs.homeText, L("家里 \(qtyText(2, "个") + " + " + qtyText(6, "个"))"))
        XCTAssertNil(eggs.shortage)
    }

    func testABatchUsedAloneSaysOnlyWhatIsInIt() async throws {
        previewResponse = (200, Self.eggPreview())
        let store = try await connected()
        let result = try await store.checkMeal(try recipes(store, [361]))
        let eggs = try XCTUnwrap(result.lines.first)
        XCTAssertTrue(eggs.otherBatches.isEmpty)
        XCTAssertEqual(eggs.homeText, L("家里 \(qtyText(6, "个"))"))
    }

    func testTheSameDishTwiceIsCookedTwiceWithAShareEach() async throws {
        previewResponse = (200, Self.eggPreview())
        let store = try await connected()
        let meal = try recipes(store, [361, 361])
        let result = try await store.checkMeal(meal)
        let lines = CookPlanner.deductions(result, store: store)
        XCTAssertEqual(lines.first?.amount, 2)
        XCTAssertEqual(lines.first?.deductions.map(\.occurrence), [0, 1])

        store.cookToTheEnd(recipeIDs: meal.map(\.id), deductions: lines.flatMap(\.deductions))
        await store.waitForPendingWrites()
        XCTAssertEqual(consumed(361), [[7: 1], [7: 1]])
    }

    func testTwiceTheSameDishNeverDeductsMoreThanThereIs() async throws {
        // 服务器给 361 分了 4 个（只算一份）；做两份就是 8，家里只有 6
        previewResponse = (200, #"{"recipes": [\#(Self.recipe(361, suggestions: [Self.egg(4)]))], "shortages": []}"#)
        let store = try await connected()
        let result = try await store.checkMeal(try recipes(store, [361, 361]))
        let eggs = try XCTUnwrap(CookPlanner.deductions(result, store: store).first)
        XCTAssertEqual(eggs.amount, 6)
        XCTAssertEqual(eggs.deductions.map(\.amount), [4, 2])
        XCTAssertEqual(eggs.shares.map(\.amount), [4, 2], "the row says 4 + 2, not 4 + 4 when only 6 are taken")
    }

    func testSwitchingToAnotherBatchKeepsTheSplitOnlyInTheSameUnit() async throws {
        let store = try await connected()
        let result = try await store.checkMeal(try recipes(store, [359, 360]))
        let eggs = try XCTUnwrap(CookPlanner.deductions(result, store: store).first)
        var box = store.items[0]
        box.id = UUID(); box.quantity = 10
        var tray = box
        tray.id = UUID(); tray.unit = "盒"; tray.quantity = 1
        store.items += [box, tray]

        XCTAssertEqual(CookPlanner.switched(eggs, to: box, store: store).deductions.map(\.recipeID), eggs.deductions.map(\.recipeID))
        let other = CookPlanner.switched(eggs, to: tray, store: store)
        XCTAssertNil(other.amount, "3个 cannot be turned into 盒: the user picks")
        XCTAssertEqual(other.shares.map(\.recipeID), [eggs.shares[0].recipeID], "counted on the first dish that uses it")
    }

    /// 没有服务器核对时按菜谱用量分：做好哪道扣哪道的（#273）
    func testWithoutAServerCheckEachDishStillHasItsOwnShare() async throws {
        let store = try await connected()
        let meal = try recipes(store, [359, 360])
        let lines = CookPlanner.deductions(CookPlanner.prep(meal, store: store), store: store)
        XCTAssertEqual(lines.first?.shares.map(\.amount), [3, 3])

        store.cookToTheEnd(recipeIDs: meal.map(\.id), deductions: lines.flatMap(\.deductions))
        await store.waitForPendingWrites()
        XCTAssertEqual(consumed(359), [[7: 3]])
        XCTAssertEqual(consumed(360), [[7: 3]])
    }

    // MARK: 工具

    /// 每个 POST /recipes/{id}/cook 扣了什么：[库存 id: 量]
    private func consumed(_ recipe: Int) -> [[Int: Double]] {
        requests.filter { $0.method == "POST" && $0.path == "/api/recipes/\(recipe)/cook" }.map { r in
            let items = r.body["consume_items"] as? [[String: Any]] ?? []
            return Dictionary(items.map { ($0["item_id"] as! Int, ($0["quantity"] as! NSNumber).doubleValue) }, uniquingKeysWith: +)
        }
    }

    private func dishes(_ store: AppStore) -> [Int: UUID] {
        Dictionary(store.recipes.compactMap { r in store.backendID(r.id, .recipe).map { ($0, r.id) } }, uniquingKeysWith: { a, _ in a })
    }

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
        case ("GET", "/api/items") where !itemResponses.isEmpty:
            return itemResponses.removeFirst()
        case ("POST", "/api/items/7/consume"):
            return (200, Self.inventoryEgg(quantity: 5))
        case ("GET", "/api/meals"):
            return (200, "[]")
        case ("POST", "/api/recipes/cook-preview"):
            return previewResponse
        case ("POST", _) where path.hasPrefix("/api/recipes/") && path.hasSuffix("/cook"):
            let id = Int(path.split(separator: "/")[2]) ?? 0
            // 和真的服务器一样：一个请求里同一份库存不能出现两次
            let ids = (body["consume_items"] as? [[String: Any]] ?? []).compactMap { $0["item_id"] as? Int }
            if Set(ids).count != ids.count { return (422, #"{"code": "duplicate_item", "params": {}, "detail": "Duplicate stock item"}"#) }
            if nothingConsumed.remove(id) != nil { return (409, #"{"code": "cook_nothing_consumed", "params": {}, "detail": "nothing"}"#) }
            if shortOnEggs.contains(id) {
                return (200, #"{"usage_history_id": 1, "message": "ok", "recipe_id": \#(id), "title": "菜", "lines": [{"item_id": 7, "ingredient_name": "鸡蛋", "result": "insufficient", "consumed_quantity": 1, "requested": 3, "available": 1}]}"#)
            }
            return (200, #"{"usage_history_id": 1, "message": "ok", "recipe_id": \#(id), "title": "菜", "lines": []}"#)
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

    private static func inventoryEgg(id: Int = 7, quantity: Int = 6) -> String {
        #"""
        {"id": \#(id), "name": "鸡蛋", "category_id": 9, "owner": "", "purchase_date": "2026-11-29",
         "category": {"id": 9, "name": "蔬菜", "slug": "veg", "parent_id": 1,
                      "recipe_usage": "always", "is_system": true, "sort_order": 0},
         "quantity_value": \#(quantity), "quantity_unit": "个", "location": "冰箱",
         "unopened_expiration_date": "infinite", "current_expiration_date": "infinite", "status": "active"}
        """#
    }

    private static func eggPreview(itemID: Int = 7) -> String {
        #"{"recipes": [\#(recipe(361, suggestions: [egg(1, itemID: itemID)]))], "shortages": []}"#
    }

    private static func egg(_ allocated: Double, itemID: Int = 7, also: (Int, Double)? = nil) -> String {
        let more = also.map { #", {"item_id": \#($0.0), "quantity": \#($0.1)}"# } ?? ""
        return #"""
        {"ingredient_name": "鸡蛋", "item_id": \#(itemID), "item_name": "鸡蛋", "available_quantity": 6, "available_unit": "个",
         "recipe_quantity": "\#(Int(allocated))个", "suggested_quantity": \#(allocated), "unit": "个",
         "allocations": [{"item_id": \#(itemID), "quantity": \#(allocated)}\#(more)], "needs_user_input": false,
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
