import SwiftUI

/// 确认过的一样食材和用量（库存单位）
struct CookAmount: Hashable, Codable {
    var itemID: UUID
    /// 做到一半时这样可能已经被用完、不在库存里了：名字先存下，提示里才说得清
    var name: String
    var amount: Double
    /// 确认时的库存单位。做到一半单位可能被家人改掉，扣之前要对一下。nil = 没记单位，按现在的单位算
    var unit: String?
}

/// 这次做饭里的一份菜。同一道菜在一顿里出现两次就是两份，做好没有、用多少都各记各的
struct CookPortion: Identifiable, Hashable, Codable {
    var id = UUID()
    let recipeID: UUID
    /// 这次做饭里的第几道（从 0 开始），定下就不变：前面的菜丢掉了也不重排，服务器靠它认是哪一份（#282）
    var index: Int?
    /// 在餐计划里的条目（单做一道、不在菜单里的为 nil）
    var entryID: UUID?
    /// 从哪顿打算做的饭里做的：做好时带上，服务器才算这顿饭里的这道做过
    var mealID: UUID?
    var done = false
    /// 已经给服务器发过做饭记录，不再发第二次。旧版本开始做时就扣了库存、发了记录，也在这里
    var recorded = false
    /// 开始做时确认的用量，做好时才扣。nil = 「不扣库存，只看步骤」
    var amounts: [CookAmount]?
    /// 加这道菜时写的笔记
    var note: String?
    /// 食材清单里勾掉了哪几样（按食材 id）
    var checked: Set<UUID> = []
    /// 翻到过的最后一步（从 0 开始）
    var reached = 0

    /// 真的动手了：翻过第一步，或者勾过食材
    var started: Bool { reached > 0 || !checked.isEmpty }
    /// 确认过用量、还没扣
    var pendingAmounts: [CookAmount] { done || recorded ? [] : amounts ?? [] }
}

/// 烹饪进度：从确认用量开始，到用户明确点「完成这顿饭 / 完成」或「放弃」为止。
/// 开始时不扣库存；每道菜点「这道做好了」时才扣它自己那份，同时记做过（#273）。
/// 中途关掉 = 暂停：做好的菜保持做好，没做的保持没做，确认过的用量还在；首页「接着做」里可以继续。
/// 连服务器时进度和计时存在这台设备上（`CookStateStore`），App 被杀掉后重开还在。
struct CookSession: Identifiable, Hashable, Codable {
    var id: String { key }
    private(set) var key: String
    /// 服务器上认这次做饭用的 id（#282）
    private(set) var cookID = UUID()
    /// 什么时候再告诉服务器一次正在用多少。nil = 还没说过
    var holdsDueAt: Date?
    let title: String
    let meal: MealSlot?
    /// 从餐计划里哪顿饭开始做的（#115）。旧版本存下的进度没有，按 meal 找今天那一餐
    var mealID: UUID?
    var portions: [CookPortion]
    var dish = 0
    var step = 0
    /// 开始时写的笔记：跟着第一道做好的菜记到服务器，只用一次
    var note: String?
    var startedAt: Date = .now
    var updatedAt: Date = .now

    var isMeal: Bool { meal != nil }
    var recipeIDs: [UUID] { portions.map(\.recipeID) }
    var entryIDs: [UUID?] { portions.map(\.entryID) }
    var doneCount: Int { portions.filter(\.done).count }
    var allDone: Bool { portions.allSatisfy(\.done) }

    static func key(meal id: UUID) -> String { "meal:\(id.uuidString)" }
    static func key(_ recipeID: UUID) -> String { "dish:\(recipeID.uuidString)" }

    /// 进度里用到的、可能是这台设备上新建的 id（饭、菜、库存）
    var localIDs: [UUID] {
        [mealID].compactMap { $0 } + portions.flatMap { p in
            [p.entryID, p.mealID].compactMap { $0 } + (p.amounts ?? []).map(\.itemID)
        }
    }

