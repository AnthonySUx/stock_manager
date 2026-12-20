import SwiftUI

struct RestockSuggestion: Identifiable, Hashable {
    var id: UUID { item.id }
    let item: InventoryItem
    let qty: Double
    let reason: String
    let planDriven: Bool
    let daysLeft: Double
}

struct InventoryFilter: Equatable {
    var groups: Set<UUID> = []
    var owners: Set<String> = []        // member uuidString 或 "family"
    var locations: Set<String> = []
    var statuses: Set<StatusFilter> = []
    var isEmpty: Bool { groups.isEmpty && owners.isEmpty && locations.isEmpty && statuses.isEmpty }
    var count: Int { groups.count + owners.count + locations.count + statuses.count }
}

extension AppStore {

    // MARK: Expiry

    func effectiveExpiry(_ item: InventoryItem, calendar: Calendar = .current) -> Date? {
        var dates: [Date] = []
        if let e = item.expiry { dates.append(e) }
        if let o = item.openedAt, let d = item.daysAfterOpen, let after = calendar.date(byAdding: .day, value: d, to: o) { dates.append(after) }
        return dates.min()
    }

    func daysLeft(_ item: InventoryItem) -> Int? { effectiveExpiry(item)?.daysFromToday }

    func isExpired(_ item: InventoryItem) -> Bool { (daysLeft(item) ?? 1) < 0 }

    func isExpiringSoon(_ item: InventoryItem) -> Bool {
        guard let d = daysLeft(item) else { return false }
        return d >= 0 && d <= expiringDays
    }

    func expiryLabel(_ item: InventoryItem) -> String? { daysLeft(item).map(expiryText(days:)) }

    func expiryTone(_ item: InventoryItem) -> Color {
        guard let d = daysLeft(item) else { return Tone.inkSoft }
        if d < 0 { return Tone.expired }
        if d == 0 { return Tone.urgent }
        if d <= expiringDays { return Tone.soon }
        return Tone.fresh
    }

    /// 是否因为开封而提前到期
    func expiryDrivenByOpening(_ item: InventoryItem) -> Bool {
        guard let o = item.openedAt, let d = item.daysAfterOpen, let after = Calendar.current.date(byAdding: .day, value: d, to: o) else { return false }
        if let e = item.expiry { return after < e }
        return true
    }

    // MARK: Supply & restock prediction

    func daysOfSupply(_ item: InventoryItem) -> Double? {
        guard let daily = item.dailyUsage, daily > 0 else { return nil }
        return item.quantity / daily
    }

    func supplyText(_ days: Double) -> String {
        if days < 1 { return L("不到1天") }
        return L("约\(Int(days.rounded(.down)))天")
    }

    var daysUntilNextShopping: Int { max(0, nextShoppingDate.daysFromToday) }

    var nextShoppingLabel: String {
        let d = nextShoppingDate
        switch d.daysFromToday {
        case ..<0: return L("上次计划已过（\(d.monthDay)）")
        case 0: return L("今天")
        case 1: return L("明天")
        case 2: return L("后天")
        default: return d.monthDayWeek
        }
    }

    var shoppingAfterNext: Date {
        Calendar.current.date(byAdding: .day, value: shoppingIntervalDays, to: max(nextShoppingDate, .day(0))) ?? nextShoppingDate
    }

    /// 补货预测：剩余 ≤ 日均×阈值 → 建议补默认量；购物计划优先的，结合下次购物日提前提醒。
    func restockSuggestion(for item: InventoryItem) -> RestockSuggestion? {
        let unit = item.unit
        guard let daily = item.dailyUsage, daily > 0 else {
            if item.quantity <= 0 {
                return RestockSuggestion(item: item, qty: item.restockQty ?? 1, reason: L("已经用完了"), planDriven: false, daysLeft: 0)
            }
            return nil
        }
        let threshold = Double(item.thresholdDays ?? defaultThresholdDays)
        let left = item.quantity / daily
        let restock = item.restockQty ?? (daily * Double(shoppingIntervalDays)).rounded(.up)
        if item.quantity <= daily * threshold {
            let reason = item.quantity <= 0
                ? L("已经用完了，每天约用\(qtyText(daily, unit))")
                : L("每天约用\(qtyText(daily, unit))，还剩\(qtyText(item.quantity, unit))，\(supplyText(left))用完")
            return RestockSuggestion(item: item, qty: restock, reason: reason, planDriven: false, daysLeft: left)
        }
        if item.planPriority {
            let toNext = daysUntilNextShopping
            if left < Double(toNext + shoppingIntervalDays) {
                let reason = L("还够\(supplyText(left))，\(nextShoppingLabel)去购物。错过这次要等到\(shoppingAfterNext.monthDay)，那时早已用完")
                return RestockSuggestion(item: item, qty: restock, reason: reason, planDriven: true, daysLeft: left)
            }
        }
        return nil
    }

