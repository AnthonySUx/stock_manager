import XCTest
@testable import StockManager

/// 连服务器时，库存和购物清单的改动按差异写回服务器。记录每个写请求，检查发了什么。
@MainActor
final class ServerWriteTests: XCTestCase {

    struct Sent: Equatable {
        let method: String
        let path: String
        let body: String
        var key: String?
        var language: String?
    }
    nonisolated(unsafe) static var sent: [Sent] = []
    nonisolated(unsafe) static var failPaths: Set<String> = []

    nonisolated(unsafe) static var forced: [String: (Int, String)] = [:]
    nonisolated(unsafe) static var stockReads = 0
    nonisolated(unsafe) static var restockRows: String?
    nonisolated(unsafe) static var held: (() -> Void)?
    nonisolated(unsafe) static var serverQty = 6
    nonisolated(unsafe) static var serverUnit = "个"
    nonisolated(unsafe) static var inventoryQuery: String?
    nonisolated(unsafe) static var preferenceFields: String?

    private static let category = #"{"id": 9, "name": "蔬菜", "slug": "veg", "parent_id": 1, "recipe_usage": "always", "is_system": true, "sort_order": 0}"#

    private static func itemJSON(id: Int, name: String, qty: Double, unit: String = "个") -> String {
        #"{"id": \#(id), "name": "\#(name)", "category_id": 9, "category": \#(category), "owner": "", "owner_member_id": null, "purchase_date": "2026-11-29", "quantity_value": \#(qty), "quantity_unit": "\#(unit)", "location": "冰箱", "unopened_expiration_date": "infinite", "opened_expiration_date": null, "opened_date": null, "current_expiration_date": "infinite", "status": "active", "notes": null, "created_at": null, "updated_at": null}"#
    }

    private static func restockJSON(id: Int, name: String) -> String {
        #"{"id": \#(id), "name": "\#(name)", "category_id": null, "category": null, "quantity_value": 2, "quantity_unit": "个", "source_item_id": null, "status": "pending", "notes": null, "created_at": null, "done_at": null, "shopping_checked_at": null, "shopping_checked": false}"#
    }

    private static func memberJSON(id: Int, name: String, pin: Bool) -> String {
        ##"{"id": \##(id), "name": "\##(name)", "color": "#C0532E", "archived": false, "position": 0, "has_pin": \##(pin), "created_at": "2026-11-29T00:00:00", "updated_at": "2026-11-29T00:00:00", "archived_at": null}"##
    }

    private static let userRecipeJSON = #"{"id": 400, "source_type": "user", "source_name": "User", "source_url": null, "license_name": null, "title": "我的番茄炒蛋", "category": "meat_dish", "description": null, "difficulty": "简单", "servings": "2", "cook_time_minutes": 15, "is_user_created": true, "base_recipe_id": null, "is_favorite": false, "has_been_cooked": false, "ingredients": [], "steps": [], "equipment": [], "missing_equipment": [], "created_at": null}"#