    /// 这台设备上新建的饭、菜和库存换成服务器的 id（重开 App 后只有服务器的 id）
    func remapped(_ created: [UUID: Int]) -> CookSession {
        func new(_ id: UUID, _ kind: RemoteID.Kind) -> UUID { created[id].map { RemoteID.uuid(kind, $0) } ?? id }
        var s = self
        if let old = mealID, created[old] != nil {
            s.mealID = new(old, .meal)
            if key == Self.key(meal: old) { s.key = Self.key(meal: new(old, .meal)) }
        }
        for i in s.portions.indices {
            s.portions[i].entryID = portions[i].entryID.map { new($0, .mealEntry) }
            s.portions[i].mealID = portions[i].mealID.map { new($0, .meal) }
            s.portions[i].amounts = portions[i].amounts?.map { a in var a = a; a.itemID = new(a.itemID, .item); return a }
        }
        return s
    }

    init(key: String, title: String, meal: MealSlot?, mealID: UUID? = nil, portions: [CookPortion], note: String? = nil) {
        self.key = key; self.title = title; self.meal = meal; self.mealID = mealID
        self.portions = portions; self.note = note
        numberPortions()
    }

    mutating func append(_ portion: CookPortion) {
        portions.append(portion)
        numberPortions()
    }

    /// 给还没有编号的菜编号，已有的不动
    private mutating func numberPortions() {
        var next = (portions.compactMap(\.index).max() ?? -1) + 1
        for i in portions.indices where portions[i].index == nil {
            portions[i].index = next
            next += 1
        }
    }

    private enum CodingKeys: String, CodingKey { case key, cookID, holdsDueAt, title, meal, mealID, portions, dish, step, note, startedAt, updatedAt }
    /// #273 以前存下的进度：按菜谱 id 记，扣库存在开始时就做完了
    private enum OldKeys: String, CodingKey { case recipeIDs, entryIDs, done, deducted, recorded, checkedIngredients }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        cookID = try c.decodeIfPresent(UUID.self, forKey: .cookID) ?? UUID()
        holdsDueAt = try c.decodeIfPresent(Date.self, forKey: .holdsDueAt)
        title = try c.decode(String.self, forKey: .title)
        meal = try c.decodeIfPresent(MealSlot.self, forKey: .meal)
        mealID = try c.decodeIfPresent(UUID.self, forKey: .mealID)
        dish = try c.decodeIfPresent(Int.self, forKey: .dish) ?? 0
        step = try c.decodeIfPresent(Int.self, forKey: .step) ?? 0
        note = try c.decodeIfPresent(String.self, forKey: .note)
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt) ?? .now
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .now
        if let saved = try c.decodeIfPresent([CookPortion].self, forKey: .portions) {
            portions = saved
            numberPortions()
            return
        }
        // 旧进度：已经扣过的菜都在 recorded 里，照样记成「发过」，做好时不会再扣一次
        let old = try decoder.container(keyedBy: OldKeys.self)
        let recipeIDs = try old.decode([UUID].self, forKey: .recipeIDs)
        let entryIDs = try old.decode([UUID?].self, forKey: .entryIDs)
        let done = try old.decodeIfPresent(Set<UUID>.self, forKey: .done) ?? []
        let deducted = try old.decodeIfPresent(Bool.self, forKey: .deducted) ?? false
        let recorded = try old.decodeIfPresent(Set<UUID>.self, forKey: .recorded) ?? (deducted ? Set(recipeIDs) : [])
        let checked = try old.decodeIfPresent([UUID: Set<UUID>].self, forKey: .checkedIngredients) ?? [:]
        let at = (dish: dish, step: step)
        portions = recipeIDs.enumerated().map { i, rid in
            CookPortion(recipeID: rid, entryID: entryIDs.indices.contains(i) ? entryIDs[i] : nil,
                        done: done.contains(rid), recorded: recorded.contains(rid), checked: checked[rid] ?? [],
                        reached: i == at.dish ? at.step : 0)
        }
        numberPortions()
    }
}

