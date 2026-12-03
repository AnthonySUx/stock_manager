import XCTest
@testable import StockManager

@MainActor
final class ShoppingUnitSourceTests: XCTestCase {
    func testTranslatedRecipeUnitsStayTheSameInShopping() throws {
        let store = AppStore()
        let ingredients = [
            RecipeIngredient(name: "にんにく", amount: 2, unit: "片", sourceName: "大蒜"),
            RecipeIngredient(name: "米", amount: 2, unit: "杯", sourceName: "大米"),
        ]
        for ingredient in ingredients {
            let line = PrepLine(id: ingredient.name, name: ingredient.name, item: nil, options: [],
                                uses: [PrepUse(recipeName: "炊き込みご飯", ingredient: ingredient)])
            let amount = line.buyQty
            XCTAssertEqual(amount.unitSource, .localized)
            XCTAssertTrue(store.addToShopping(name: ingredient.name, qty: amount.qty, unit: amount.unit,
                                              source: .recipeGap("炊き込みご飯"), silent: true,
                                              sourceName: ingredient.sourceName, unitSource: amount.unitSource))
            let item = try XCTUnwrap(store.pendingShopping(named: ingredient.matchName))
            XCTAssertEqual(item.quantityText(2, language: .japanese), "2\(ingredient.unit)")
        }
    }

    func testStockUnitIsTranslatedEvenWithAnOriginalIngredientName() throws {
        let store = AppStore()
        let stock = InventoryItem(name: "米", quantity: 1, unit: "杯", createdBy: store.meID)
        XCTAssertTrue(store.addToShopping(name: stock.name, qty: 2, unit: stock.unit,
                                          source: .recipeGap("炊き込みご飯"), linkedItemID: stock.id,
                                          silent: true, sourceName: "大米", unitSource: .stored))
        let item = try XCTUnwrap(store.shopping.first)
        XCTAssertEqual(item.unitSource, .stored)
        XCTAssertEqual(item.quantityText(2, language: .japanese), "2カップ")
    }

    func testShoppingCacheDecodesMissingUnitSourceAsStored() throws {
        let item = ShoppingItem(name: "にんにく", quantity: 2, unit: "片", source: .recipeGap("炒め物"),
                                addedBy: UUID(), sourceName: "大蒜", unitSource: .localized)
        let data = try JSONEncoder().encode(item)
        XCTAssertEqual(try JSONDecoder().decode(ShoppingItem.self, from: data), item)

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "unitSource")
        let decoded = try JSONDecoder().decode(ShoppingItem.self, from: JSONSerialization.data(withJSONObject: legacy))
        var expected = item
        expected.unitSource = .stored
        XCTAssertEqual(decoded, expected)
    }

    func testStockMergeAndRemainingShoppingEntryKeepUnitSource() throws {
        let store = AppStore()
        let item = ShoppingItem(name: "米", quantity: 2, unit: "杯", source: .recipeGap("炊き込みご飯"),
                                boughtQty: 1, isDone: true, addedBy: store.meID, sourceName: "大米",
                                unitSource: .localized)
        let existing = InventoryItem(name: item.name, quantity: 1, unit: item.unit, createdBy: store.meID)
        store.shopping = [item]
        store.items = [existing]

        XCTAssertEqual(store.stockIn([.init(shoppingID: item.id, name: item.name, qty: 1, unit: item.unit,
                                            location: "", expiry: nil, mergeTargetID: existing.id)], reviewed: true), 1)
        XCTAssertEqual(store.items.first?.quantity, 2)
        XCTAssertEqual(store.shoppingItem(item.id)?.unitSource, .localized)

        store.settleShortfall(item.id, keepRest: true, shortfall: 1)
        let remainder = try XCTUnwrap(store.pendingShopping(named: "大米"))
        XCTAssertEqual(remainder.unitSource, .localized)
        XCTAssertEqual(remainder.quantityText(1, language: .japanese), "1杯")
    }

    func testServerRefreshKeepsLocalSourceWhileTheRawUnitMatches() async throws {
        func household(unit: String) -> (URLRequest) -> (Int, String) {
            { request in
                let (status, body) = ServerModeTests.household(request)
                guard request.url?.path == "/api/restock" else { return (status, body) }
                return (status, body.replacingOccurrences(of: #""quantity_unit": "个""#,
                                                           with: #""quantity_unit": "\#(unit)""#))
            }
        }
        StubProtocol.handler = household(unit: "片")
        defer { StubProtocol.handler = nil }
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        XCTAssertEqual(store.shopping.first?.unitSource, .stored)
        store.shopping[0].unitSource = .localized

        await store.refreshFromServer()
        let retained = try XCTUnwrap(store.shopping.first)
        XCTAssertEqual(retained.unitSource, .localized)
        XCTAssertEqual(retained.quantityText(2, language: .japanese), "2片")
        let mapper = RemoteMapper(members: [], actingMemberID: store.meID)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(mapper.restockCreate(retained))) as? [String: Any])
        XCTAssertEqual(payload["quantity_unit"] as? String, "片")
        XCTAssertNil(payload["unit_source"])

        StubProtocol.handler = household(unit: "杯")
        await store.refreshFromServer()
        XCTAssertEqual(store.shopping.first?.unitSource, .stored)
        XCTAssertEqual(store.shopping.first?.quantityText(2, language: .japanese), "2カップ")
    }
}