    /// 读请求交给 ServerModeTests 的家庭；写请求记下来，按接口回一个合法的响应
    static func handler(_ req: URLRequest) -> (Int, String) {
        let method = req.httpMethod ?? "GET"
        let path = req.url!.path
        if method == "GET", path == "/api/items" {
            stockReads += 1
            inventoryQuery = req.url?.query
            if let fields = preferenceFields {
                let row = itemJSON(id: 7, name: "鸡蛋", qty: Double(serverQty))
                return (200, "[\(row.dropLast()),\(fields)}]")
            }
            if serverQty != 6 || serverUnit != "个" {
                return (200, "[" + itemJSON(id: 7, name: "鸡蛋", qty: Double(serverQty), unit: serverUnit) + "]")
            }
        }
        if method == "GET", path == "/api/restock", let restockRows { return (200, restockRows) }
        if method == "GET" { return ServerModeTests.household(req) }
        let body = String(data: Self.body(of: req), encoding: .utf8) ?? ""
        sent.append(Sent(method: method, path: path, body: body,
                         key: req.value(forHTTPHeaderField: "Idempotency-Key"),
                         language: req.value(forHTTPHeaderField: "Accept-Language")))
        if let value = forced[path] { return value }
        if failPaths.contains(path) { return (500, #"{"code": "internal_error", "params": {}, "detail": "boom"}"#) }
        switch (method, path) {
        case ("POST", "/api/items"): return (201, itemJSON(id: 50, name: "新买的", qty: 1))
        case ("POST", "/api/restock"): return (201, restockJSON(id: 60, name: "新加的"))
        case ("POST", let p) where p.hasSuffix("/consume"): return (200, itemJSON(id: 7, name: "鸡蛋", qty: 4))
        case ("POST", let p) where p.hasSuffix("/shopping-check") || p.hasSuffix("/shopping-uncheck"): return (200, restockJSON(id: 3, name: "番茄"))
        case ("PATCH", let p) where p.hasPrefix("/api/items/"): return (200, itemJSON(id: 7, name: "鸡蛋", qty: 6))
        case ("PATCH", let p) where p.hasPrefix("/api/restock/"): return (200, restockJSON(id: 3, name: "番茄"))
        case ("POST", let p) where p.hasSuffix("/cook"):
            return (200, #"{"usage_history_id": 1, "message": "Recipe marked as cooked", "recipe_id": 359, "title": "西红柿炒鸡蛋的做法", "lines": []}"#)
        case ("POST", "/api/recipes"), ("PATCH", "/api/recipes/400"): return (200, userRecipeJSON)
        case ("PATCH", "/api/settings"):
            return (200, #"{"expiration_reminder_days": "5", "default_locale": null, "default_timezone": "Asia/Tokyo", "kitchen_equipment": ["oven", "air_fryer"], "kitchen_equipment_configured": true}"#)
        case ("POST", "/api/members"): return (201, memberJSON(id: 3, name: "奶奶", pin: false))
        case ("PATCH", let p) where p.hasPrefix("/api/members/"): return (200, memberJSON(id: 1, name: "老妈", pin: true))
        case ("POST", let p) where p.hasSuffix("/archive"): return (200, memberJSON(id: 2, name: "林晓", pin: false))
        case ("PUT", let p) where p.hasSuffix("/pin"): return (200, memberJSON(id: 1, name: "妈妈", pin: true))
        case ("DELETE", let p) where p.hasSuffix("/pin"): return (200, memberJSON(id: 1, name: "妈妈", pin: false))
        case ("POST", "/api/categories"): return (201, #"{"id": 70, "name": "菌菇", "slug": "mushroom", "parent_id": 1, "recipe_usage": "always", "is_system": false, "sort_order": 0}"#)
        case ("PATCH", let p) where p.hasPrefix("/api/categories/"): return (200, category)
        default: return (200, #"{"message": "ok"}"#)
        }
    }

    private static func body(of req: URLRequest) -> Data {
        if let b = req.httpBody { return b }
        guard let stream = req.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        return data
    }

    private var store: AppStore!
    private var savedMember: Any?
    private var savedCookState: Any?

    override func setUp() async throws {
        savedCookState = UserDefaults.standard.object(forKey: AppStore.cookStateKey)
        UserDefaults.standard.removeObject(forKey: AppStore.cookStateKey)
        savedMember = UserDefaults.standard.object(forKey: "server.memberID")
        Self.sent = []
        Self.failPaths = []
        Self.serverQty = 6
        Self.serverUnit = "个"
        Self.restockRows = nil
        Self.preferenceFields = nil
        Self.inventoryQuery = nil
        Self.forced = [:]
        StubProtocol.handler = Self.handler
        UserDefaults.standard.set(1, forKey: "server.memberID")
        store = AppStore()
        try await store.connectServer(ServerModeTests.client())
    }

    override func tearDown() {
        StubProtocol.deferResponse = nil
        StubProtocol.requestFailure = nil
        Self.held?()
        Self.held = nil
        StubProtocol.handler = nil
        UserDefaults.standard.set(savedCookState, forKey: AppStore.cookStateKey)
        UserDefaults.standard.set(savedMember, forKey: "server.memberID")
        super.tearDown()
    }

    private var egg: InventoryItem { store.items.first { $0.name == "鸡蛋" }! }
    private var tomato: ShoppingItem { store.shopping.first { $0.name == "番茄" }! }

    private func writes() async -> [Sent] {
        await store.waitForPendingWrites()
        // 「正在用」只是提示，不是写库存，见 StockHoldTests
        return Self.sent.filter { !$0.path.hasPrefix("/api/stock-holds/") }
    }

    func testServerSaveFeedbackWaitsForQueueAndUsesLastSuccess() async {
        let id = egg.id
        store.commit("消耗", toast: "第一次完成") { self.store.consume(id, amount: 1) }
        XCTAssertEqual(store.toast?.text, "正在保存")
        let saving = store.toast?.id
        store.commit("消耗", toast: "第二次完成") { self.store.consume(id, amount: 1) }
        XCTAssertEqual(store.toast?.id, saving)
        await store.waitForPendingWrites()
        XCTAssertEqual(store.toast?.text, "第二次完成")
    }

    func testFailedSaveSuppressesSuccessIncludingLaterQueuedSuccess() async {
        Self.failPaths = ["/api/items/7/consume"]
        let id = egg.id
        store.commit("消耗") { self.store.consume(id, amount: 1) }
        store.commit("购物项") { self.store.shopping[0].note = "已写" }
        await store.waitForPendingWrites()
        XCTAssertNil(store.toast)
        XCTAssertNotNil(store.banner?.retry)
    }

    func testPendingUndoCanCancelSuccess() async throws {
        let id = egg.id
        store.commit("删除", toast: nil) { self.store.deleteItem(id) }
        XCTAssertEqual(store.toast?.text, "正在保存")
        try XCTUnwrap(store.toast?.action).run()
        await store.waitForPendingWrites()
        XCTAssertFalse(store.toast?.text.contains("已删除") == true)
        XCTAssertEqual(Self.sent.map(\.method), ["DELETE", "POST"])
    }

    func testRecoveredInventoryDraftKeepsCreateAndEditInput() async throws {
        Self.failPaths = ["/api/items", "/api/items/7"]
        for id in [nil, egg.id] {
            var draft = ItemDraft(item: egg)
            draft.note = "新备注"
            draft.quantity = "12.333"
            var errors: [ItemFormView.Field: String] = [:]
            XCTAssertTrue(draft.save(editingID: id, store: store, errors: &errors))
            await store.waitForPendingWrites()
            guard case let .recoverItem(target, recovered, _) = store.banner?.reedit else { return XCTFail() }
            XCTAssertEqual(target, id)
            XCTAssertEqual(recovered.note, draft.note)
            XCTAssertEqual(recovered.quantity, draft.quantity)
            XCTAssertNil(store.toast)
            XCTAssertNotNil(store.banner?.retry)
        }
    }

    func testRecoveredShoppingDraftKeepsCreateAndEditInput() async throws {
        Self.failPaths = ["/api/restock", "/api/restock/3"]
        for id in [nil, tomato.id] {
            let draft = ShoppingDraft(name: "贝贝南瓜", quantity: "3", unit: "个", note: "小的")
            XCTAssertTrue(ShoppingFormView.saveValidated(draft, name: draft.name, qty: 3, editingID: id,
                                                          serverPhotos: NotePhotoEdits(), store: store, persist: { _, old in old }))
            await store.waitForPendingWrites()
            guard case let .recoverShopping(target, restored, _, _) = store.banner?.reedit else { return XCTFail() }
            XCTAssertEqual(target, id)
            XCTAssertEqual(restored.name, draft.name)
            XCTAssertEqual(restored.note, draft.note)
            XCTAssertEqual(restored.unit, draft.unit)
            XCTAssertEqual(restored.quantity, draft.quantity)
            XCTAssertNil(store.toast)
        }
    }

    func testPhotoFailureAfterShoppingCreateReopensSavedRow() async {
        Self.failPaths = ["/api/restock/60/photos"]
        let draft = ShoppingDraft(name: "小葱", quantity: "1", unit: "把", note: "嫩的")
        var edits = NotePhotoEdits()
        edits.added = [UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }]
        XCTAssertTrue(ShoppingFormView.saveValidated(draft, name: draft.name, qty: 1, editingID: nil,
                                                      serverPhotos: edits, store: store, persist: { _, old in old }))
        await store.waitForPendingWrites()
        guard case let .recoverShopping(id, restored, photos, _) = store.banner?.reedit else { return XCTFail() }
        XCTAssertEqual(id, RemoteID.uuid(.restock, 60))
        XCTAssertEqual(restored.note, draft.note)
        XCTAssertEqual(photos.added.count, 1)
        XCTAssertNil(store.toast)
    }

    func testReviewRejectsAllChangesWhenOneSelectedQuantityIsInvalid() async {
        let row = petFood(withStock: true)
        store.markDone(row.id)
        let previous = store.items
        let planned = store.shopping
        let good = StockInSheet.reviewLine(store.shopping[0], store: store)
        var other = row
        other.id = UUID()
        var invalid = StockInSheet.reviewLine(other, store: store)
        invalid.planned = 5
        invalid.rest = .keep
        for text in ["", "错误", "0", "-1", "inf", "nan", "1000000000"] {
            invalid.qty = text
            XCTAssertFalse(StockInSheet.submit([good, invalid], store: store), text)
            XCTAssertEqual(store.items, previous)
            XCTAssertEqual(store.shopping, planned)
        }
        let sent = await writes()
        XCTAssertTrue(sent.isEmpty)
    }

    func testPulseListMatchesExpiredAndExpiringCounts() {
        let sample = egg
        store.items = [-2, 0, 40, 80].map { days in
            var value = sample
            value.id = UUID()
            value.expiry = .day(days)
            value.quantity = days == 40 ? 0 : 3
            return value
        }
        XCTAssertEqual(store.attentionStock.map(\.id), store.items.prefix(2).map(\.id))
        XCTAssertEqual(store.attentionStock.count, store.count(.expired) + store.count(.expiringSoon))
        store.items = []
        XCTAssertTrue(store.attentionStock.isEmpty)
    }

    func testPulseWidthsFitTinyAndSkewedDistributions() {
        for width: CGFloat in [0, 2, 16, 29, 303] {
            for counts in [[0, 0], [0, 1], [1, 2, 3, 4], [1, 1, 1, 999999]] {
                let sizes = pulseWidths(counts, available: width)
                XCTAssertEqual(sizes.count, counts.count)
                XCTAssertTrue(sizes.allSatisfy { $0 >= 0 })
                XCTAssertEqual(sizes.reduce(0, +), counts.max() == 0 ? 0 : width, accuracy: 0.0001)
                if width == 303 {
                    for (n, size) in zip(counts, sizes) where n > 0 { XCTAssertGreaterThanOrEqual(size, 6) }
                }
            }
        }
    }

    /// 只改了备注、保存失败，期间家人用掉 2 个：重新编辑再保存不能把数量写回 6
    func testReeditingFailedItemKeepsChangesMadeByOthers() async throws {
        Self.failPaths = ["/api/items/7"]
        let id = egg.id
        let opened = ItemDraft(item: egg)
        var draft = opened
        draft.note = "只改备注"
        var errors: [ItemFormView.Field: String] = [:]
        XCTAssertTrue(draft.save(editingID: id, original: opened, store: store, errors: &errors))
        Self.serverQty = 4
        await store.waitForPendingWrites()
        XCTAssertEqual(egg.quantity, 4)
        guard case let .recoverItem(target, recovered, original?) = store.banner?.reedit else { return XCTFail("no recovery") }
        let shown = recovered.rebased(from: original, onto: ItemDraft(item: egg))
        XCTAssertEqual(shown.quantity, "4")
        XCTAssertEqual(shown.note, "只改备注")

        Self.failPaths = []
        Self.sent = []
        XCTAssertTrue(recovered.save(editingID: target, original: original, store: store, errors: &errors))
        let sent = await writes()
        XCTAssertEqual(sent.map(\.body), [#"{"notes":"只改备注"}"#])
    }

    /// 自己改过的数量仍然写出去，按最新数量核对；数量和单位不拆开混用
    func testRebasedItemDraftKeepsEditedFieldsTogether() async throws {
        let opened = ItemDraft(item: egg)
        var draft = opened
        draft.quantity = "12"
        var current = opened
        current.quantity = "4"
        current.unit = "盒"
        current.location = "门口"
        current.hasExpiry = true
        current.expiry = .day(3)
        let merged = draft.rebased(from: opened, onto: current)
        XCTAssertEqual(merged.quantity, "12")
        XCTAssertEqual(merged.unit, opened.unit)
        XCTAssertEqual(merged.location, "门口")
        XCTAssertTrue(merged.hasExpiry)
        XCTAssertEqual(merged.expiry, .day(3))

        Self.serverQty = 4
        await store.refreshFromServer()
        var errors: [ItemFormView.Field: String] = [:]
        XCTAssertTrue(draft.save(editingID: egg.id, original: opened, store: store, errors: &errors))
        let sent = await writes()
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(sent[0].body.contains(#""expected_quantity_value":4"#))
        XCTAssertTrue(sent[0].body.contains(#""quantity_value":12"#))
    }

    func testItemEditorSendsUnitExpectationsForQuantityAndUnitChanges() async throws {
        let stock = egg
        let original = ItemDraft(item: stock)
        let cases: [(quantity: String?, unit: String?, note: String?)] = [
            ("2", nil, nil), (nil, "kg", nil), ("2", "kg", nil), (nil, nil, "note"),
        ]
        for change in cases {
            Self.sent = []
            store.items = [stock]
            var draft = original
            if let quantity = change.quantity { draft.quantity = quantity }
            if let unit = change.unit { draft.unit = unit }
            if let note = change.note { draft.note = note }
            var errors: [ItemFormView.Field: String] = [:]
            XCTAssertTrue(draft.save(editingID: stock.id, original: original, store: store, errors: &errors))

            let sent = await writes()
            XCTAssertEqual(sent.map { "\($0.method) \($0.path)" }, ["PATCH /api/items/7"])
            let body = try payload(XCTUnwrap(sent.first))
            XCTAssertEqual(body["quantity_value"] as? Double, change.quantity.flatMap(Double.init))
            XCTAssertEqual(body["expected_quantity_value"] as? Double, change.quantity == nil ? nil : stock.quantity)
            XCTAssertEqual(body["quantity_unit"] as? String, change.unit)
            XCTAssertEqual(body["expected_quantity_unit"] as? String,
                           change.quantity == nil && change.unit == nil ? nil : "个")
            XCTAssertEqual(body["notes"] as? String, change.note)
        }
    }

    func testItemDraftClearsEditedAmountAfterAUnitRefresh() {
        var original = ItemDraft(item: egg)
        var draft = original
        draft.quantity = "2"
        draft.note = "keep this"
        var current = original
        current.quantity = "4"
        XCTAssertFalse(draft.clearAmountIfUnitChanged(from: current, original: &original))
        XCTAssertEqual(draft.quantity, "2")

        current.unit = "g"
        XCTAssertTrue(draft.clearAmountIfUnitChanged(from: current, original: &original))
        XCTAssertEqual(draft.quantity, "")
        XCTAssertEqual(draft.unit, "g")
        XCTAssertEqual(draft.note, "keep this")
        XCTAssertEqual(original.unit, "g")
    }

    func testUnitOnlyEditConflictRefreshesAndOffersReedit() async throws {
        let id = egg.id
        let original = ItemDraft(item: egg)
        var draft = original
        draft.unit = "kg"
        Self.serverUnit = "g"
        Self.forced["/api/items/7"] =
            (409, #"{"code":"item_quantity_changed","params":{"quantity":6,"unit":"g"}}"#)
        var errors: [ItemFormView.Field: String] = [:]
        XCTAssertTrue(draft.save(editingID: id, original: original, store: store, errors: &errors))
        let sent = await writes()
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(egg.quantity, 6)
        XCTAssertEqual(egg.unit, "g")
        let banner = try XCTUnwrap(store.banner)
        XCTAssertTrue(banner.message.contains("「鸡蛋」现在是 6 g，这次修改未完成"))
        XCTAssertNil(banner.retry)
        guard case .recoverItem(let target, _, _) = banner.reedit else { return XCTFail("no reedit") }
        XCTAssertEqual(target, id)
    }

    func testReeditingFailedShoppingRowKeepsChangesMadeByOthers() async throws {
        Self.failPaths = ["/api/restock/3"]
        let opened = ShoppingDraft(item: tomato)
        var draft = opened
        draft.note = "要熟的"
        func save(_ draft: ShoppingDraft, _ id: UUID?, _ original: ShoppingDraft?) -> Bool {
            ShoppingFormView.saveValidated(draft, name: draft.name, qty: parseNumber(draft.quantity), editingID: id, original: original,
                                           serverPhotos: NotePhotoEdits(), store: store, persist: { _, old in old })
        }
        XCTAssertTrue(save(draft, tomato.id, opened))
        await store.waitForPendingWrites()
        guard case let .recoverShopping(target, recovered, _, original?) = store.banner?.reedit else { return XCTFail("no recovery") }
        // 家人把数量改成 5（相当于刷新后的样子）
        let i = try XCTUnwrap(store.shopping.firstIndex { $0.id == target })
        store.shopping[i].quantity = 5
        let shown = recovered.rebased(from: original, onto: ShoppingDraft(item: store.shopping[i]))
        XCTAssertEqual(shown.quantity, "5")
        XCTAssertEqual(shown.note, "要熟的")

        Self.failPaths = []
        Self.sent = []
        XCTAssertTrue(save(recovered, target, original))
        let sent = await writes()
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(sent[0].body.contains("要熟的"))
        XCTAssertFalse(sent[0].body.contains("quantity"))
        XCTAssertEqual(store.shoppingItem(try XCTUnwrap(target))?.quantity, 5)
    }

    // MARK: 库存

    private func configuredEgg() -> InventoryItem {
        var value = egg
        value.spec = "六个装"
        value.dailyUsage = 1.125
        value.thresholdDays = 2
        value.restockQty = 12.345
        value.planPriority = true
        return value
    }

    private func assertConfigured(_ item: InventoryItem) {
        XCTAssertEqual(item.spec, "六个装")
        XCTAssertEqual(item.dailyUsage, 1.125)
        XCTAssertEqual(item.thresholdDays, 2)
        XCTAssertEqual(item.restockQty, 12.345)
        XCTAssertTrue(item.planPriority)
    }

    func testPreferencesOnCreateAndCombinedQuantityPatch() async throws {
        let originalID = egg.id
        var draft = ItemDraft(item: configuredEgg())
        var errors: [ItemFormView.Field: String] = [:]
        XCTAssertTrue(draft.save(editingID: nil, store: store, errors: &errors))
        draft.quantity = "4"
        XCTAssertTrue(draft.save(editingID: originalID, store: store, errors: &errors))
        let sent = await writes()
        XCTAssertEqual(sent.map { "\($0.method) \($0.path)" }, ["POST /api/items", "PATCH /api/items/7"])
        for request in sent {
            let body = try payload(request)
            XCTAssertEqual(body["label"] as? String, "六个装")
            XCTAssertEqual(body["daily_usage"] as? Double, 1.125)
            XCTAssertEqual(body["low_stock_days"] as? Int, 2)
            XCTAssertEqual(body["restock_quantity"] as? Double, 12.345)
            XCTAssertEqual(body["plan_priority"] as? Bool, true)
            if request.method == "PATCH" {
                XCTAssertEqual(body["quantity_value"] as? Int, 4)
                XCTAssertEqual(body["expected_quantity_value"] as? Int, 6)
            }
        }
    }

    func testSinglePreferencePatchesAndExplicitClears() async throws {
        let original = egg
        var state = original
        func edit(_ key: String, _ change: (inout InventoryItem) -> Void) {
            change(&state)
            let snapshot = state
            store.commit(key) { self.store.updateItem(snapshot) }
        }
        edit("修改库存") { $0.spec = "鲜蛋" }
        edit("修改库存") { $0.dailyUsage = 0 }
        edit("修改库存") { $0.thresholdDays = 0 }
        edit("修改库存") { $0.restockQty = 0.001 }
        edit("购物计划优先") { $0.planPriority = true }
        store.commit("修改库存") { self.store.updateItem(original) }
        let requests = await writes()
        let fields = ["label", "daily_usage", "low_stock_days", "restock_quantity", "plan_priority"]
        XCTAssertEqual(requests.count, 6)
        guard requests.count == 6 else { return }
        for (request, field) in zip(requests, fields) {
            XCTAssertEqual(request.method, "PATCH")
            XCTAssertEqual(request.path, "/api/items/7")
            XCTAssertEqual(Array(try payload(request).keys), [field])
        }
        XCTAssertEqual(try payload(requests[1])["daily_usage"] as? Double, 0)
        XCTAssertEqual(try payload(requests[2])["low_stock_days"] as? Int, 0)
        XCTAssertEqual(try payload(requests[3])["restock_quantity"] as? Double, 0.001)
        XCTAssertEqual(try payload(requests[4])["plan_priority"] as? Bool, true)
        let cleared = try payload(requests[5])
        XCTAssertEqual(Set(cleared.keys), Set(fields))
        for field in fields.dropLast() { XCTAssertTrue(cleared[field] is NSNull) }
        XCTAssertEqual(cleared["plan_priority"] as? Bool, false)
    }

    func testPreferenceRefreshReconnectAndShoppingSuggestions() async throws {
        Self.preferenceFields = #""label":"六个装","daily_usage":1.125,"low_stock_days":2,"restock_quantity":12.345,"plan_priority":true"#
        store.nextShoppingDate = .day(1)
        store.shoppingIntervalDays = 7
        await store.refreshFromServer()
        assertConfigured(egg)
        let suggestion = try XCTUnwrap(store.restockSuggestion(for: egg))
        XCTAssertTrue(suggestion.planDriven)
        XCTAssertEqual(suggestion.qty, 12.345)
        store.clearServerSession()
        try await store.connectServer(ServerModeTests.client())
        assertConfigured(egg)
        XCTAssertEqual(store.restockSuggestion(for: egg)?.reason, suggestion.reason)
        Self.serverQty = 2
        await store.refreshFromServer()
        let urgent = try XCTUnwrap(store.restockSuggestion(for: egg))
        XCTAssertFalse(urgent.planDriven)
        XCTAssertEqual(urgent.qty, 12.345)
    }

    func testAbsentPreferenceFieldsPreserveLocalValuesButNullClearsThem() async {
        store.items = [configuredEgg()]
        await store.refreshFromServer()
        assertConfigured(egg)
        Self.preferenceFields = #""label":null,"daily_usage":null,"low_stock_days":null,"restock_quantity":null,"plan_priority":false"#
        await store.refreshFromServer()
        XCTAssertEqual(egg.spec, "")
        XCTAssertNil(egg.dailyUsage)
        XCTAssertNil(egg.thresholdDays)
        XCTAssertNil(egg.restockQty)
        XCTAssertFalse(egg.planPriority)
    }

    func testCurrentStockQueryFiltersOnlyOnReload() async throws {
        XCTAssertEqual(Self.inventoryQuery, "in_stock=true")
        XCTAssertFalse(store.items.contains { $0.name == "用完的牛奶" })
        let id = egg.id
        store.commit("消耗") { self.store.consume(id, amount: 6) }
        await store.waitForPendingWrites()
        var depleted = try XCTUnwrap(store.item(id))
        XCTAssertEqual(depleted.quantity, 0)
        depleted.quantity = 2
        store.commit("修改库存") { self.store.updateItem(depleted) }
        let requests = await writes()
        let patch = try payload(XCTUnwrap(requests.last))
        XCTAssertEqual(patch["expected_quantity_value"] as? Double, 0)
        XCTAssertEqual(patch["quantity_value"] as? Double, 2)
    }

    func testConsumingSendsConsumeWithOriginalUnit() async throws {
        let id = egg.id
        XCTAssertTrue(store.commit("消耗") { self.store.consume(id, amount: 2) })
        let w = await writes()
        XCTAssertEqual(w.map(\.path), ["/api/items/7/consume"])
        let body = try payload(XCTUnwrap(w.first))
        XCTAssertEqual(body["quantity"] as? Double, 2)
        XCTAssertEqual(body["expected_quantity_unit"] as? String, "个")
        XCTAssertNil(body["expected_quantity_value"])
    }

    func testConsumeUnitConflictRefreshesStockWithoutRetry() async throws {
        let id = egg.id
        let reads = Self.stockReads
        Self.serverQty = 2
        Self.serverUnit = "g"
        Self.forced["/api/items/7/consume"] =
            (409, #"{"code":"item_quantity_changed","params":{"quantity":2,"unit":"g"}}"#)
        XCTAssertTrue(store.commit("消耗") { self.store.consume(id, amount: 1) })

        let requests = await writes()
        XCTAssertEqual(requests.map(\.path), ["/api/items/7/consume"])
        XCTAssertEqual(Self.stockReads, reads + 1)
        XCTAssertEqual(egg.quantity, 2)
        XCTAssertEqual(egg.unit, "g")
        let banner = try XCTUnwrap(store.banner)
        XCTAssertTrue(banner.message.contains("鸡蛋"))
        XCTAssertTrue(banner.message.contains("2 g"))
        XCTAssertTrue(banner.message.contains("这次消耗没有保存"))
        XCTAssertNil(banner.retry)
    }

    func testConsumeDraftClearsOnlyWhenTheUnitChanges() {
        var draft = ConsumeDraft()
        XCTAssertFalse(draft.observeUnit("kg"))
        draft.amount = "0.5"
        XCTAssertFalse(draft.observeUnit("kg"))
        XCTAssertEqual(draft.amount, "0.5")

        XCTAssertTrue(draft.observeUnit("g"))
        XCTAssertNil(parseNumber(draft.amount))
        draft.amount = "2"
        XCTAssertFalse(draft.observeUnit("g"))
        XCTAssertEqual(parseNumber(draft.amount), 2)
    }

    private func saveConsumptionWithRestock() -> InventoryItem {
        var stock = egg
        stock.restockQty = 2.5
        store.items = [stock]
        XCTAssertTrue(store.saveConsumption(stock, amount: stock.quantity, addToList: true))
        return stock
    }

    func testRestockWaitsForConsumptionAndKeepsItsServerID() async throws {
        StubProtocol.deferResponse = { request, finish in
            guard request.url?.path == "/api/items/7/consume" else { return false }
            Self.held = finish
            StubProtocol.deferResponse = nil
            return true
        }
        let stock = saveConsumptionWithRestock()
        let local = try XCTUnwrap(store.pendingShopping(named: stock.name))
        for _ in 0..<200 where Self.held == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(Self.sent.map(\.path), ["/api/items/7/consume"])
        let finish = try XCTUnwrap(Self.held)
        Self.held = nil
        finish()

        let sent = await writes()
        XCTAssertEqual(sent.map(\.path), ["/api/items/7/consume", "/api/restock"])
        let consume = try payload(XCTUnwrap(sent.first))
        let restock = try payload(XCTUnwrap(sent.last))
        XCTAssertEqual(consume["quantity"] as? Double, 6)
        XCTAssertEqual(consume["add_to_restock"] as? Bool, false)
        XCTAssertEqual(restock["quantity_value"] as? Double, 2.5)
        XCTAssertEqual(restock["quantity_unit"] as? String, "个")
        XCTAssertEqual(restock["source_item_id"] as? Int, 7)
        XCTAssertEqual(store.createdIDs[local.id], 60)

        let index = try XCTUnwrap(store.shopping.firstIndex { $0.id == local.id })
        XCTAssertTrue(store.commit("购物项") { self.store.shopping[index].note = "change" })
        let edited = await writes()
        XCTAssertEqual(edited.last?.path, "/api/restock/60")
    }

    func testRejectedConsumptionRemovesProvisionalRestockAndSendsNoCreate() async throws {
        let failures = [
            (409, #"{"code":"item_quantity_changed","params":{"quantity":2,"unit":"g"}}"#),
            (422, #"{"code":"consume_exceeds_stock","params":{"available":2}}"#),
            (404, #"{"code":"item_not_found"}"#),
        ]
        for (status, response) in failures {
            Self.sent = []
            Self.forced["/api/items/7/consume"] = (status, response)
            let stock = saveConsumptionWithRestock()
            XCTAssertNotNil(store.pendingShopping(named: stock.name))
            let sent = await writes()
            XCTAssertEqual(sent.map(\.path), ["/api/items/7/consume"])
            XCTAssertNil(store.pendingShopping(named: stock.name))
            if status == 409 {
                let banner = try XCTUnwrap(store.banner)
                XCTAssertTrue(banner.message.contains("2 g，这次消耗没有保存"))
                XCTAssertNil(banner.retry)
            }
        }
    }

    func testOfflineCompanionRetryReusesTheConsumeKeyAndCreatesRestockAfterSuccess() async throws {
        let consumePath = "/api/items/7/consume"
        StubProtocol.requestFailure = { request in
            guard request.url?.path == consumePath else { return nil }
            _ = Self.handler(request)
            return URLError(.notConnectedToInternet)
        }
        let stock = saveConsumptionWithRestock()
        await store.waitForPendingWrites()
        XCTAssertEqual(Self.sent.map(\.path), [consumePath])
        XCTAssertNil(store.pendingShopping(named: stock.name))
        XCTAssertEqual(egg.quantity, stock.quantity)
        StubProtocol.requestFailure = nil
        StubProtocol.handler = { request in
            let response = Self.handler(request)
            if request.httpMethod == "POST", request.url?.path == consumePath { Self.serverQty = 0 }
            if request.httpMethod == "POST", request.url?.path == "/api/restock" {
                Self.restockRows = "[" + Self.restockJSON(id: 60, name: stock.name) + "]"
            }
            return response
        }
        try XCTUnwrap(store.banner?.retry)()

        let sent = await writes()
        XCTAssertEqual(sent.map(\.path), [consumePath, consumePath, "/api/restock"])
        guard sent.count == 3 else { return }
        XCTAssertNotNil(sent[0].key)
        XCTAssertEqual(sent[0], sent[1])
        XCTAssertNotNil(sent[2].key)
        XCTAssertNotEqual(sent[1].key, sent[2].key)
        XCTAssertEqual(egg.quantity, 0)
        XCTAssertEqual(store.pendingShoppingMatches(stock.name).count, 1)
    }

    func testRestockRetryDoesNotRepeatEitherWriteAfterTheCreateReplyIsLost() async throws {
        let consumePath = "/api/items/7/consume"
        var consumedKeys = Set<String>()
        var restockKeys = Set<String>()
        StubProtocol.handler = { request in
            let response = Self.handler(request)
            guard request.httpMethod == "POST",
                  let key = request.value(forHTTPHeaderField: "Idempotency-Key") else { return response }
            switch request.url?.path {
            case consumePath:
                if consumedKeys.insert(key).inserted {
                    Self.serverQty = 0
                } else {
                    return (409, #"{"code":"request_already_applied"}"#)
                }
            case "/api/restock":
                if restockKeys.insert(key).inserted {
                    Self.restockRows = "[" + Self.restockJSON(id: 60, name: "鸡蛋") + "]"
                    return (500, #"{"code":"internal_error"}"#)
                }
            default:
                break
            }
            return response
        }
        let stock = saveConsumptionWithRestock()
        await store.waitForPendingWrites()
        XCTAssertEqual(Self.sent.map(\.path), [consumePath, "/api/restock"])
        XCTAssertEqual(egg.quantity, 0)
        try XCTUnwrap(store.banner?.retry)()

        let sent = await writes()
        XCTAssertEqual(sent.map(\.path), [consumePath, "/api/restock", consumePath, "/api/restock"])
        guard sent.count == 4 else { return }
        XCTAssertEqual(sent[0], sent[2])
        XCTAssertEqual(sent[1], sent[3])
        XCTAssertNotEqual(sent[0].key, sent[1].key)
        XCTAssertEqual(consumedKeys.count, 1)
        XCTAssertEqual(restockKeys.count, 1)
        XCTAssertEqual(store.pendingShoppingMatches(stock.name).count, 1)
        XCTAssertEqual(egg.quantity, 0)
        XCTAssertNil(store.banner)
    }

    func testAlreadyAppliedConsumptionStillCreatesItsCompanionRestock() async {
        Self.forced["/api/items/7/consume"] = (409, #"{"code":"request_already_applied"}"#)
        _ = saveConsumptionWithRestock()
        let sent = await writes()
        XCTAssertEqual(sent.map(\.path), ["/api/items/7/consume", "/api/restock"])
    }

    func testConsumptionDoesNotCreateAnotherPendingRestockWithTheSameName() async {
        let stock = egg
        var existing = tomato
        existing.name = stock.name
        store.shopping = [existing]
        _ = saveConsumptionWithRestock()
        let sent = await writes()
        XCTAssertEqual(sent.map(\.path), ["/api/items/7/consume"])
        XCTAssertEqual(store.pendingShoppingMatches(stock.name).map(\.id), [existing.id])
    }

    func testLocalConsumptionStillAddsRestockWithTheConfiguredQuantity() {
        let local = AppStore()
        var stock = egg
        stock.restockQty = 2.5
        local.items = [stock]
        local.shopping = []
        XCTAssertFalse(local.isServerMode)
        XCTAssertTrue(local.saveConsumption(stock, amount: stock.quantity, addToList: true))
        XCTAssertEqual(local.item(stock.id)?.quantity, 0)
        XCTAssertEqual(local.pendingShopping(named: stock.name)?.quantity, 2.5)
        XCTAssertEqual(local.pendingShopping(named: stock.name)?.unit, stock.unit)
    }

    func testEditingLocationOmitsUnchangedOwner() async {
        var e = egg
        e.location = "冰箱冷冻"
        store.commit("修改库存") { self.store.updateItem(e) }
        let w = await writes()
        XCTAssertEqual(w.map(\.method), ["PATCH"])
        XCTAssertEqual(w[0].path, "/api/items/7")
        XCTAssertTrue(w[0].body.contains("\"location\":\"冰箱冷冻\""), w[0].body)
        XCTAssertFalse(w[0].body.contains("\"owner_member_id\""), w[0].body)
    }

    func testAddingThenEditingUsesTheNewServerID() async {
        let veg = store.categories.first!.subs.first!.id
        let new = InventoryItem(name: "新买的", quantity: 1, unit: "个", subcategoryID: veg, location: "冰箱", createdBy: store.meID)
        store.commit("添加库存") { self.store.addItem(new) }
        var edited = new
        edited.quantity = 3
        edited.unit = "袋"
        store.commit("修改库存") { self.store.updateItem(edited) }
        let w = await writes()
        XCTAssertEqual(w.map { "\($0.method) \($0.path)" }, ["POST /api/items", "PATCH /api/items/50"])
        XCTAssertTrue(w[0].body.contains("\"category_id\":9"), w[0].body)
        XCTAssertEqual(store.createdIDs[new.id], 50)
    }

    func testDeletingAndDiscarding() async {
        let id = egg.id
        store.commit("扔掉 鸡蛋") { self.store.discardExpired(id) }
        let w = await writes()
        XCTAssertEqual(w.map { "\($0.method) \($0.path)" }, ["DELETE /api/items/7"])
    }

    // MARK: 购物清单

    func testCheckingAndUncheckingAShoppingItem() async {
        let id = tomato.id
        store.markBought(id)
        store.commit("移回待买") { self.store.markDone(id, done: false) }
        let w = await writes()
        XCTAssertEqual(w.map(\.path), ["/api/restock/3/shopping-check", "/api/restock/3/shopping-uncheck"])
    }

    func testAddingAShoppingItem() async {
        store.addToShopping(name: "小葱", qty: 1, unit: "把", source: .manual)
        let w = await writes()
        XCTAssertEqual(w.map { "\($0.method) \($0.path)" }, ["POST /api/restock"])
        XCTAssertTrue(w[0].body.contains("\"name\":\"小葱\""), w[0].body)
    }

    func testShoppingWritesSendUnitSourceAndChangingTheUnitResetsIt() async throws {
        XCTAssertTrue(store.addToShopping(name: "にんにく", qty: 2, unit: "片", source: .recipeGap("炒め物"),
                                          silent: true, sourceName: "大蒜", unitSource: .localized))
        let createdWrites = await writes()
        let created = try XCTUnwrap(createdWrites.first)
        XCTAssertEqual(created.method, "POST")
        XCTAssertTrue(created.body.contains(#""unit_source":"localized""#), created.body)
        XCTAssertTrue(created.body.contains(#""quantity_unit":"片""#), created.body)
        let id = try XCTUnwrap(store.shopping.firstIndex { $0.name == "にんにく" })

        XCTAssertTrue(store.commit("购物项") { self.store.shopping[id].quantity = 3 })
        let preservedWrites = await writes()
        let preserved = try XCTUnwrap(preservedWrites.last)
        XCTAssertEqual(preserved.method, "PATCH")
        XCTAssertFalse(preserved.body.contains("unit_source"), preserved.body)

        XCTAssertTrue(store.commit("购物项") { self.store.shopping[id].setUnit("杯") })
        let changedWrites = await writes()
        let changed = try XCTUnwrap(changedWrites.last)
        XCTAssertEqual(changed.method, "PATCH")
        XCTAssertTrue(changed.body.contains(#""quantity_unit":"杯""#), changed.body)
        XCTAssertTrue(changed.body.contains(#""unit_source":"stored""#), changed.body)

        XCTAssertTrue(store.commit("购物项") { self.store.shopping[id].setUnit("") })
        let clearedWrites = await writes()
        let cleared = try XCTUnwrap(clearedWrites.last)
        XCTAssertTrue(cleared.body.contains(#""quantity_unit":null"#), cleared.body)
        XCTAssertFalse(cleared.body.contains("unit_source"), cleared.body)
    }

    private func payload(_ sent: Sent) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(sent.body.utf8)) as? [String: Any])
    }

    func testStockInNeverMergesServerBatches() async throws {
        for expiry in [Date.day(8), Date.day(2), nil] {
            let id = await boughtTomato()
            var old = egg
            old.name = tomato.name
            old.expiry = .day(2)
            store.items = [old]
            store.commit("入库") {
                _ = self.store.stockIn([.init(shoppingID: id, name: old.name, qty: 2, unit: "个",
                                               location: "冰箱", expiry: expiry, mergeTargetID: old.id)], reviewed: true)
            }
            XCTAssertEqual(store.item(old.id), old)
            XCTAssertEqual(store.items.first { $0.id != old.id }?.quantity, 2)
            let requests = await writes()
            XCTAssertEqual(requests.map { "\($0.method) \($0.path)" }, ["POST /api/restock/3/done"])
            let body = try payload(XCTUnwrap(requests.first))
            XCTAssertEqual(body["unopened_expiration_date"] as? String, APIDate.string(expiry))
            XCTAssertEqual(body["purchased_quantity"] as? Int, 2)
        }
    }

    func testSameNameStockInKeepsRowIdentity() async throws {
        let id = await boughtTomato()
        var second = tomato
        second.id = RemoteID.uuid(.restock, 4)
        var source = egg
        source.id = RemoteID.uuid(.item, 8)
        source.subcategoryID = RemoteID.uuid(.category, 10)
        store.items.append(source)
        second.linkedItemID = source.id
        store.shopping = [tomato, second]
        store.shopping[0].linkedItemID = egg.id
        store.commit("入库") {
            _ = self.store.stockIn([
                .init(shoppingID: id, name: "番茄", qty: 1, unit: "个", location: "A", expiry: nil, mergeTargetID: nil),
                .init(shoppingID: second.id, name: "番茄", qty: 1.5, unit: "个", location: "B", expiry: .day(4), mergeTargetID: nil),
            ], reviewed: true)
            self.store.settleShortfall(id, keepRest: true, shortfall: 1)
            self.store.settleShortfall(second.id, keepRest: false, shortfall: 0.5)
        }
        let requests = await writes()
        XCTAssertEqual(requests.map { "\($0.method) \($0.path)" }, ["POST /api/restock/3/done", "POST /api/restock/4/done"])
        for (i, req) in requests.prefix(2).enumerated() {
            let json = try payload(req)
            XCTAssertEqual(json["category_id"] as? Int, 9 + i)
            XCTAssertEqual(json["purchased_quantity"] as? Double, i == 0 ? 1 : 1.5)
            XCTAssertEqual(json["location"] as? String, i == 0 ? "A" : "B")
            XCTAssertEqual(json["remaining_action"] as? String, i == 0 ? "keep" : "drop")
            XCTAssertEqual(json["unopened_expiration_date"] as? String, i == 0 ? "infinite" : APIDate.string(.day(4)))
        }
    }

    func testFormSavesAcrossLanguages() async throws {
        let previous = AppLanguage.current
        let previousOverride = AppLanguage.testOverride
        defer {
            AppLanguage.testOverride = previousOverride
            AppLanguage.apply(previous)
        }
        for language in [AppLanguage.chinese, .english, .japanese] {
            AppLanguage.testOverride = language
            AppLanguage.apply(language)
            Self.sent = []
            var draft = ItemDraft(item: egg)
            var errors: [ItemFormView.Field: String] = [:]
            draft.name = "New"
            XCTAssertTrue(draft.save(editingID: nil, store: store, errors: &errors))
            let id = try XCTUnwrap(store.items.last?.id)
            draft.note = "Edited"
            XCTAssertTrue(draft.save(editingID: id, store: store, errors: &errors))
            let requests = await writes()
            XCTAssertEqual(requests.map { "\($0.method) \($0.path)" }, ["POST /api/items", "PATCH /api/items/50"])
            if requests.count == 2 {
                XCTAssertEqual(try payload(requests[0])["name"] as? String, "New")
                XCTAssertEqual(try payload(requests[1])["notes"] as? String, "Edited")
            }
        }
    }

    func testDraftPreservesStockPrecision() {
        let large = parseNumber("12345678901234567890")!
        XCTAssertGreaterThan(large, maxStockQuantity)
        XCTAssertFalse(fmt(large).isEmpty)
        for amount in [0.001, 0.049, 0.125, 1.25, 0.333, 999999999.999] {
            var value = egg
            value.quantity = amount
            XCTAssertEqual(parseNumber(ItemDraft(item: value).quantity), amount)
        }
    }

    func testOnlyChangedFieldsAndStockZero() async throws {
        let id = egg.id
        var draft = ItemDraft(item: egg)
        var errors: [ItemFormView.Field: String] = [:]
        XCTAssertTrue(draft.save(editingID: id, store: store, errors: &errors))
        draft.note = "A"
        XCTAssertTrue(draft.save(editingID: id, store: store, errors: &errors))
        draft.note = ""
        let old = egg.quantity
        draft.quantity = "0"
        XCTAssertTrue(draft.save(editingID: id, store: store, errors: &errors))
        let requests = await writes()
        XCTAssertEqual(requests.map { "\($0.method) \($0.path)" }, [
            "PATCH /api/items/7", "PATCH /api/items/7", "POST /api/items/7/consume",
        ])
        guard requests.count == 3 else { return }
        XCTAssertEqual(try payload(requests[0]) as? [String: String], ["notes": "A"])
        let clear = try payload(requests[1])
        XCTAssertEqual(Array(clear.keys), ["notes"])
        XCTAssertTrue(clear["notes"] is NSNull)
        XCTAssertEqual(try payload(requests[2])["quantity"] as? Double, old)
        XCTAssertEqual(try payload(requests[2])["expected_quantity_value"] as? Double, old)
        XCTAssertEqual(try payload(requests[2])["expected_quantity_unit"] as? String, "个")
    }

    func testClearingStockAfterEditingUnitUsesTheEditedUnit() async throws {
        let id = egg.id
        var draft = ItemDraft(item: egg)
        draft.unit = "kg"
        draft.quantity = "0"
        var errors: [ItemFormView.Field: String] = [:]
        XCTAssertTrue(draft.save(editingID: id, store: store, errors: &errors))

        let requests = await writes()
        XCTAssertEqual(requests.map { "\($0.method) \($0.path)" }, ["PATCH /api/items/7", "POST /api/items/7/consume"])
        XCTAssertEqual(try payload(XCTUnwrap(requests.first))["quantity_unit"] as? String, "kg")
        XCTAssertEqual(try payload(XCTUnwrap(requests.first))["expected_quantity_unit"] as? String, "个")
        let deduction = try payload(XCTUnwrap(requests.last))
        XCTAssertEqual(deduction["expected_quantity_unit"] as? String, "kg")
        XCTAssertEqual(deduction["expected_quantity_value"] as? Double, 6)
        XCTAssertEqual(deduction["quantity"] as? Double, 6)
    }

    func testClearingStockAmountConflictRefreshesAndOffersReeditWithoutRetry() async throws {
        let id = egg.id
        let original = ItemDraft(item: egg)
        var draft = original
        draft.quantity = "0"
        let reads = Self.stockReads
        Self.serverQty = 8
        Self.forced["/api/items/7/consume"] =
            (409, #"{"code":"item_quantity_changed","params":{"quantity":8,"unit":"个"}}"#)

        var errors: [ItemFormView.Field: String] = [:]
        XCTAssertTrue(draft.save(editingID: id, original: original, store: store, errors: &errors))
        let requests = await writes()
        XCTAssertEqual(requests.map(\.path), ["/api/items/7/consume"])
        XCTAssertEqual(Self.stockReads, reads + 1)
        XCTAssertEqual(egg.quantity, 8)
        let banner = try XCTUnwrap(store.banner)
        XCTAssertTrue(banner.message.contains("「鸡蛋」的数量已被改成 8 个，未能清空"))
        XCTAssertNil(banner.retry)
        guard case .recoverItem(let target, _, _) = banner.reedit else { return XCTFail("no reedit") }
        XCTAssertEqual(target, id)
    }

    func testShoppingClearsAreExplicit() async throws {
        let i = try XCTUnwrap(store.shopping.firstIndex { $0.id == tomato.id })
        store.commit("购物项") { self.store.shopping[i].note = "A" }
        store.commit("购物项") { self.store.shopping[i].note = "" }
        store.commit("购物项") { self.store.shopping[i].quantity = nil }
        let requests = await writes()
        XCTAssertEqual(requests.map { "\($0.method) \($0.path)" }, Array(repeating: "PATCH /api/restock/3", count: 3))
        guard requests.count == 3 else { return }
        XCTAssertEqual(try payload(requests[0]) as? [String: String], ["notes": "A"])
        for (i, key) in ["notes", "quantity_value"].enumerated() {
            let json = try payload(requests[i + 1])
            if key == "quantity_value" {
                XCTAssertEqual(json["expected_quantity_value"] as? Int, 2)
                XCTAssertEqual(json.count, 2)
            } else { XCTAssertEqual(Array(json.keys), [key]) }
            XCTAssertTrue(json[key] is NSNull)
        }
    }

    func testStockInSavesMissingUnitFirst() async throws {
        let id = await boughtTomato()
        store.shopping = [tomato]
        store.shopping[0].setUnit("")
        store.commit("入库") {
            _ = self.store.stockIn([.init(shoppingID: id, name: "番茄", qty: 2, unit: "kg",
                                           location: "A", expiry: nil)], reviewed: true)
        }
        let requests = await writes()
        XCTAssertEqual(requests.map { "\($0.method) \($0.path)" }, ["PATCH /api/restock/3", "POST /api/restock/3/done"])
        let patch = try payload(XCTUnwrap(requests.first))
        XCTAssertEqual(patch["quantity_unit"] as? String, "kg")
        XCTAssertTrue(patch["expected_quantity_unit"] is NSNull)
        let done = try payload(XCTUnwrap(requests.last))
        XCTAssertEqual(done["purchased_quantity"] as? Int, 2)
        XCTAssertEqual(done["expected_quantity_unit"] as? String, "kg")
    }

    func testRestockReviewKeepsOriginalUnitInEnglishAndJapanese() async throws {
        let previous = AppLanguage.current
        let override = AppLanguage.testOverride
        defer {
            AppLanguage.testOverride = override
            AppLanguage.apply(previous)
        }
        for (language, serverLocale) in [(AppLanguage.english, "en"), (.japanese, "ja")] {
            AppLanguage.testOverride = language
            AppLanguage.apply(language)
            XCTAssertEqual(AppLanguage.current, language)
            _ = await boughtTomato()
            let line = StockInSheet.reviewLine(tomato, store: store)
            let id = try XCTUnwrap(store.shopping.firstIndex { $0.id == line.id })
            store.shopping[id].setUnit("g")
            XCTAssertTrue(StockInSheet.submit([line], store: store))
            let requests = await writes()
            let request = try XCTUnwrap(requests.last)
            let done = try payload(request)
            XCTAssertEqual(request.path, "/api/restock/3/done")
            XCTAssertEqual(request.language, serverLocale)
            XCTAssertEqual(done["expected_quantity_value"] as? Int, 2)
            XCTAssertEqual(done["expected_quantity_unit"] as? String, "个")
        }
    }

    func testRestockConflictRefreshesWithoutRetrying() async throws {
        _ = await boughtTomato()
        let line = StockInSheet.reviewLine(tomato, store: store)
        let before = store.items
        Self.restockRows = "[" + Self.restockJSON(id: 3, name: "番茄")
            .replacingOccurrences(of: #""quantity_unit": "个""#, with: #""quantity_unit": "g""#) + "]"
        Self.forced["/api/restock/3/done"] =
            (409, #"{"code":"restock_quantity_changed","params":{"quantity":2,"unit":"g"}}"#)
        XCTAssertTrue(StockInSheet.submit([line], store: store))
        let requests = await writes()
        XCTAssertEqual(requests.map(\.path), ["/api/restock/3/done"])
        XCTAssertEqual(tomato.unit, "g")
        XCTAssertEqual(store.items, before)
        XCTAssertTrue(store.banner?.message.contains("2 g") == true)
        XCTAssertNil(store.banner?.retry)
        XCTAssertNil(store.banner?.reedit)
    }

    func testPartialRestockPurchasesShareOriginalServerIDAndUpdatedQuantity() async throws {
        let id = await boughtTomato()
        var first = StockInSheet.reviewLine(tomato, store: store)
        first.qty = "0.5"
        first.rest = .keep
        XCTAssertTrue(StockInSheet.submit([first], store: store))
        let remainder = try XCTUnwrap(store.shopping.first { $0.id != id && $0.name == tomato.name })
        XCTAssertEqual(remainder.quantity, 1.5)
        var second = StockInSheet.reviewLine(remainder, store: store)
        second.qty = "0.5"
        XCTAssertTrue(StockInSheet.submit([second], store: store))
        let requests = await writes()
        XCTAssertEqual(requests.map(\.path), Array(repeating: "/api/restock/3/done", count: 2))
        let payloads = try requests.map(payload)
        XCTAssertEqual(payloads.compactMap { $0["expected_quantity_value"] as? Double }, [2, 1.5])
        XCTAssertEqual(payloads.compactMap { $0["purchased_quantity"] as? Double }, [0.5, 0.5])
        XCTAssertNil(store.banner)
    }

    func testRestockReviewUsesValuesFromQueuedEdit() async throws {
        let id = await boughtTomato()
        let i = try XCTUnwrap(store.shopping.firstIndex { $0.id == id })
        StubProtocol.deferResponse = { request, finish in
            guard request.httpMethod == "PATCH", request.url?.path == "/api/restock/3" else { return false }
            Self.held = finish
            StubProtocol.deferResponse = nil
            return true
        }
        XCTAssertTrue(store.commit("购物项") {
            self.store.shopping[i].quantity = 4
            self.store.shopping[i].setUnit("kg")
        })
        for _ in 0..<200 where Self.held == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(Self.held)
        var line = StockInSheet.reviewLine(tomato, store: store)
        line.qty = "1"
        line.rest = .keep
        XCTAssertTrue(StockInSheet.submit([line], store: store))
        XCTAssertEqual(Self.sent.map(\.method), ["PATCH"])
        Self.held?()
        Self.held = nil
        let requests = await writes()
        XCTAssertEqual(requests.map { "\($0.method) \($0.path)" }, ["PATCH /api/restock/3", "POST /api/restock/3/done"])
        let done = try payload(XCTUnwrap(requests.last))
        XCTAssertEqual(done["expected_quantity_value"] as? Int, 4)
        XCTAssertEqual(done["expected_quantity_unit"] as? String, "kg")
        XCTAssertNil(store.banner)
    }

    func testRestockMissingUnitConflictSendsNoDoneRequest() async throws {
        let id = await boughtTomato()
        let i = try XCTUnwrap(store.shopping.firstIndex { $0.id == id })
        store.shopping[i].setUnit("")
        var line = StockInSheet.reviewLine(tomato, store: store)
        line.unit = "kg"
        Self.restockRows = "[" + Self.restockJSON(id: 3, name: "番茄")
            .replacingOccurrences(of: #""quantity_unit": "个""#, with: #""quantity_unit": "g""#) + "]"
        Self.forced["/api/restock/3"] =
            (409, #"{"code":"restock_quantity_changed","params":{"quantity":2,"unit":"g"}}"#)
        XCTAssertTrue(StockInSheet.submit([line], store: store))
        let requests = await writes()
        XCTAssertEqual(requests.map(\.method), ["PATCH"])
        let patch = try payload(XCTUnwrap(requests.first))
        XCTAssertTrue(patch["expected_quantity_unit"] is NSNull)
        XCTAssertEqual(patch["quantity_unit"] as? String, "kg")
        XCTAssertEqual(tomato.unit, "g")
        XCTAssertTrue(store.banner?.message.contains("2 g") == true)
        XCTAssertNil(store.banner?.retry)
    }

    func testAddDishOnlyUsesCookForDeductions() async throws {
        let recipe = store.recipes[0].id
        for deduct in [false, true] {
            store.startCookSession(key: "test", title: "Test", meal: nil, recipeIDs: [], entryIDs: [])
            XCTAssertTrue(store.commit("加一道菜") {
                self.store.addDishToCook("test", recipeID: recipe,
                                          deductions: deduct ? [.init(itemID: self.egg.id, amount: 2)] : [], addToShopping: [])
            })
            XCTAssertEqual(store.cookSessions.last?.recipeIDs, [recipe])
            store.commit("这道做好了", toast: nil) { self.store.markDishDone("test", recipeID: recipe) }
            let requests = await writes()
            XCTAssertEqual(requests.map { "\($0.method) \($0.path)" }, deduct ? ["POST /api/recipes/359/cook"] : [])
            if deduct {
                XCTAssertTrue(try XCTUnwrap(requests.first).body.contains(#""quantity":2"#))
            }
        }
    }

    /// 在店里勾掉（买到了），清掉记录，只看入库发了什么
    func testOffListEntryRejectsOversizedInputAndKeepsThreeDecimals() {
        for raw in ["0.001", "0.049", "0.125", "1.25", "0.333", "999999999.999"] {
            XCTAssertEqual(ShoppingView.offListQuantity(raw), Double(raw))
        }
        XCTAssertEqual(ShoppingView.offListQuantity("0.1257"), 0.126)
        XCTAssertNil(ShoppingView.offListQuantity("12345678901234567890"))
        XCTAssertNil(ShoppingView.offListQuantity("1000000000"))
        XCTAssertNil(ShoppingView.offListQuantity("0"))
    }

    func testFormRejectsNewZeroStockAndOversizedQuantities() async throws {
        for raw in ["0", "12345678901234567890", "1000000000"] {
            var draft = ItemDraft(item: egg)
            var errors: [ItemFormView.Field: String] = [:]
            draft.quantity = raw
            XCTAssertFalse(draft.save(editingID: nil, store: store, errors: &errors))
            XCTAssertNotNil(errors[.quantity])
            XCTAssertEqual(draft.quantity, raw)
            if raw != "0" {
                XCTAssertFalse(draft.save(editingID: egg.id, store: store, errors: &errors))
                XCTAssertNotNil(errors[.quantity])
            }
        }
        let requests = await writes()
        XCTAssertTrue(requests.isEmpty)
    }

    func testUnchangedThousandthsAndNoteOnlyEdit() async throws {
        for amount in [0.125, 1.25] {
            var stock = egg
            stock.quantity = amount
            store.items = [stock]
            var draft = ItemDraft(item: stock)
            if amount == 1.25 { draft.note = "Note" }
            var errors: [ItemFormView.Field: String] = [:]
            XCTAssertTrue(draft.save(editingID: stock.id, store: store, errors: &errors))
            let requests = await writes()
            XCTAssertEqual(egg.quantity, amount)
            XCTAssertEqual(requests.map { "\($0.method) \($0.path)" }, amount == 0.125 ? [] : ["PATCH /api/items/7"])
            if amount == 1.25 {
                XCTAssertEqual(try payload(XCTUnwrap(requests.first)) as? [String: String], ["notes": "Note"])
            }
        }
    }

    func testReviewPrefillUsesLinkedBatchesAndDefaultsForUnlinkedRows() {
        var first = egg
        first.name = tomato.name
        first.location = "A"
        first.createdAt = .day(0)
        first.expiry = .day(2)
        var second = first
        second.id = RemoteID.uuid(.item, 8)
        second.location = "B"
        second.expiry = .day(6)
        store.items = [first, second]
        store.lastLocation = "C"

        var row = tomato
        for stock in [first, second] {
            row.linkedItemID = stock.id
            let line = StockInSheet.reviewLine(row, store: store)
            XCTAssertEqual(line.location, stock.location)
            XCTAssertEqual(APIDate.string(line.expiry), APIDate.string(stock.expiry))
            XCTAssertFalse(line.merge)
        }
        row.linkedItemID = nil
        row.unit = ""
        let unlinked = StockInSheet.reviewLine(row, store: store)
        XCTAssertEqual(unlinked.location, "B")
        XCTAssertEqual(unlinked.unit, second.unit)
        XCTAssertEqual(APIDate.string(unlinked.expiry), APIDate.string(second.expiry))
        XCTAssertNil(unlinked.targetID)
        store.items.reverse()
        XCTAssertEqual(StockInSheet.reviewLine(row, store: store).location, "B")
        row.linkedItemID = UUID()
        XCTAssertEqual(StockInSheet.reviewLine(row, store: store).location, "B")
        first.createdAt = .day(1)
        store.items = [second, first]
        XCTAssertEqual(StockInSheet.reviewLine(row, store: store).location, "A")
        row.unit = "kg"
        XCTAssertEqual(StockInSheet.reviewLine(row, store: store).location, "C")
    }

    private func petFood(withStock: Bool) -> ShoppingItem {
        var stock = egg
        stock.name = "旺财专用粮"
        stock.subcategoryID = RemoteID.uuid(.category, 9)
        stock.location = "阳台柜"
        stock.createdAt = .day(0)
        stock.expiry = .day(6)
        var row = tomato
        row.name = stock.name
        row.unit = stock.unit
        row.linkedItemID = nil
        row.stockCategoryID = nil
        store.items = withStock ? [stock] : []
        store.history = []
        store.lastLocation = "冰箱冷藏"
        store.shopping = [row]
        store.toast = nil
        return row
    }

    private func checkFoodWrite(quantity: Double) async throws {
        let requests = await writes()
        XCTAssertEqual(requests.map { "\($0.method) \($0.path)" }, ["POST /api/restock/3/done"])
        let body = try payload(XCTUnwrap(requests.first))
        XCTAssertEqual(body["category_id"] as? Int, 9)
        XCTAssertEqual(body["location"] as? String, "阳台柜")
        XCTAssertEqual(body["purchased_quantity"] as? Double, quantity)
        XCTAssertEqual(body["unopened_expiration_date"] as? String, APIDate.string(.day(6)))
    }

    func testManualPurchaseUsesExistingStockWithoutMerging() async throws {
        let row = petFood(withStock: true)
        let old = store.items[0]
        store.markDone(row.id)
        let line = StockInSheet.reviewLine(store.shopping[0], store: store)
        XCTAssertFalse(line.merge)
        XCTAssertNil(line.targetID)
        XCTAssertTrue(StockInSheet.submit([line], store: store))
        XCTAssertEqual(store.item(old.id), old)
        XCTAssertEqual(store.items.count, 2)
        try await checkFoodWrite(quantity: 2)
    }

    func testMissingCategoryCannotBypassReview() async {
        let row = petFood(withStock: false)
        store.markDone(row.id)
        store.commit("入库", toast: nil) {
            _ = self.store.stockIn([.init(shoppingID: row.id, name: row.name, qty: 2, unit: row.unit,
                                           location: "阳台柜", expiry: nil)], reviewed: true)
        }
        XCTAssertEqual(store.shopping[0].unstockedQty, 2)
        XCTAssertTrue(store.items.isEmpty)
        let requests = await writes()
        XCTAssertTrue(requests.isEmpty)
    }

    func testReviewBlocksMissingCategoryUntilSelection() async throws {
        let row = petFood(withStock: false)
        store.markDone(row.id)
        var line = StockInSheet.reviewLine(store.shopping[0], store: store)
        XCTAssertTrue(line.missingCategory)
        XCTAssertFalse(StockInSheet.submit([line], store: store))
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertNil(store.toast)
        let requests = await writes()
        XCTAssertTrue(requests.isEmpty)
        line.stockCategoryID = RemoteID.uuid(.category, 9)
        XCTAssertTrue(StockInSheet.submit([line], store: store))
        let sent = await writes()
        XCTAssertEqual(sent.map { "\($0.method) \($0.path)" }, ["POST /api/restock/3/done"])
        XCTAssertEqual(try payload(XCTUnwrap(sent.first))["category_id"] as? Int, 9)
    }

    func testPartialPurchaseWithReference() async throws {
        let row = petFood(withStock: true)
        XCTAssertTrue(PartialBuySheet.save(row, qty: 1, stockNow: true, store: store))
        XCTAssertEqual(store.shopping[0].boughtQty, 1)
        try await checkFoodWrite(quantity: 1)
    }

    func testPartialPurchaseWaitsForCategory() async throws {
        let row = petFood(withStock: false)
        XCTAssertTrue(PartialBuySheet.save(row, qty: 1, stockNow: true, store: store))
        XCTAssertEqual(store.shopping[0].unstockedQty, 1)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(store.toast?.text.contains("选择分类") == true)
        let requests = await writes()
        XCTAssertTrue(requests.isEmpty)
        var line = StockInSheet.reviewLine(store.shopping[0], store: store)
        XCTAssertTrue(line.missingCategory)
        line.stockCategoryID = RemoteID.uuid(.category, 9)
        XCTAssertTrue(StockInSheet.submit([line], store: store))
        let sent = await writes()
        XCTAssertEqual(sent.map { "\($0.method) \($0.path)" }, ["POST /api/restock/3/done"])
        let body = try payload(XCTUnwrap(sent.first))
        XCTAssertEqual(body["purchased_quantity"] as? Int, 1)
        XCTAssertEqual(body["remaining_action"] as? String, "keep")
    }

    func testStockCategoryPriority() {
        var row = petFood(withStock: true)
        var linked = store.items[0]
        linked.id = RemoteID.uuid(.item, 99)
        linked.name = "另一件"
        linked.subcategoryID = RemoteID.uuid(.category, 10)
        store.items.append(linked)
        row.linkedItemID = linked.id
        row.stockCategoryID = RemoteID.uuid(.category, 11)
        XCTAssertEqual(store.stockInDefaults(for: row).category, row.stockCategoryID)
        row.stockCategoryID = nil
        XCTAssertEqual(store.stockInDefaults(for: row).category, linked.subcategoryID)
        store.items[1].subcategoryID = nil
        XCTAssertEqual(store.stockInDefaults(for: row).category, RemoteID.uuid(.category, 9))
    }

    private func boughtTomato() async -> UUID {
        let id = tomato.id   // 清单上 2 个
        store.markBought(id)
        await store.waitForPendingWrites()
        Self.sent = []
        return id
    }

    func testStockInWithShortfallKeptSendsOneDoneCall() async {
        let id = await boughtTomato()
        store.commit("入库") {
            _ = self.store.stockIn([AppStore.StockInEntry(shoppingID: id, name: "番茄", qty: 1, unit: "个", location: "冰箱", expiry: nil, mergeTargetID: nil)], reviewed: true)
            self.store.settleShortfall(id, keepRest: true, shortfall: 1)
        }
        let w = await writes().filter { $0.method != "GET" }
        XCTAssertEqual(w.map { "\($0.method) \($0.path)" }, ["POST /api/restock/3/done"],
                       "the stock item and the leftover are created by the server, not posted separately")
        guard w.count == 1 else { return }
        XCTAssertTrue(w[0].body.contains("\"purchased_quantity\":1"), w[0].body)
        XCTAssertTrue(w[0].body.contains("\"remaining_action\":\"keep\""), w[0].body)
        XCTAssertTrue(w[0].body.contains("\"location\":\"冰箱\""), w[0].body)
    }

    func testStockInWithShortfallDroppedSendsDrop() async {
        let id = await boughtTomato()
        store.commit("入库") {
            _ = self.store.stockIn([AppStore.StockInEntry(shoppingID: id, name: "番茄", qty: 1, unit: "个", location: "冰箱", expiry: nil, mergeTargetID: nil)], reviewed: true)
            self.store.settleShortfall(id, keepRest: false, shortfall: 1)
        }
        let w = await writes()
        XCTAssertEqual(w.count, 1)
        guard w.count == 1 else { return }
        XCTAssertTrue(w[0].body.contains("\"remaining_action\":\"drop\""), w[0].body)
    }

    // MARK: 失败

    func testLostConsumptionRetryAndNewIntent() async throws {
        let id = egg.id
        let path = "/api/items/7/consume"
        Self.forced[path] = (200, "")
        Self.serverQty = 4
        store.commit("消耗") { self.store.consume(id, amount: 2) }
        await store.waitForPendingWrites()
        let before = Self.stockReads
        Self.forced = [:]
        try XCTUnwrap(store.banner?.retry)()
        await store.waitForPendingWrites()
        XCTAssertEqual(Self.stockReads, before + 1)
        store.commit("消耗") { self.store.consume(id, amount: 2) }
        let requests = await writes()
        XCTAssertEqual(requests.map(\.path), [path, path, path])
        guard requests.count == 3 else { return }
        XCTAssertNotNil(requests[0].key.flatMap(UUID.init(uuidString:)))
        XCTAssertEqual(requests[0].key, requests[1].key)
        XCTAssertEqual(requests[0].body, requests[1].body)
        XCTAssertNotEqual(requests[1].key, requests[2].key)
    }

    func testOfflineConsumptionRetryKeepsRequestAndOriginalUnit() async throws {
        let id = egg.id
        let path = "/api/items/7/consume"
        Self.serverUnit = "g"
        StubProtocol.requestFailure = { request in
            guard request.url?.path == path else { return nil }
            _ = Self.handler(request)
            return URLError(.notConnectedToInternet)
        }
        XCTAssertTrue(store.commit("消耗") { self.store.consume(id, amount: 1) })
        await store.waitForPendingWrites()
        XCTAssertEqual(egg.unit, "g")
        StubProtocol.requestFailure = nil
        Self.forced[path] = (409, #"{"code":"item_quantity_changed","params":{"quantity":6,"unit":"g"}}"#)
        try XCTUnwrap(store.banner?.retry)()

        let requests = await writes()
        XCTAssertEqual(requests.map(\.path), [path, path])
        let first = try XCTUnwrap(requests.first)
        XCTAssertNotNil(first.key)
        XCTAssertEqual(first, requests.last)
        XCTAssertEqual(try payload(first)["expected_quantity_unit"] as? String, "个")
        XCTAssertNil(store.banner?.retry)
    }

    func testRetryCreateAndPartialPurchaseWithUnit() async throws {
        Self.failPaths = ["/api/items"]
        var value = egg
        value.id = UUID()
        store.commit("添加库存") { self.store.addItem(value) }
        await store.waitForPendingWrites()
        Self.failPaths = []
        try XCTUnwrap(store.banner?.retry)()
        let creates = await writes()
        XCTAssertEqual(creates.count, 2)
        XCTAssertNotNil(creates.first?.key)
        XCTAssertEqual(creates.first?.key, creates.last?.key)

        let id = await boughtTomato()
        store.shopping[0].setUnit("")
        Self.failPaths = ["/api/restock/3/done"]
        store.commit("入库") {
            _ = self.store.stockIn([.init(shoppingID: id, name: "番茄", qty: 1, unit: "kg",
                                           location: "A", expiry: nil)], reviewed: true)
            self.store.settleShortfall(id, keepRest: true, shortfall: 1)
        }
        await store.waitForPendingWrites()
        Self.failPaths = []
        try XCTUnwrap(store.banner?.retry)()
        let requests = await writes()
        let done = requests.filter { $0.path.hasSuffix("/done") }
        XCTAssertEqual(done.count, 2)
        XCTAssertNotNil(done.first?.key)
        XCTAssertEqual(done.first?.key, done.last?.key)
        XCTAssertEqual(done.first?.body, done.last?.body)
        XCTAssertNotEqual(requests.first?.key, done.first?.key)
    }

    func testAlreadyAppliedAndRepeatedDeletion() async throws {
        let id = egg.id
        Self.forced["/api/items/7/consume"] = (409, #"{"code":"request_already_applied"}"#)
        Self.serverQty = 3
        store.commit("消耗") { self.store.consume(id, amount: 1) }
        await store.waitForPendingWrites()
        XCTAssertNil(store.banner)
        XCTAssertEqual(egg.quantity, 3)
        Self.forced["/api/items/7"] = (404, #"{"code":"item_not_found"}"#)
        store.commit("删除") { self.store.deleteItem(id) }
        await store.waitForPendingWrites()
        try XCTUnwrap(store.banner?.retry)()
        await store.waitForPendingWrites()
        XCTAssertNil(store.banner)
        XCTAssertNil(Self.sent.last?.key)
    }

    func testAbsoluteQuantitiesAndConflictFeedback() async throws {
        var edited = egg
        edited.quantity = 8
        Self.forced["/api/items/7"] = (409, #"{"code":"item_quantity_changed","params":{"quantity":3,"unit":"盒"}}"#)
        Self.serverQty = 3
        store.commit("修改库存") { self.store.updateItem(edited) }
        await store.waitForPendingWrites()
        let stock = try payload(XCTUnwrap(Self.sent.last))
        XCTAssertEqual(stock["expected_quantity_value"] as? Int, 6)
        XCTAssertEqual(egg.quantity, 3)
        XCTAssertNil(store.banner?.retry)
        XCTAssertTrue(store.banner?.message.contains("「鸡蛋」现在是 3 盒，这次修改未完成") == true, store.banner?.message ?? "")
        Self.forced["/api/restock/3"] = (409, #"{"code":"restock_quantity_changed","params":{"quantity":null,"unit":null}}"#)
        store.shopping[0].quantity = nil
        store.commit("购物项") { self.store.shopping[0].quantity = 5 }
        await store.waitForPendingWrites()
        let restock = try payload(XCTUnwrap(Self.sent.last))
        XCTAssertTrue(restock["expected_quantity_value"] is NSNull)
        XCTAssertNil(store.banner?.retry)
        XCTAssertTrue(store.banner?.message.contains("未填写") == true)
    }

    func testDirectFormRetries() async throws {
        let id = egg.id
        let client = try XCTUnwrap(store.server)
        Self.failPaths = ["/api/items/7/move", "/api/intake/confirm"]
        for qty in [1.0, 1.0, 2.0, 1.0] {
            _ = try? await store.moveItem(id, to: 2, quantity: qty, location: "A", categoryID: 9, ownerID: nil)
        }
        var candidate = AICandidate(name: "番茄", qty: "2", unit: "个", subcategoryID: RemoteID.uuid(.category, 9),
                                    expiryDays: nil, needsReview: nil)
        candidate.merge = false
        for qty in ["1", "1", "2", "1"] {
            candidate.qty = qty
            _ = await store.confirmServerIntake([candidate], client: client)
        }
        for path in Self.failPaths {
            let keys = Self.sent.filter { $0.path == path }.compactMap(\.key)
            XCTAssertEqual(keys.count, 4, path)
            guard keys.count == 4 else { continue }
            XCTAssertEqual(keys[0], keys[1])
            XCTAssertNotEqual(keys[0], keys[2])
            XCTAssertNotEqual(keys[0], keys[3])
        }
    }

    private func holdRead() async throws -> Task<Void, Never> {
        StubProtocol.deferResponse = { request, finish in
            guard request.httpMethod == "GET", request.url?.path == "/api/items" else { return false }
            Self.held = finish
            StubProtocol.deferResponse = nil
            return true
        }
        let read = Task { await store.refreshFromServer() }
        for _ in 0..<200 where Self.held == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(Self.held)
        return read
    }

    func testDelayedReadAndQueuedEditsCoalesce() async throws {
        let id = egg.id
        let before = Self.stockReads
        let read = try await holdRead()
        for _ in 0..<3 { store.commit("消耗") { self.store.consume(id, amount: 1) } }
        await store.waitForPendingWrites()
        let requests = Self.sent
        XCTAssertEqual(requests.map(\.path), Array(repeating: "/api/items/7/consume", count: 3))
        for request in requests {
            let body = try payload(request)
            XCTAssertEqual(body["expected_quantity_unit"] as? String, "个")
            XCTAssertEqual(body["quantity"] as? Double, 1)
        }
        XCTAssertEqual(Set(requests.compactMap(\.key)).count, 3)
        XCTAssertNil(store.banner)
        Self.serverQty = 3
        await store.refreshFromServer()
        await store.refreshFromServer()
        Self.held?()
        Self.held = nil
        await read.value
        XCTAssertEqual(egg.quantity, 3)
        XCTAssertEqual(Self.stockReads, before + 2)
        XCTAssertFalse(store.syncing)
    }

    func testOldSpaceReadCannotTriggerAnotherLoad() async throws {
        let read = try await holdRead()
        await store.refreshFromServer()
        let new = try XCTUnwrap(store.server).inSpace(99)
        store.clearServerSession()
        Self.serverQty = 2
        try await store.connectServer(new)
        let before = Self.stockReads
        Self.held?()
        Self.held = nil
        await read.value
        XCTAssertEqual(egg.quantity, 2)
        XCTAssertEqual(Self.stockReads, before)
    }

    private func checkFailedCreate(_ path: String, label: String, id: UUID, remote: Int) async throws {
        let first = await writes()
        XCTAssertEqual(first.map(\.path), [path])
        XCTAssertTrue(store.banner?.message.contains(label) == true, store.banner?.message ?? "")
        XCTAssertTrue(store.banner?.message.contains("后续改动也没有执行") == true)
        XCTAssertFalse(store.banner?.message.contains("无法确定新记录") == true)
        let key = try XCTUnwrap(first.first?.key)
        Self.failPaths = []
        try XCTUnwrap(store.banner?.retry)()
        let retried = await writes()
        XCTAssertEqual(retried.map(\.path), [path, path])
        XCTAssertEqual(retried.last?.key, key)
        XCTAssertEqual(store.createdIDs[id], remote)
        XCTAssertNil(store.banner)
    }

    func testFailedItemCreatePreservesRetryAfterDependentConsume() async throws {
        Self.failPaths = ["/api/items"]
        var value = egg
        value.id = UUID()
        value.name = "新鸡蛋"
        store.commit("添加库存") { self.store.addItem(value) }
        store.commit("消耗") { self.store.consume(value.id, amount: 1) }
        try await checkFailedCreate("/api/items", label: "添加 新鸡蛋", id: value.id, remote: 50)
    }

    func testFailedShoppingCreatePreservesRetryAfterEditsAndPhotos() async throws {
        Self.failPaths = ["/api/restock"]
        store.addToShopping(name: "小葱", qty: 1, unit: "把", source: .manual)
        let i = try XCTUnwrap(store.shopping.firstIndex { $0.name == "小葱" })
        let id = store.shopping[i].id
        store.commit("购物项") { self.store.shopping[i].note = "备注" }
        var edits = NotePhotoEdits()
        edits.added = [UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }]
        store.pushNotePhotoEdits(edits, shoppingID: id, name: "小葱")
        try await checkFailedCreate("/api/restock", label: "加入 小葱", id: id, remote: 60)
    }

    func testAppliedCreateWithoutIDStopsDependentConsumption() async {
        Self.forced["/api/items"] = (409, #"{"code":"request_already_applied"}"#)
        var value = egg
        value.id = UUID()
        store.commit("添加库存") { self.store.addItem(value) }
        store.commit("消耗") { self.store.consume(value.id, amount: 1) }
        let sent = await writes()
        XCTAssertEqual(sent.map(\.path), ["/api/items"])
        XCTAssertTrue(store.banner?.message.contains("无法确定新记录") == true)
        XCTAssertNil(store.banner?.retry)
    }

    func testUnrelatedFailureKeepsItsOwnRetry() async throws {
        Self.failPaths = ["/api/items", "/api/items/7/consume"]
        let existing = egg.id
        var value = egg
        value.id = UUID()
        store.commit("添加库存") { self.store.addItem(value) }
        store.commit("消耗") { self.store.consume(existing, amount: 1) }
        await store.waitForPendingWrites()
        XCTAssertTrue(store.banner?.message.contains("消耗") == true)
        Self.failPaths = []
        try XCTUnwrap(store.banner?.retry)()
        let sent = await writes()
        XCTAssertEqual(sent.map(\.path), ["/api/items", "/api/items/7/consume", "/api/items/7/consume"])
    }

    func testAppliedCategoryWithoutIDStopsChildren() async throws {
        let original = store.categories
        let before = Self.stockReads
        Self.forced["/api/categories"] = (409, #"{"code":"request_already_applied"}"#)
        store.categories.append(.init(name: "饮料", emoji: "", subs: [.init(name: "汽水", emoji: "", entersRecipes: false)]))
        XCTAssertNil(store.pushCategoryChanges(from: original))
        let requests = await writes()
        XCTAssertEqual(requests.map(\.path), ["/api/categories"])
        XCTAssertTrue(store.banner?.message.contains("核对") == true)
        XCTAssertNil(store.banner?.retry)
        XCTAssertEqual(Self.stockReads, before + 1)
    }

    func testRequestKeysAreScopedToSupportedRoutesAndStableAcrossSkippedSteps() async throws {
        let client = try XCTUnwrap(store.server).forWrite(UUID())
        func key(_ method: String, _ path: String, body: Data? = nil) throws -> String? {
            try client.makeRequest(path, method: method, query: [], authenticated: true, body: body,
                                   accept: "application/json", timeout: 1).value(forHTTPHeaderField: "Idempotency-Key")
        }
        for path in ["items", "items/7/consume", "items/7/move", "restock", "restock/3/done", "recipes",
                     "recipes/1/fork", "recipes/1/cook", "recipes/1/copy", "categories", "members", "intake/confirm"] {
            XCTAssertNotNil(try key("POST", path).flatMap(UUID.init(uuidString:)), path)
        }
        for path in ["meals", "meals/3/entries", "meals/3/copy"] {
            let body = Data(#"{"value":1}"#.utf8)
            let first = try XCTUnwrap(key("POST", path, body: body))
            XCTAssertNotNil(UUID(uuidString: first), path)
            XCTAssertEqual(try key("POST", path, body: body), first, path)
            XCTAssertNotEqual(try key("POST", path, body: Data(#"{"value":2}"#.utf8)), first, path)
        }
        XCTAssertNil(try key("POST", "meals/3/status"))
        XCTAssertNil(try key("PATCH", "meals/3"))
        XCTAssertNil(try key("DELETE", "meals/3"))
        XCTAssertNil(try key("DELETE", "meals/3/entries/5"))
        for path in ["items/7", "restock/3"] {
            XCTAssertNotNil(try key("PATCH", path))
            XCTAssertNil(try key("DELETE", path))
            XCTAssertNil(try key("GET", path))
        }
        for path in ["photos", "restock/3/shopping-check", "items/7", "members/2/archive", "settings"] {
            XCTAssertNil(try key("POST", path))
        }
        let path = "/api/restock/3/done"
        Self.failPaths = [path]
        var patchDone = false
        store.enqueue("入库") { client, _ in
            if !patchDone {
                _ = try await client.updateRestock(3, .init(quantityUnit: .value("kg")))
                patchDone = true
            }
            _ = try await client.completeRestock(3, .init(purchasedQuantity: 1, remainingAction: "keep"))
        }
        await store.waitForPendingWrites()
        Self.failPaths = []
        try XCTUnwrap(store.banner?.retry)()
        let requests = await writes()
        XCTAssertEqual(requests.map(\.path), ["/api/restock/3", path, path])
        guard requests.count == 3 else { return }
        XCTAssertEqual(requests[1].key, requests[2].key)
        XCTAssertNotEqual(requests[0].key, requests[1].key)
    }

    func testAFailedWriteShowsABannerWithRetry() async {
        Self.failPaths = ["/api/items/7/consume"]
        let id = egg.id
        store.commit("消耗") { self.store.consume(id, amount: 1) }
        await store.waitForPendingWrites()
        XCTAssertNotNil(store.banner)
        XCTAssertTrue(store.banner?.message.contains("没写进服务器") == true, store.banner?.message ?? "")
        XCTAssertNotNil(store.banner?.retry)
        XCTAssertEqual(egg.quantity, 6, "after the failure the app re-reads the server's quantity")
    }

    func testUndoingADeleteRecreatesTheItem() async {
        let id = egg.id
        store.commit("删除", toast: nil) { self.store.deleteItem(id) }
        store.toast?.action?.run()
        let w = await writes()
        XCTAssertEqual(w.map { "\($0.method) \($0.path)" }, ["DELETE /api/items/7", "POST /api/items"])
    }

    // MARK: 做饭

    func testCookingSendsOneCookCallInsteadOfConsumes() async {
        let rid = store.recipes[0].id
        let eggID = egg.id
        store.commit("开始做饭", toast: nil) {
            self.store.cook(rid, deductions: [AppStore.Deduction(itemID: eggID, amount: 3)], addToShopping: [], menuEntryID: nil)
        }
        let atStart = await writes()
        XCTAssertTrue(atStart.isEmpty, "starting only confirms the amounts")
        XCTAssertEqual(store.cookSessions.count, 1, "the cooking progress still starts on the phone")
        store.commit("这道做好了", toast: nil) { self.store.markDishDone(CookSession.key(rid), recipeID: rid) }
        let w = await writes()
        XCTAssertEqual(w.map { "\($0.method) \($0.path)" }, ["POST /api/recipes/359/cook"], "no separate consume calls")
        guard w.count == 1 else { return }
        XCTAssertTrue(w[0].body.contains("\"item_id\":7"), w[0].body)
        XCTAssertTrue(w[0].body.contains("\"quantity\":3"), w[0].body)
    }

    func testJustViewingTheStepsIsNotACook() async {
        let rid = store.recipes[0].id
        store.cook(rid, deductions: [], addToShopping: [], menuEntryID: nil)
        let w = await writes()
        XCTAssertTrue(w.isEmpty, "「不扣库存，只看步骤」 sends nothing: it is not recorded as cooked")
        XCTAssertEqual(store.cookSessions.count, 1, "the steps still open on the phone")
    }

    // MARK: 菜谱

    private func myRecipe(category: String) -> Recipe {
        Recipe(name: "我的番茄炒蛋", emoji: "", category: category, source: .user, minutes: 15, servings: 2, difficulty: "简单",
               ingredients: [RecipeIngredient(name: "鸡蛋", amount: 3, unit: "个")], tools: [], steps: [RecipeStep(text: "炒")])
    }

    func testCreatingThenEditingAUserRecipe() async {
        var r = myRecipe(category: "荤菜")
        XCTAssertTrue(store.commit("菜谱") { self.store.saveRecipe(r) })
        r.minutes = 20
        XCTAssertTrue(store.commit("菜谱") { self.store.saveRecipe(r) }, "editing right after creating is allowed")
        let w = await writes()
        XCTAssertEqual(w.map { "\($0.method) \($0.path)" }, ["POST /api/recipes", "PATCH /api/recipes/400"])
        XCTAssertTrue(w[0].body.contains("\"category\":\"meat_dish\""), w[0].body)
    }

    func testAnUnknownRecipeCategoryIsStoppedBeforeAnythingChanges() async {
        let count = store.recipes.count
        XCTAssertFalse(store.commit("菜谱") { self.store.saveRecipe(self.myRecipe(category: "家常菜")) })
        XCTAssertEqual(store.recipes.count, count, "the phone is not changed, so the form can stay open")
        XCTAssertNotNil(store.banner)
        let w = await writes()
        XCTAssertTrue(w.isEmpty)
    }

    func testImportedRecipesCannotBeEditedOrDeleted() async {
        var r = store.recipes[0]
        await store.loadRecipeDetail(r.id)
        r = store.recipes[0]
        r.minutes = 99
        XCTAssertFalse(store.commit("菜谱") { self.store.saveRecipe(r) })
        XCTAssertNotEqual(store.recipes[0].minutes, 99)
        XCTAssertTrue(store.banner?.message.contains("复刻") == true, store.banner?.message ?? "")
        let id = r.id
        XCTAssertFalse(store.commit("删除菜谱", toast: nil) { self.store.deleteRecipe(id) })
        XCTAssertEqual(store.recipes.first?.id, id)
        let w = await writes()
        XCTAssertTrue(w.isEmpty)
    }

    func testANewItemWithoutCategoryIsStopped() async {
        let new = InventoryItem(name: "神秘物品", quantity: 1, unit: "个", subcategoryID: nil, location: "冰箱", createdBy: store.meID)
        XCTAssertFalse(store.commit("添加库存") { self.store.addItem(new) })
        XCTAssertFalse(store.items.contains { $0.name == "神秘物品" })
        let w = await writes()
        XCTAssertTrue(w.isEmpty)
    }

    // MARK: 设置

    func testSettingsGoToOnePatch() async {
        store.commit("提醒设置") { self.store.expiringDays = 5 }
        store.commit("时区") { self.store.timezoneCity = "东京" }
        let w = await writes()
        XCTAssertEqual(w.map { "\($0.method) \($0.path)" }, ["PATCH /api/settings", "PATCH /api/settings"])
        XCTAssertTrue(w[0].body.contains("\"expiration_reminder_days\":\"5\""), w[0].body)
        XCTAssertTrue(w[1].body.contains("\"default_timezone\":\"Asia\\/Tokyo\"") || w[1].body.contains("Asia/Tokyo"), w[1].body)
    }

    func testCookwareIsSentAsCatalogCodes() async {
        store.commit("添加厨具") { self.store.addCookware(names: ["空气炸锅"], quantity: nil, note: "") }
        let w = await writes()
        XCTAssertEqual(w.map(\.path), ["/api/settings"])
        XCTAssertTrue(w.first?.body.contains("\"kitchen_equipment\":[\"oven\",\"air_fryer\"]") == true, w.first?.body ?? "")
    }

    func testBasicCookwareIsStopped() async {
        XCTAssertFalse(store.commit("添加厨具") { self.store.addCookware(names: ["炒锅"], quantity: nil, note: "") })
        XCTAssertFalse(store.cookware.contains { $0.name == "炒锅" })
        XCTAssertTrue(store.banner?.message.contains("基础锅具") == true, store.banner?.message ?? "")
        let w = await writes()
        XCTAssertTrue(w.isEmpty)
    }

    // MARK: 成员

    func testAddingRenamingAndRemovingMembers() async {
        store.commit("添加成员") { self.store.addMember(name: "奶奶", colorHex: 0x3F7AA6) }
        store.commit("资料") {
            if let i = self.store.members.firstIndex(where: { $0.name == "妈妈" }) { self.store.members[i].name = "老妈" }
        }
        let w = await writes()
        XCTAssertEqual(w.map { "\($0.method) \($0.path)" }, ["POST /api/members", "PATCH /api/members/1"])
        XCTAssertTrue(w[0].body.contains("\"color\":\"#3F7AA6\""), w[0].body)
        XCTAssertTrue(w[1].body.contains("\"name\":\"老妈\""), w[1].body)
    }

    // MARK: 分类

    func testCategoryChangesFromTheManagementScreen() async {
        let original = store.categories
        let g = 0
        store.categories[g].subs[0].entersRecipes = false
        store.categories[g].subs.append(Subcategory(name: "菌菇", emoji: "", entersRecipes: true))
        XCTAssertNil(store.pushCategoryChanges(from: original))
        let w = await writes()
        XCTAssertEqual(w.map { "\($0.method) \($0.path)" }, ["PATCH /api/categories/9", "POST /api/categories"])
        XCTAssertTrue(w[0].body.contains("\"recipe_usage\":\"never\""), w[0].body)
        XCTAssertTrue(w[1].body.contains("\"parent_id\":1"), w[1].body)
    }

    func testTheUnsplitBucketCannotBeDeleted() async {
        let original = store.categories
        store.categories[0].subs.removeAll { $0.name == "未细分" }
        XCTAssertNotNil(store.pushCategoryChanges(from: original))
        let w = await writes()
        XCTAssertTrue(w.isEmpty)
    }
}