/// 做饭页上的一份菜：哪一份 + 菜谱
struct SessionDish: Identifiable {
    let id: UUID
    let recipe: Recipe
}

extension AppStore {

    func cookSession(_ key: String) -> CookSession? { cookSessions.first { $0.key == key } }
    func cookSession(forMeal id: UUID) -> CookSession? { cookSession(CookSession.key(meal: id)) }

    /// 这次做饭里的菜（按加进来的顺序；找不到的菜谱跳过）
    func sessionDishes(_ key: String) -> [SessionDish] {
        cookSession(key)?.portions.compactMap { p in recipe(p.recipeID).map { SessionDish(id: p.id, recipe: $0) } } ?? []
    }

    /// 开始做：只把确认过的用量按每一份菜存下，不扣库存、不发请求。
    /// deductions 为空 = 「不扣库存，只看步骤」。不知道归哪道菜的算在第一道
    func startCookSession(key: String, title: String, meal: MealSlot?, mealID: UUID? = nil, recipeIDs: [UUID], entryIDs: [UUID?],
                          deductions: [Deduction] = []) {
        let note = takeCookNote()
        endCook(key)
        var portions = zip(recipeIDs, entryIDs).map { rid, eid in
            CookPortion(recipeID: rid, entryID: eid, mealID: plannedMealID(of: eid), amounts: deductions.isEmpty ? nil : [])
        }
        for d in deductions {
            let same = portions.indices.filter { portions[$0].recipeID == d.recipeID }
            guard let i = same.indices.contains(d.occurrence) ? same[d.occurrence] : portions.indices.first else { continue }
            portions[i].amounts = Self.adding(d, to: portions[i].amounts ?? [], item: item(d.itemID))
        }
        cookSessions.append(CookSession(key: key, title: title, meal: meal, mealID: mealID, portions: portions,
                                        note: deductions.isEmpty ? nil : note))
        saveCookState()
        MainActor.assumeIsolated { pushHolds(key) }
    }

    /// 同一份库存只留一条：一个做饭请求里不能出现两次
    private static func adding(_ d: Deduction, to list: [CookAmount], item: InventoryItem?) -> [CookAmount] {
        var list = list
        if let i = list.firstIndex(where: { $0.itemID == d.itemID }) { list[i].amount += d.amount }
        else { list.append(CookAmount(itemID: d.itemID, name: item?.name ?? "", amount: d.amount, unit: item?.unit)) }
        return list
    }

    private func plannedMealID(of entryID: UUID?) -> UUID? {
        entryID.flatMap(mealContaining).flatMap { $0.isPlanned ? $0.id : nil }
    }

    /// 扣减页上写的笔记，取一次就清掉
    private func takeCookNote() -> String? {
        defer { cookNote = "" }
        return cookNote.isEmpty ? nil : cookNote
    }

    /// 翻步骤时记下进度（退出后回来停在原处）
    func saveCookProgress(_ key: String, dish: Int, step: Int) {
        guard let i = cookSessions.firstIndex(where: { $0.key == key }) else { return }
        cookSessions[i].dish = dish
        cookSessions[i].step = step
        if cookSessions[i].portions.indices.contains(dish) {
            cookSessions[i].portions[dish].reached = max(cookSessions[i].portions[dish].reached, step)
        }
        cookSessions[i].updatedAt = .now
        saveCookState()
        MainActor.assumeIsolated { renewHolds(key) }
    }

    /// 食材清单里勾一样 / 取消
    func toggleCookIngredient(_ key: String, portionID: UUID, ingredientID: UUID) {
        guard let i = cookSessions.firstIndex(where: { $0.key == key }),
              let p = cookSessions[i].portions.firstIndex(where: { $0.id == portionID }) else { return }
        cookSessions[i].portions[p].checked.formSymmetricDifference([ingredientID])
        saveCookState()
    }