    func isLowStock(_ item: InventoryItem) -> Bool { restockSuggestion(for: item) != nil }

    /// 首页/购物页展示的建议：排除已忽略、已在清单里的
    var suggestions: [RestockSuggestion] {
        items.compactMap { restockSuggestion(for: $0) }
            .filter { s in
                !dismissedSuggestions.contains(s.item.id) &&
                !shopping.contains { !$0.isDone && ($0.linkedItemID == s.item.id || ingredientMatcher.sameIngredient($0.name, s.item.name)) }
            }
            .sorted { $0.daysLeft < $1.daysLeft }
    }

    // MARK: Status

    /// 互斥分类：每件物品只有一个状态
    func status(_ item: InventoryItem) -> StatusFilter {
        if isExpired(item) { return .expired }
        if isExpiringSoon(item) { return .expiringSoon }
        if isLowStock(item) { return .lowStock }
        return .normal
    }

    func matches(_ item: InventoryItem, status s: StatusFilter) -> Bool { status(item) == s }

    func count(_ status: StatusFilter) -> Int { items.filter { matches($0, status: status) }.count }

    /// 紧急度：已过期 > 今天 > 快过期 > 断货风险 > 其他
    func urgencyRank(_ item: InventoryItem) -> Double {
        if let d = daysLeft(item), d <= expiringDays { return Double(d) }
        if let s = restockSuggestion(for: item) { return 10 + s.daysLeft }
        if let d = daysLeft(item) { return 100 + Double(d) }
        return 10_000
    }

    /// 首页「即将过期」：还没过期、快到期的（不含已过期）
    var urgentItems: [InventoryItem] {
        items.filter { status($0) == .expiringSoon }.sorted { (daysLeft($0) ?? 0) < (daysLeft($1) ?? 0) }
    }

    /// 需要处理：已经过期的，过期最久的在前
    var expiredItems: [InventoryItem] {
        items.filter { status($0) == .expired }.sorted { (daysLeft($0) ?? 0) < (daysLeft($1) ?? 0) }
    }

    // MARK: Search & filter

    func searchMatches(_ item: InventoryItem, _ q: String) -> Bool {
        let q = q.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        let hay = [item.name, item.spec, categoryPath(item.subcategoryID), memberName(item.ownerID), item.location, item.note].joined(separator: " ").lowercased()
        return hay.contains(q) || ingredientMatcher.sameIngredient(item.name, q)
    }

    func filtered(search: String, filter: InventoryFilter) -> [InventoryItem] {
        items.filter { item in
            guard searchMatches(item, search) else { return false }
            if !filter.groups.isEmpty {
                guard let g = sub(item.subcategoryID)?.group.id, filter.groups.contains(g) else { return false }
            }
            if !filter.owners.isEmpty {
                let key = item.ownerID?.uuidString ?? "family"
                guard filter.owners.contains(key) else { return false }
            }
            if !filter.locations.isEmpty, !filter.locations.contains(item.location) { return false }
            if !filter.statuses.isEmpty, !filter.statuses.contains(where: { matches(item, status: $0) }) { return false }
            return true
        }
        .sorted { urgencyRank($0) == urgencyRank($1) ? $0.name < $1.name : urgencyRank($0) < urgencyRank($1) }
    }

    func filterLabel(owner key: String) -> String {
        key == "family" ? L("全家") : (members.first { $0.id.uuidString == key }?.name ?? L("成员"))
    }

    // MARK: CRUD

    func item(_ id: UUID) -> InventoryItem? { items.first { $0.id == id } }

    func remember(_ item: InventoryItem) {
        lastSubcategoryID = item.subcategoryID
        if !item.unit.isEmpty { lastUnit = item.unit }
        if !item.location.isEmpty { lastLocation = item.location }
        history.removeAll { $0.name == item.name }
        history.insert(HistoryEntry(name: item.name, unit: item.unit, subcategoryID: item.subcategoryID, location: item.location, lastQty: item.quantity), at: 0)
        if history.count > 30 { history.removeLast() }
    }

