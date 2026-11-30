import SwiftUI

// 连服务器时把改动写回服务器。
//
// 做法：commit() 先在本机改（界面马上有反应），再比较改动前后的库存和购物清单，
// 把差异变成一串 API 请求，按顺序排队发出。某个请求失败：横幅说明原因、可以重试，
// 并从服务器重新拉一遍，让本机和服务器重新一致，不会悄悄分叉。
//
// 这一步接上的是库存和购物清单（#122 的库存、补货部分，#142 的差额处理）。
// 做饭扣库存、改菜谱、改设置、改成员在后面的步骤接。

extension AppStore {

    /// 已经能写回服务器的写操作（commit 的名字）
    static let syncedWrites: Set<String> = [
        "添加库存", "修改库存", "删除", "改保质期", "消耗", "合并库存", "AI 入库",
        "加入购物清单", "加购物项", "购物项", "勾选", "移回待买", "入库", "补登", "调整数量", "部分购买",
        "撤销",
    ]

    static func isSyncedWrite(_ what: String) -> Bool {
        syncedWrites.contains(what) || what.hasPrefix("扔掉 ")
    }

    struct SyncSnapshot {
        let items: [InventoryItem]
        let shopping: [ShoppingItem]
    }

    func syncSnapshot() -> SyncSnapshot { SyncSnapshot(items: items, shopping: shopping) }

    /// 本机 id → 后端 id：服务器来的用 RemoteID 反查；这台设备新建的，建好后记在 createdIDs 里
    func backendID(_ id: UUID, _ kind: RemoteID.Kind) -> Int? {
        RemoteID.backendID(id, as: kind) ?? createdIDs[id]
    }

    // MARK: 比较改动 → 请求