    /// 做着做着临时加一道：用量确认好存下，排到最后；和别的菜一样，做好时才扣
    func addDishToCook(_ key: String, recipeID: UUID, deductions: [Deduction], addToShopping: [ShoppingItem]) {
        let note = takeCookNote()
        guard let i = cookSessions.firstIndex(where: { $0.key == key }),
              !cookSessions[i].recipeIDs.contains(recipeID), let r = recipe(recipeID) else { return }
        // 这道菜本来就在这顿饭里（开始时没选上）：算这顿饭的，带上 meal_id，做好时也在餐计划里标上
        let meal = cookSessions[i].mealID.flatMap { plannedMeal($0) }.flatMap { $0.isPlanned ? $0 : nil }
        let entry = meal?.dishes.first { d in
            d.recipeID == recipeID && !d.isCooked && !cookSessions[i].entryIDs.contains(d.id)
        }
        for s in addToShopping { shopping.insert(s, at: 0) }
        var portion = CookPortion(recipeID: recipeID, entryID: entry?.id, mealID: entry == nil ? nil : meal?.id)
        if !deductions.isEmpty {
            portion.amounts = deductions.reduce([]) { Self.adding($1, to: $0, item: item($1.itemID)) }
            portion.note = note
        }
        cookSessions[i].append(portion)
        cookSessions[i].updatedAt = .now
        saveCookState()
        if !deductions.isEmpty { MainActor.assumeIsolated { pushHolds(key) } }
        log(L("在\(cookSessions[i].title)里加了「\(r.name)」"), symbol: "plus.circle")
    }

    /// 这一份做好了：扣它自己确认过的用量、记一次做过、菜单里标做好，三件事一起。其余的菜不动
    func markDishDone(_ key: String, portionID: UUID) { finishPortions(key, [portionID]) }

    private func finishPortions(_ key: String, _ ids: [UUID]) {
        guard let i = cookSessions.firstIndex(where: { $0.key == key }) else { return }
        var jobs: [CookJob] = []
        var unitChanged: [CookAmount] = []
        for id in ids {
            guard let p = cookSessions[i].portions.firstIndex(where: { $0.id == id && !$0.done }) else { continue }
            let portion = cookSessions[i].portions[p]
            let name = recipe(portion.recipeID)?.name ?? ""
            let amounts = portion.pendingAmounts.compactMap(inCurrentUnit)
            unitChanged += portion.pendingAmounts.filter { inCurrentUnit($0) == nil }
            cookSessions[i].portions[p].done = true
            cookSessions[i].updatedAt = .now
            cookHistory[portion.recipeID] = .now
            if !portion.recorded {
                // 餐计划里的那顿：别人已经做完或跳过了就不带；翻页、刷新后本机暂时没有这顿时照带，服务器会判断
                // 旧进度里没记是哪顿，按菜单条目找
                let mealID = (portion.mealID ?? plannedMealID(of: portion.entryID)).flatMap { id in plannedMeal(id).map { $0.isPlanned ? id : nil } ?? id }
                if portion.amounts != nil {
                    cookSessions[i].portions[p].recorded = true
                    applyDeductions(amounts.map { Deduction(itemID: $0.itemID, amount: $0.amount) })
                    // 开始时写的笔记跟着第一道做好的菜走
                    let note = portion.note ?? cookSessions[i].note
                    if portion.note == nil { cookSessions[i].note = nil }
                    jobs.append(CookJob(recipeID: portion.recipeID, name: name, amounts: amounts, note: note, mealID: mealID,
                                        cookID: cookSessions[i].cookID, dishIndex: portion.index))
                } else if isServerMode, let mealID, let eid = portion.entryID, dish(eid)?.isCooked != true {
                    // 没扣库存：只记做过，收尾刷新后才不会变回没做
                    cookSessions[i].portions[p].recorded = true
                    MainActor.assumeIsolated { recordPlannedCook(portion.recipeID, mealID: mealID) }
                }
            }
            if let eid = portion.entryID { markMealDishCooked(eid) }
            if !name.isEmpty {
                log(amounts.isEmpty ? L("做好了「\(name)」") : L("做好了「\(name)」，扣减 \(amounts.count) 项家庭库存"), symbol: "checkmark.circle")
            }
        }
        saveCookState()
        MainActor.assumeIsolated {
            if isServerMode, !jobs.isEmpty { pushCook(jobs, unitChanged: unitChanged) } else { reportUnitChanged(unitChanged) }
        }
    }

