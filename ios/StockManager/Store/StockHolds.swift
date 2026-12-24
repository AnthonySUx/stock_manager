import SwiftUI

// 「正在用」（#282）：开始做饭时告诉服务器每道菜要用多少，家人就能看到这份库存已经有人在用。
//
// 只是提示：不改库存数量，也不拦任何操作。所以这里的请求失败时不弹横幅，不打断做饭，过一会儿再试。
// 自己这台设备上正在做的，以本机的进度为准。别人的（包括自己在另一台设备上做的）用服务器返回的 in_use。

/// 某次做饭正在用这份库存的多少（服务器返回的）
struct StockUse: Hashable {
    let cookID: UUID
    /// 谁在做。nil = 服务器不知道是谁
    let memberID: UUID?
    let memberName: String?
    let quantity: Double
    /// 记这个量时的库存单位
    let unit: String
    let expiresAt: Date?

    init?(_ use: API.ItemInUse, unit: String) {
        guard let cook = UUID(uuidString: use.cookId) else { return nil }
        cookID = cook
        memberID = use.memberId.map { RemoteID.uuid(.member, $0) }
        memberName = use.member?.name
        quantity = use.quantity
        self.unit = unit
        expiresAt = APIDate.timestamp(use.expiresAt)
    }
}

extension AppStore {

    /// 服务器 6 小时后自动去掉提示。还在做的饭每小时续一次
    static let holdRenewal: TimeInterval = 3600
    /// 没发成的，至少隔这么久再试
    static let holdRetry: TimeInterval = 60

    // MARK: 显示

    /// 别的做饭正在用这份库存的：不含这台设备上的进度，过期的、改了单位的也不算
    func othersUsing(_ item: InventoryItem) -> [StockUse] {
        guard let id = backendID(item.id, .item), let uses = stockUses[id] else { return [] }
        let mine = Set(cookSessions.map(\.cookID)).union(pendingReleases)
        return uses.filter { !mine.contains($0.cookID) && $0.unit == item.unit && ($0.expiresAt ?? .distantFuture) > .now }
    }

    /// 「小明正在用 3 个」；几个人时并列。没人在用 = nil
    func othersUsingText(_ item: InventoryItem) -> String? { usingText(item, here: 0) }

    /// 库存页上的：自己正在做的也写上
    func usingText(_ item: InventoryItem) -> String? { usingText(item, here: reservedForCooking()[item.id] ?? 0) }

    /// here：这台设备上正在用的。和自己在另一台设备上用的合成一个数
    private func usingText(_ item: InventoryItem, here: Double) -> String? {
        var mine = here
        var parts: [(name: String?, amount: Double)] = []
        for u in othersUsing(item) {
            if isMine(u) { mine += u.quantity; continue }
            let name = holderName(u)
            if let i = parts.firstIndex(where: { $0.name == name }) { parts[i].amount += u.quantity } else { parts.append((name, u.quantity)) }
        }
        var texts = mine > 0.0001 ? [L("我正在用 \(qtyText(mine, item.unit))")] : []
        texts += parts.map { p in
            let amount = qtyText(p.amount, item.unit)
            return p.name.map { L("\($0)正在用 \(amount)") } ?? L("家人正在用 \(amount)")
        }
        return texts.isEmpty ? nil : texts.joined(separator: " · ")
    }

    /// 自己在另一台设备上做的
    private func isMine(_ u: StockUse) -> Bool { u.memberID != nil && u.memberID == currentMemberID }

    private func holderName(_ u: StockUse) -> String? { member(u.memberID)?.name ?? u.memberName }

    /// 没人在用的部分。excluding：正在收尾的那次做饭，它自己留的不算
    func unusedQuantity(_ item: InventoryItem, excluding key: String? = nil) -> Double {
        let others = othersUsing(item).map(\.quantity).reduce(0, +)
        return max(0, item.quantity - others - (reservedForCooking(excluding: key)[item.id] ?? 0))
    }

    /// 要用的量超过了没人在用的部分：提醒一句，不拦
    func useWarning(_ item: InventoryItem, amount: Double, excluding key: String? = nil) -> String? {
        guard amount > unusedQuantity(item, excluding: key) + 0.0001, amount <= item.quantity + 0.0001 else { return nil }
        let others = othersUsing(item).filter { !isMine($0) }
        // 只有自己在用（这台或另一台设备）
        guard !others.isEmpty else { return unusedQuantity(item, excluding: key) < item.quantity - 0.0001 ? L("会用到正在做的菜留的那份") : nil }
        var names: [String] = []
        for u in others {
            let name = holderName(u) ?? L("家人")
            if !names.contains(name) { names.append(name) }
        }
        return L("会用到\(names.joined(separator: listSep))正在用的那份")
    }

    // MARK: 告诉服务器