    /// commit 改完之后调用：算出差异，排队写回服务器
    @MainActor
    func pushChanges(since before: SyncSnapshot, what: String) {
        guard server != nil else { return }
        let mapper = RemoteMapper(members: members, actingMemberID: meID)
        var needsRefresh = false

        let oldItems = Dictionary(uniqueKeysWithValues: before.items.map { ($0.id, $0) })
        let newItems = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let oldShop = Dictionary(uniqueKeysWithValues: before.shopping.map { ($0.id, $0) })

        // 1. 购物清单里「入库了」的：后端 /done 一次完成「补货项结束 + 建库存」，本机为此新建/合并的库存就不再单独发
        var stockedNames = Set<String>()
        var restNames = Set<String>()
        for s in shopping {
            guard let old = oldShop[s.id], s.stockedQty > old.stockedQty + 0.0001 else { continue }
            let qty = s.stockedQty - old.stockedQty
            stockedNames.insert(s.name)
            // 差额：清单原计划还没入库的部分比这次少
            let planned = old.quantity.map { max(0, $0 - old.stockedQty) }
            let short = planned.map { qty + 0.0001 < $0 } ?? false
            // 差额要不要：入库审核里选「放回待买」时，本机会新插一条同名待买（settleShortfall）
            let keep = shopping.contains { oldShop[$0.id] == nil && $0.name == s.name && !$0.isDone }
            if keep { restNames.insert(s.name) }
            // 入库后的库存：本机这次新建的同名那件（或合并的那件）提供位置、保质期、分类
            let stockItem = items.first { oldItems[$0.id] == nil && $0.name == s.name }
                ?? items.first { $0.name == s.name && (oldItems[$0.id]?.quantity ?? .infinity) < $0.quantity }
            let localID = s.id
            if s.offList || backendID(localID, .restock) == nil {
                // 清单外补登的：服务器上没有对应补货项，直接建库存
                if var created = stockItem {
                    created.quantity = qty
                    enqueue("入库 \(s.name)") { client, store in
                        let body = try mapper.itemCreate(created)
                        _ = try await client.createItem(body)
                    }
                }
            } else {
                let categoryID = stockItem?.subcategoryID.flatMap { backendID($0, .category) }
                    ?? s.linkedItemID.flatMap { id in item(id)?.subcategoryID }.flatMap { backendID($0, .category) }
                let body = API.RestockDone(
                    purchasedQuantity: qty, categoryId: categoryID,
                    location: stockItem?.location.isEmpty == false ? stockItem?.location : nil,
                    unopenedExpirationDate: APIDate.string(stockItem?.expiry),
                    remainingAction: short ? (keep ? "keep" : "drop") : nil)
                enqueue("入库 \(s.name)") { client, store in
                    guard let id = store.backendID(localID, .restock) else { throw SyncError.notSynced(s.name) }
                    _ = try await client.completeRestock(id, body)
                }
            }
            needsRefresh = true
        }

        // 2. 库存
        for (id, old) in oldItems where newItems[id] == nil {
            enqueue("删除 \(old.name)") { client, store in
                guard let bid = store.backendID(id, .item) else { return }   // 还没上传过：服务器上本来就没有
                try await client.deleteItem(bid)
            }
        }
        for it in items {
            if let old = oldItems[it.id] {
                guard old != it else { continue }
                // 入库合并带来的数量增加，已经由 /done 处理
                if stockedNames.contains(it.name), it.quantity > old.quantity, sameExceptQuantity(old, it) { continue }
                let localID = it.id
                if it.quantity < old.quantity - 0.0001, sameExceptQuantity(old, it) {
                    // 只少了数量 = 用掉了：走 consume，后端会记消耗、用完会标成已消耗
                    let amount = old.quantity - it.quantity
                    enqueue("消耗 \(it.name)") { client, store in
                        guard let bid = store.backendID(localID, .item) else { throw SyncError.notSynced(it.name) }
                        _ = try await client.consumeItem(bid, API.ConsumeRequest(quantity: amount))
                    }
                } else {
                    let category = it.subcategoryID.flatMap { backendID($0, .category) }
                    let body = mapper.itemUpdate(it, categoryID: category)
                    enqueue("修改 \(it.name)") { client, store in
                        guard let bid = store.backendID(localID, .item) else { throw SyncError.notSynced(it.name) }
                        _ = try await client.updateItem(bid, body)
                    }
                }
            } else if !stockedNames.contains(it.name) {
                let local = it
                enqueue("添加 \(it.name)") { client, store in
                    let created = try await client.createItem(try mapper.itemCreate(local))
                    store.createdIDs[local.id] = created.id
                }
            }
        }

        // 3. 购物清单
        let newShop = Dictionary(uniqueKeysWithValues: shopping.map { ($0.id, $0) })
        for (id, old) in oldShop where newShop[id] == nil {
            enqueue("删除 \(old.name)") { client, store in
                guard let bid = store.backendID(id, .restock) else { return }
                try await client.deleteRestock(bid)
            }
        }
        for s in shopping {
            let localID = s.id
            guard let old = oldShop[s.id] else {
                // 新加的：清单外补登的只在本机；入库时「放回待买」的差额由后端自己留在原来那条上
                if s.offList || restNames.contains(s.name) { continue }
                let body = mapper.restockCreate(s)
                enqueue("加入 \(s.name)") { client, store in
                    let created = try await client.createRestock(body)
                    store.createdIDs[localID] = created.id
                }
                continue
            }
            if s.offList || stockedNames.contains(s.name) { continue }
            if s.name != old.name || s.quantity != old.quantity || s.unit != old.unit || s.note != old.note {
                let body = mapper.restockUpdate(s)
                enqueue("修改 \(s.name)") { client, store in
                    guard let bid = store.backendID(localID, .restock) else { throw SyncError.notSynced(s.name) }
                    _ = try await client.updateRestock(bid, body)
                }
            }
            if s.isDone != old.isDone {
                let checked = s.isDone
                enqueue(checked ? "勾选 \(s.name)" : "移回待买 \(s.name)") { client, store in
                    guard let bid = store.backendID(localID, .restock) else { throw SyncError.notSynced(s.name) }
                    _ = try await client.setShoppingChecked(bid, checked)
                }
            }
        }

        if needsRefresh {
            enqueue("刷新") { _, store in await store.refreshFromServer() }
        }
    }

    private func sameExceptQuantity(_ a: InventoryItem, _ b: InventoryItem) -> Bool {
        var x = a, y = b
        x.quantity = 0; y.quantity = 0
        x.updatedAt = nil; y.updatedAt = nil
        x.updatedBy = nil; y.updatedBy = nil
        return x == y
    }

    // MARK: 排队

    enum SyncError: LocalizedError {
        case notSynced(String)
        var errorDescription: String? {
            switch self {
            case .notSynced(let name): return "「\(name)」还没存到服务器上"
            }
        }
    }

    /// 一个接一个地发：后一个请求可能要用前一个请求建出来的 id
    @MainActor
    func enqueue(_ label: String, _ op: @escaping @MainActor (APIClient, AppStore) async throws -> Void) {
        let previous = syncChain
        syncChain = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, let client = self.server else { return }
            self.pendingWrites += 1
            defer { self.pendingWrites -= 1 }
            do {
                try await op(client, self)
            } catch is CancellationError {
            } catch {
                let message = "「\(label)」没写进服务器：\(error.localizedDescription)"
                withAnimation(Motion.snappy) {
                    self.banner = NetworkBanner(message: message, retry: { [weak self] in
                        self?.banner = nil
                        self?.enqueue(label, op)
                    })
                }
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                // 以服务器为准重新拉一遍，免得本机和服务器分叉
                await self.refreshFromServer()
            }
        }
    }

    /// 等排队的写入都发完（测试用，也可用于退出前）
    @MainActor
    func waitForPendingWrites() async {
        await syncChain?.value
    }
}