    /// 明确收尾：这一餐（这一道）结束，入口消失，计时一并取消。还没标的菜逐道算做好，该扣的一起扣
    func finishCook(_ key: String) {
        guard let s = cookSession(key) else { return }
        finishPortions(key, s.portions.map(\.id))
        endCook(key)
        log(L("做完了\(s.title)"), symbol: "flame")
    }

    private func endCook(_ key: String) {
        cancelCookTimers(key)
        let ended = cookSession(key)
        cookSessions.removeAll { $0.key == key }
        saveCookState()
        if let ended { MainActor.assumeIsolated { releaseHolds(of: ended) } }
    }

    // MARK: 放弃

    /// 放弃前要问「食材用掉了吗」的菜：确认过用量、动手了、没做好。做好的已经扣过；没动手的、只看步骤的不用问
    func portionsToAskAbout(_ key: String) -> [CookPortion] {
        cookSession(key)?.portions.filter { $0.started && !$0.pendingAmounts.isEmpty } ?? []
    }

    /// 放弃：结束进度，计时一并取消，不扣库存。没做的菜留在菜单里（还能再做），做好的菜扣过的不回滚
    func abandonCook(_ key: String) {
        guard let s = cookSession(key) else { return }
        endCook(key)
        let left = s.portions.count - s.doneCount
        showToast(left > 0 ? L("已结束「\(s.title)」，没做的 \(left) 道还在菜单里") : L("已结束「\(s.title)」"), symbol: "stop.circle")
    }

    /// 放弃时说「用掉了」：扣库存页上预填的几行。同一份库存合成一行，不超过现在有的；已经没有的不列
    func abandonedLines(_ key: String) -> [DeductLine] {
        var lines: [DeductLine] = []
        // 单位被改过、换算不了的：按原来确认的量估一个，估不出就让用户选
        var changed: [UUID: [PrepUse]] = [:]
        let portions = portionsToAskAbout(key)
        for a in portions.flatMap(\.pendingAmounts) where inCurrentUnit(a) == nil {
            if let i = itemIndex(a.itemID) { changed[items[i].id] = [] }
        }
        for p in portions {
            let dish = recipe(p.recipeID)?.name ?? ""
            for saved in p.pendingAmounts {
                guard let i = itemIndex(saved.itemID), items[i].quantity > 0 else { continue }
                let it = items[i]
                if changed[it.id] != nil {
                    changed[it.id]?.append(PrepUse(recipeName: dish, ingredient: RecipeIngredient(name: it.name, amount: saved.amount, unit: saved.unit ?? it.unit)))
                    continue
                }
                guard let a = inCurrentUnit(saved) else { continue }
                let text = "\(dish) \(qtyText(a.amount, it.unit))"
                if let l = lines.firstIndex(where: { $0.itemID == it.id }) {
                    let total = min((lines[l].amount ?? 0) + a.amount, it.quantity)
                    lines[l].amount = total
                    lines[l].auto = total
                    lines[l].basis += " + " + text
                } else {
                    let amount = min(a.amount, it.quantity)
                    lines.append(DeductLine(id: it.id.uuidString, name: it.name, itemID: it.id, options: [], uses: [], auto: amount,
                                            basis: text, approximate: false, candidates: [], amount: amount, include: true, vagueOnly: false))
                }
            }
        }
        for it in items {
            guard let uses = changed[it.id], !uses.isEmpty else { continue }
            var l = CookPlanner.line(for: it, prep: PrepLine(id: it.id.uuidString, name: it.name, item: it, options: [], uses: uses),
                                     store: self, named: true)
            l.auto = l.auto.map { min($0, it.quantity) }
            l.amount = l.auto
            lines.append(l)
        }
        return lines
    }

