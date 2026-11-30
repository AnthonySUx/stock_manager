import XCTest
@testable import StockManager

/// 加购物项查重（#17）：连服务器时用服务器的同义词规则，本机还没传上去的也算；没连服务器时用本机规则。
@MainActor
final class DuplicateTests: XCTestCase {

    nonisolated(unsafe) static var queried: [String] = []

    static func handler(_ req: URLRequest) -> (Int, String) {
        let url = req.url!
        if url.path == "/api/restock/duplicates" {
            let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "name" }?.value ?? ""
            queried.append(name)
            let item = { (id: Int, n: String) in
                #"{"id": \#(id), "name": "\#(n)", "category_id": null, "category": null, "quantity_value": 2, "quantity_unit": "个", "source_item_id": null, "status": "pending", "notes": null, "created_at": null, "done_at": null, "shopping_checked_at": null, "shopping_checked": false, "match_reason": "synonym"}"#
            }
            let candidates = name == "tomato" ? [item(3, "番茄"), item(44, "西红柿")] : []
            return (200, #"{"query": "\#(name)", "normalized_name": "番茄", "candidates": [\#(candidates.joined(separator: ","))]}"#)
        }
        return ServerModeTests.household(req)
    }

    private var savedMember: Any?

    override func setUp() async throws {
        savedMember = UserDefaults.standard.object(forKey: "server.memberID")
        UserDefaults.standard.set(1, forKey: "server.memberID")
        Self.queried = []
        StubProtocol.handler = Self.handler
    }

    override func tearDown() async throws {
        StubProtocol.handler = nil
        UserDefaults.standard.set(savedMember, forKey: "server.memberID")
    }

    func testServerSynonymsFindTheExistingItem() async throws {
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        let found = await store.shoppingDuplicates(for: " tomato ")
        XCTAssertEqual(Self.queried, ["tomato"], "the name is trimmed")
        XCTAssertEqual(found.map(\.name), ["番茄", "西红柿"])
        XCTAssertNotNil(store.shoppingItem(found[0].id), "the first one is on this device's list and can be edited")
        XCTAssertNil(store.shoppingItem(found[1].id), "the second was added elsewhere since the last refresh: shown only")
    }

    func testUnsyncedLocalItemsCountToo() async throws {
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        store.shopping.insert(ShoppingItem(name: "鸡蛋", quantity: 6, unit: "个", addedBy: store.meID), at: 0)
        let found = await store.shoppingDuplicates(for: "鸡蛋")
        XCTAssertEqual(found.map(\.name), ["鸡蛋"])
    }

    func testWithoutAServerTheLocalRuleIsUsedAndBoughtItemsDoNotCount() async {
        let store = AppStore()
        var bought = ShoppingItem(name: "牛奶", quantity: 1, unit: "盒", addedBy: UUID())
        bought.isDone = true
        store.shopping = [ShoppingItem(name: "鸡蛋", quantity: 6, unit: "个", addedBy: UUID()), bought]
        let eggs = await store.shoppingDuplicates(for: "鸡蛋")
        XCTAssertEqual(eggs.map(\.name), ["鸡蛋"])
        let milk = await store.shoppingDuplicates(for: "牛奶")
        XCTAssertEqual(milk, [], "bought items do not block adding it again")
        let blank = await store.shoppingDuplicates(for: "  ")
        XCTAssertEqual(blank, [])
    }
}