    /// 把这次做饭还没做好的菜的用量交给服务器，替换之前交的
    @MainActor
    func pushHolds(_ key: String) {
        guard isServerMode, let i = cookSessions.firstIndex(where: { $0.key == key }) else { return }
        // 只看步骤的没有用量，不用说
        guard cookSessions[i].holdsDueAt != nil || cookSessions[i].portions.contains(where: { !$0.pendingAmounts.isEmpty }) else { return }
        let cook = cookSessions[i].cookID
        cookSessions[i].holdsDueAt = .now + Self.holdRenewal
        saveCookState()
        enqueue(L("正在用"), quiet: true) { client, store in
            // 轮到时再看：排队期间做好的菜不用再说，已经结束的由 releaseHolds 处理
            guard let s = store.cookSessions.first(where: { $0.cookID == cook }) else { return }
            var body = store.holdRequest(s)
            do {
                do {
                    try await client.replaceHolds(cook, body)
                } catch APIError.server(_, let code, _) where code == "meal_not_found" || code == "recipe_not_found" {
                    // 那顿饭或菜谱被删了：食材还在用，不带它们再说一次
                    body.mealId = nil
                    for l in body.lines.indices { body.lines[l].recipeId = nil }
                    try await client.replaceHolds(cook, body)
                }
            } catch {
                try Self.rethrowIfSessionIsGone(error)
                guard store.usesServer(client), let i = store.cookSessions.firstIndex(where: { $0.cookID == cook }) else { return }
                store.cookSessions[i].holdsDueAt = .now + Self.holdRetry
                store.saveCookState()
            }
        }
    }

    /// 菜做好了，但服务器没有跟着去掉它的提示（一样都没扣成、菜谱被删）：重新交一次剩下的
    @MainActor
    func pushHolds(ofCook id: UUID?) {
        guard let s = cookSessions.first(where: { $0.cookID == id }) else { return }
        pushHolds(s.key)
    }

    /// 还在做：快过期了、上次没发成、旧版本存下的进度，补一次
    @MainActor
    func renewHolds(_ key: String) {
        guard let s = cookSession(key), (s.holdsDueAt ?? .distantPast) <= .now else { return }
        pushHolds(key)
    }

    private func holdRequest(_ s: CookSession) -> API.StockHoldUpdate {
        var lines: [API.StockHoldLine] = []
        for p in s.portions {
            guard let index = p.index, index <= 99 else { continue }
            for a in p.pendingAmounts.compactMap(inCurrentUnit) where a.amount >= 0.001 {
                guard let item = backendID(a.itemID, .item) else { continue }
                // 服务器不收同一道菜里重复的库存
                if let i = lines.firstIndex(where: { $0.dishIndex == index && $0.itemId == item }) { lines[i].quantity += a.amount; continue }
                lines.append(.init(dishIndex: index, recipeId: backendID(p.recipeID, .recipe), itemId: item, quantity: a.amount))
            }
        }
        return .init(mealId: s.mealID.flatMap { backendID($0, .meal) }, lines: Array(lines.prefix(200)))
    }

    /// 这次做饭结束了：记下要释放的，马上发。没发成的留着，刷新时再试
    @MainActor
    func releaseHolds(of s: CookSession) {
        guard isServerMode, s.holdsDueAt != nil else { return }
        pendingReleases.insert(s.cookID)
        releasesDueAt = .distantPast
        saveCookState()
        flushReleases()
    }

    @MainActor
    func flushReleases() {
        guard isServerMode, !pendingReleases.isEmpty, releasesDueAt <= .now else { return }
        // 没发成时隔一会儿再试，不在每次刷新后都马上重来
        releasesDueAt = .now + Self.holdRetry
        enqueue(L("正在用"), quiet: true) { client, store in
            for cook in store.pendingReleases {
                do {
                    try await client.releaseHolds(cook)
                } catch {
                    try Self.rethrowIfSessionIsGone(error)
                    // 服务器说不认识：没有可释放的，不再试
                    guard case APIError.server(let status, _, _) = error, 400..<500 ~= status else { return }
                }
                guard store.usesServer(client) else { return }
                store.pendingReleases.remove(cook)
                for id in store.stockUses.keys { store.stockUses[id]?.removeAll { $0.cookID == cook } }
                store.saveCookState()
            }
        }
    }

    /// 换空间、换账号、退出：进度不带过去，走之前去掉提示。没发成的 6 小时后自动消失。
    /// 之后这个登录或成员身份就不能用了（退出、离开空间）的，要等它发完；否则不用等
    @MainActor @discardableResult
    func releaseHoldsBeforeLeaving(_ client: APIClient) -> Task<Void, Never>? {
        let cooks = pendingReleases.union(cookSessions.filter { $0.holdsDueAt != nil }.map(\.cookID))
        guard !cooks.isEmpty else { return nil }
        return Task {
            for cook in cooks {
                do { try await client.releaseHolds(cook) } catch APIError.server { continue } catch { return }   // 连不上：不逐个等超时
            }
        }
    }

    /// 登录失效、空间没了、被取消：照常处理。其余的失败不打扰用户
    private static func rethrowIfSessionIsGone(_ error: Error) throws {
        switch error {
        case is CancellationError, APIError.sessionInvalid, APIError.server(_, "space_not_found", _): throw error
        default: return
        }
    }
}