    func addItem(_ item: InventoryItem) {
        ensureLocation(item.location)
        items.append(item)
        remember(item)
        log(L("添加了 \(item.name) \(qtyText(item.quantity, item.unit))"), symbol: "plus.circle")
    }

    func updateItem(_ item: InventoryItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        var it = item
        it.updatedBy = meID
        it.updatedAt = .now
        ensureLocation(it.location)
        items[i] = it
        remember(it)
    }

    func mergeInto(_ id: UUID, qty: Double, expiry: Date?) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].quantity += qty
        if let expiry { items[i].expiry = expiry }
        items[i].updatedBy = meID
        items[i].updatedAt = .now
        log(L("给 \(items[i].name) 补了 \(qtyText(qty, items[i].unit))"), symbol: "arrow.down.circle")
    }

    func deleteItem(_ id: UUID, undoable: Bool = true) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items.remove(at: i)
        log(L("删除了 \(removed.name)"), symbol: "trash")
        if undoable {
            showToast(L("已删除 \(removed.name)"), symbol: "trash", action: ToastAction(label: L("撤销")) { [weak self] in
                guard let self else { return }
                // 账号模式：从最近删除恢复同一件（#208）
                if self.undoDeleteFromTrash(.item, removed.id, name: removed.name) { return }
                // 走 commit：连服务器时撤销 = 重新建一件
                self.commit("撤销", toast: nil) { self.items.insert(removed, at: min(i, self.items.count)) }
            })
        }
    }

    /// 入库时保质期的推算值：同名库存上次的保鲜天数 > 分类设的默认保质期 > 按分类的常见天数。给人确认，不是定论
    func estimatedExpiry(for name: String, existing: InventoryItem?, subcategoryID: UUID? = nil) -> (date: Date, hint: String)? {
        if let e = existing, let exp = e.expiry {
            let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: e.createdAt), to: exp).day ?? 0
            if days > 0 { return (Date.day(days), L("按上次买的\(e.name)能放 \(days) 天推算，核对一下包装")) }
        }
        if let id = subcategoryID ?? existing?.subcategoryID ?? guessSubcategory(for: name), let s = sub(id)?.sub, let d = s.shelfDays {
            return (Date.day(d), L("按「\(s.name)」的默认保质期 \(d) 天推算，核对一下包装"))
        }
        if let d = AIParser.defaultDays(name) {
            return (Date.day(d), L("按\(ingredientMatcher.guessSubcategoryName(name) ?? "同类")一般放 \(d) 天推算，核对一下包装"))
        }
        return nil
    }

    /// 过期物品了结：从库存里拿掉，可撤销
    func discardExpired(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items.remove(at: i)
        log(L("扔掉了过期的 \(removed.name)"), symbol: "trash")
        showToast(L("已扔掉 \(removed.name)"), symbol: "trash", action: ToastAction(label: L("撤销")) { [weak self] in
            guard let self else { return }
            if self.undoDeleteFromTrash(.item, removed.id, name: removed.name) { return }
            self.commit("撤销", toast: nil) { self.items.insert(removed, at: min(i, self.items.count)) }
        })
    }

    /// 日期记错了：改保质期（和开封日），改完按新日期重新归类
    func fixExpiry(_ id: UUID, expiry: Date?, openedAt: Date?) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].expiry = expiry
        if items[i].openedAt != nil { items[i].openedAt = openedAt }
        items[i].updatedBy = meID
        items[i].updatedAt = .now
        log(L("改了 \(items[i].name) 的保质期"), symbol: "calendar")
    }

    func consume(_ id: UUID, amount: Double) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].quantity = max(0, items[i].quantity - amount)
        items[i].updatedBy = meID
        items[i].updatedAt = .now
        log(L("用掉了 \(items[i].name) \(qtyText(amount, items[i].unit))"), symbol: "minus.circle")
    }

    func saveConsumption(_ item: InventoryItem, amount: Double, addToList: Bool) -> Bool {
        let shouldRestock = addToList && amount >= item.quantity
        let companion = isServerMode && shouldRestock ? pendingShoppingAddition(
            name: item.name, qty: item.restockQty, unit: item.unit, source: .restock, linkedItemID: item.id, silent: true
        ) : nil
        let saved = commit("消耗", toast: L("已记下：用掉 \(qtyText(amount, item.unit))")) {
            self.consume(item.id, amount: amount)
            if let companion { self.shopping.insert(companion, at: 0) }
        }
        if saved, !isServerMode, shouldRestock {
            addToShopping(name: item.name, qty: item.restockQty, unit: item.unit, source: .restock, linkedItemID: item.id, silent: true)
        }
        return saved
    }

    /// 同名（宽容匹配）的现有库存，用于防重复和合并
    func existingItem(named name: String, unit: String? = nil, newest: Bool = false) -> InventoryItem? {
        let c = ingredientMatcher.canonical(name)
        func matches(_ other: InventoryItem) -> Bool {
            let oc = ingredientMatcher.canonical(other.name, spec: other.spec)
            guard oc.base == c.base, oc.form == c.form || Matcher.normalize(other.name) == Matcher.normalize(name) else { return false }
            if let unit, !unit.isEmpty { return Matcher.sameUnit(unit, other.unit) }
            return true
        }
        guard newest else { return items.first(where: matches) }
        // 服务器时间戳可能相同，用记录 ID 打破平局，避免刷新后换了参考批次。
        return items.lazy.filter(matches).max { a, b in
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            return a.id.uuidString < b.id.uuidString
        }
    }

    func guessSubcategory(for name: String) -> UUID? {
        if let h = history.first(where: { $0.name == name }) { return h.subcategoryID }
        if let n = ingredientMatcher.guessSubcategoryName(name), let id = subID(named: n) { return id }
        return nil
    }

    /// 能用到这件食材的菜
    func recipes(using item: InventoryItem) -> [Recipe] {
        guard entersRecipes(item) else { return [] }
        let c = ingredientMatcher.canonical(item.name, spec: item.spec)
        return recipes.filter { r in r.ingredients.contains { ingredientMatcher.canonical($0).base == c.base } }
    }
}

