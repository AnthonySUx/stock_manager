import XCTest
@testable import StockManager

/// #122：后端修复（#96–#103）带来的错误码、做饭没扣成功时的处理。
@MainActor
final class BackendFixTests: XCTestCase {

    struct Sent { let method: String; let path: String; let body: [String: Any] }
    nonisolated(unsafe) static var sent: [Sent] = []
    nonisolated(unsafe) static var cookReplies: [(Int, String)] = []

    static func handler(_ req: URLRequest) -> (Int, String) {
        let method = req.httpMethod ?? "GET"
        let path = req.url!.path
        if method == "GET" {
            if path == "/api/limited" { return (429, #"{"code": "rate_limited", "params": {"retry_after": 30}, "detail": "slow down"}"#) }
            if path == "/api/short" { return (422, #"{"code": "consume_exceeds_stock", "params": {"available": 2.5}, "detail": "too much"}"#) }
            return ServerModeTests.household(req)
        }
        // 「正在用」的提示不是这里要看的，见 StockHoldTests
        if path.hasPrefix("/api/stock-holds/") { return (200, "{}") }
        let data = req.httpBody ?? req.bodyStreamData ?? Data()
        sent.append(Sent(method: method, path: path, body: (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]))
        if path.hasSuffix("/cook") { return cookReplies.isEmpty ? (200, ok) : cookReplies.removeFirst() }
        return (200, #"{"message": "ok"}"#)
    }

    static let ok = #"{"usage_history_id": 1, "message": "ok", "recipe_id": 359, "title": "x", "lines": []}"#

    private var savedMember: Any?

    override func setUp() async throws {
        savedMember = UserDefaults.standard.object(forKey: "server.memberID")
        UserDefaults.standard.set(1, forKey: "server.memberID")
        Self.sent = []
        Self.cookReplies = []
        StubProtocol.handler = Self.handler
    }

    override func tearDown() async throws {
        StubProtocol.handler = nil
        UserDefaults.standard.set(savedMember, forKey: "server.memberID")
    }

    private func connected() async throws -> AppStore {
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        return store
    }

    // MARK: 错误码

    private func message(_ path: String) async -> String {
        let client = ServerModeTests.client()
        do {
            let r = try client.makeRequest(path, method: "GET", query: [], authenticated: true, body: nil, accept: "application/json", timeout: 5)
            let (data, response) = try await client.perform(r)
            try client.check(response, data: data, method: "GET", path: path)
            return "no error"
        } catch { return error.localizedDescription }
    }

    func testErrorsSayTheNumberTheyCarry() async {
        let limited = await message("limited")
        XCTAssertEqual(limited, "AI 请求太频繁，请 30 秒后再试")
        let short = await message("short")
        XCTAssertEqual(short, "要扣的比家里剩的多，现在只剩 2.5")
    }

    func testNewCodesHaveChineseMessages() {
        for code in ["restock_already_done", "item_not_found", "restock_not_found", "recipe_not_found", "category_required",
                     "item_status_readonly", "consume_exceeds_stock", "item_already_consumed", "cook_nothing_consumed",
                     "restock_item_invalid", "expiration_before_purchase", "opened_expiration_before_opened",
                     "duplicate_item", "rate_limited"] {
            let text = APIErrorText.text(code: code, status: 422, fallback: "")
            XCTAssertFalse(text.hasPrefix("请求失败"), "\(code) has no message")
        }
        XCTAssertEqual(APIErrorText.text(code: "restock_item_invalid", status: 422, fallback: "location"), "入库要填存放位置或归属人")
    }

    // MARK: 做饭

    func testNothingConsumedOffersToRecordTheCookWithoutDeducting() async throws {
        let store = try await connected()
        Self.cookReplies = [(409, #"{"code": "cook_nothing_consumed", "params": {}, "detail": "nothing"}"#)]
        store.cookToTheEnd(recipeIDs: [store.recipes[0].id], deductions: [.init(itemID: store.items[0].id, amount: 2)])
        await store.waitForPendingWrites()
        let banner = try XCTUnwrap(store.banner)
        XCTAssertEqual(banner.actionTitle, "记为做过")
        XCTAssertEqual((Self.sent.last?.body["consume_items"] as? [Any])?.count, 1)

        banner.retry?()
        await store.waitForPendingWrites()
        XCTAssertNil(store.banner)
        let resent = try XCTUnwrap(Self.sent.last)
        XCTAssertEqual(resent.path, "/api/recipes/359/cook")
        XCTAssertEqual((resent.body["consume_items"] as? [Any])?.count, 0, "recorded as cooked, nothing deducted")
    }

    func testIngredientsThatWereNotDeductedAreReported() async throws {
        let store = try await connected()
        Self.cookReplies = [(200, #"{"usage_history_id": 1, "message": "ok", "recipe_id": 359, "title": "x", "lines": [{"item_id": 7, "ingredient_name": "鸡蛋", "result": "insufficient", "consumed_quantity": 1, "requested": 3, "available": 1, "reason": null}]}"#)]
        store.cookToTheEnd(recipeIDs: [store.recipes[0].id], deductions: [.init(itemID: store.items[0].id, amount: 3)])
        await store.waitForPendingWrites()
        XCTAssertEqual(store.toast?.text, "做「西红柿炒鸡蛋」：鸡蛋（不够） 没扣成功")
        XCTAssertNil(store.banner)
    }
}