    /// 放弃时说「用掉了」：只扣库存（逐件 consume），不算做过，然后结束
    @discardableResult
    func abandonCook(_ key: String, using deductions: [Deduction]) -> Bool {
        guard let s = cookSession(key) else { return false }
        guard !deductions.isEmpty else { abandonCook(key); return true }
        let count = Self.itemCount(deductions)
        let ok = commit("食材用掉了", toast: L("已结束「\(s.title)」，扣减 \(count) 项家庭库存")) {
            self.applyDeductions(deductions)
            self.log(L("没做完\(s.title)，扣减用掉的 \(count) 项家庭库存"), symbol: "stop.circle")
        }
        if ok { endCook(key) }
        return ok
    }

    // MARK: 库存

    /// 进度里记的库存现在在哪一行：这台设备上新建的，刷新后换成了服务器的 id
    func itemIndex(_ id: UUID) -> Int? {
        items.firstIndex { $0.id == id }
            ?? backendID(id, .item).flatMap { b in items.firstIndex { RemoteID.backendID($0.id, as: .item) == b } }
    }

    /// 确认过的用量换成这份库存现在的单位（家人可能把 500 克改成了 0.5 千克）。换算不了的返回 nil，不能照原数扣。
    /// 这份库存已经不在了：原样返回，由服务器说没扣成
    func inCurrentUnit(_ a: CookAmount) -> CookAmount? {
        guard let unit = a.unit, let i = itemIndex(a.itemID), items[i].unit != unit else { return a }
        guard let v = Matcher.convert(a.amount, from: unit, to: items[i].unit) else { return nil }
        var a = a
        a.amount = v
        a.unit = items[i].unit
        return a
    }

    /// 单位改过、没法照原数扣的几样：说清楚原来确认了多少，请用户自己改库存
    @MainActor
    func reportUnitChanged(_ amounts: [CookAmount]) {
        guard !amounts.isEmpty else { return }
        let names = amounts.map { "\($0.name) \(qtyText($0.amount, $0.unit ?? ""))" }.joined(separator: listSep)
        withAnimation(Motion.snappy) {
            banner = NetworkBanner(message: L("做饭时库存单位被改过，这些没有扣：\(names)。请手动修改库存数量"), retry: nil)
        }
    }

    /// 正在做的菜确认过、还没扣的量（按现在的库存 id）。再开一道时先留出来，否则同一份库存会被算两次。
    /// excluding：不算这一次做饭（放弃它时核对用掉多少）
    func reservedForCooking(excluding key: String? = nil) -> [UUID: Double] {
        var out: [UUID: Double] = [:]
        for a in cookSessions.filter({ $0.key != key }).flatMap(\.portions).flatMap(\.pendingAmounts).compactMap(inCurrentUnit) {
            if let i = itemIndex(a.itemID) { out[items[i].id, default: 0] += a.amount }
        }
        return out
    }

    /// 回到烹饪：打开原来的弹窗，停在原来的步骤
    func resumeCook(_ s: CookSession) {
        MainActor.assumeIsolated { renewHolds(s.key) }
        if let id = s.mealID ?? s.meal.flatMap({ todayMealToCook($0)?.id }) { sheet = .cookMeal(id) }
        else if let p = s.portions.first { sheet = .cook(p.recipeID, p.entryID) }
    }
}