// MARK: - 存放位置管理

extension AppStore {
    func itemCount(at location: String) -> Int { items.filter { $0.location == location }.count }

    func ensureLocation(_ raw: String) {
        let l = raw.trimmingCharacters(in: .whitespaces)
        guard !l.isEmpty, !managedLocations.contains(l) else { return }
        managedLocations.append(l)
    }

    /// 新增；重名返回错误文案
    func addLocation(_ raw: String) -> String? {
        let l = raw.trimmingCharacters(in: .whitespaces)
        if l.isEmpty { return L("填一个位置名") }
        if managedLocations.contains(l) { return L("已经有「\(l)」了") }
        managedLocations.append(l)
        log(L("新增了存放位置「\(l)」"), symbol: "mappin.and.ellipse")
        return nil
    }

    /// 改名：所有用这个位置的物品、表单记忆、历史一起改。改成已有的名字 = 合并。
    func renameLocation(_ old: String, to raw: String) -> String? {
        let new = raw.trimmingCharacters(in: .whitespaces)
        if new.isEmpty { return L("填一个位置名") }
        if new == old { return nil }
        let n = itemCount(at: old)
        if let i = managedLocations.firstIndex(of: old) {
            if managedLocations.contains(new) { managedLocations.remove(at: i) } else { managedLocations[i] = new }
        } else { ensureLocation(new) }
        for i in items.indices where items[i].location == old { items[i].location = new }
        for i in history.indices where history[i].location == old { history[i].location = new }
        if lastLocation == old { lastLocation = new }
        log(L("把位置「\(old)」改名为「\(new)」") + (n > 0 ? L("，\(n) 件物品已跟着改") : ""), symbol: "pencil")
        return nil
    }

    /// 删除：在用的物品必须先指定去处（另一个位置，或 "" = 清空位置）
    func deleteLocation(_ name: String, moveTo target: String) {
        let n = itemCount(at: name)
        managedLocations.removeAll { $0 == name }
        for i in items.indices where items[i].location == name { items[i].location = target }
        for i in history.indices where history[i].location == name { history[i].location = target }
        if lastLocation == name { lastLocation = target.isEmpty ? (managedLocations.first ?? "") : target }
        let tail = n == 0 ? "" : (target.isEmpty ? L("，\(n) 件物品的位置已清空") : L("，\(n) 件物品移到了「\(target)」"))
        log(L("删除了存放位置「\(name)」") + tail, symbol: "trash")
    }

    func moveLocation(from: IndexSet, to: Int) { managedLocations.move(fromOffsets: from, toOffset: to) }
}
