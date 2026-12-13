import SwiftUI

/// 烹饪进度：从「确认扣库存」开始，到用户明确点「完成这顿饭 / 完成」或「放弃」为止。
/// 中途关掉 = 暂停：做好的菜保持做好，没做的保持没做，扣过的库存不回滚；首页「接着做」里可以继续。
/// 连服务器时进度和计时存在这台设备上（`CookStateStore`），App 被杀掉后重开还在。
struct CookSession: Identifiable, Hashable, Codable {
    var id: String { key }
    private(set) var key: String
    let title: String
    let meal: MealSlot?
    /// 从餐计划里哪顿饭开始做的（#115）。旧版本存下的进度没有，按 meal 找今天那一餐
    var mealID: UUID?
    var recipeIDs: [UUID]
    /// 和 recipeIDs 一一对应：这道菜在餐计划里的条目（单做一道、不在菜单里的为 nil）
    var entryIDs: [UUID?]
    var dish = 0
    var step = 0
    var done: Set<UUID> = []
    var deducted: Bool
    /// 扣库存时已经给服务器发过做饭记录的菜，做好时不再重复记
    var recorded: Set<UUID>
    var startedAt: Date = .now
    var updatedAt: Date = .now
    /// 每道菜的食材清单里勾掉了哪几样（按食材 id）
    var checkedIngredients: [UUID: Set<UUID>] = [:]

    var isMeal: Bool { meal != nil }
    var allDone: Bool { recipeIDs.allSatisfy { done.contains($0) } }

    static func key(meal id: UUID) -> String { "meal:\(id.uuidString)" }

    /// 这台设备上新建的饭和菜换成服务器的 id（重开 App 后餐计划里只有服务器的 id）
    func remapped(_ created: [UUID: Int]) -> CookSession {
        var s = self
        if let old = mealID, let b = created[old] {
            let new = RemoteID.uuid(.meal, b)
            s.mealID = new
            if key == Self.key(meal: old) { s.key = Self.key(meal: new) }
        }
        s.entryIDs = entryIDs.map { id in id.map { created[$0].map { RemoteID.uuid(.mealEntry, $0) } ?? $0 } }
        return s
    }
    static func key(_ recipeID: UUID) -> String { "dish:\(recipeID.uuidString)" }

    init(key: String, title: String, meal: MealSlot?, mealID: UUID? = nil, recipeIDs: [UUID], entryIDs: [UUID?], deducted: Bool) {
        self.key = key; self.title = title; self.meal = meal; self.mealID = mealID
        self.recipeIDs = recipeIDs; self.entryIDs = entryIDs; self.deducted = deducted
        recorded = deducted ? Set(recipeIDs) : []
    }

    // 旧版本存下的进度没有 checkedIngredients：解码时给默认值
    private enum CodingKeys: String, CodingKey {
        case key, title, meal, mealID, recipeIDs, entryIDs, dish, step, done, deducted, recorded, startedAt, updatedAt, checkedIngredients
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        title = try c.decode(String.self, forKey: .title)
        meal = try c.decodeIfPresent(MealSlot.self, forKey: .meal)
        mealID = try c.decodeIfPresent(UUID.self, forKey: .mealID)
        recipeIDs = try c.decode([UUID].self, forKey: .recipeIDs)
        entryIDs = try c.decode([UUID?].self, forKey: .entryIDs)
        dish = try c.decodeIfPresent(Int.self, forKey: .dish) ?? 0
        step = try c.decodeIfPresent(Int.self, forKey: .step) ?? 0
        done = try c.decodeIfPresent(Set<UUID>.self, forKey: .done) ?? []
        deducted = try c.decodeIfPresent(Bool.self, forKey: .deducted) ?? false
        recorded = try c.decodeIfPresent(Set<UUID>.self, forKey: .recorded) ?? (deducted ? Set(recipeIDs) : [])
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt) ?? .now
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .now
        checkedIngredients = try c.decodeIfPresent([UUID: Set<UUID>].self, forKey: .checkedIngredients) ?? [:]
    }
}

extension AppStore {

    func cookSession(_ key: String) -> CookSession? { cookSessions.first { $0.key == key } }
    func cookSession(forMeal id: UUID) -> CookSession? { cookSession(CookSession.key(meal: id)) }

    /// 这次做饭里的菜（按加进来的顺序；找不到的菜谱跳过）
    func sessionRecipes(_ key: String) -> [Recipe] {
        cookSession(key)?.recipeIDs.compactMap { recipe($0) } ?? []
    }

    func startCookSession(key: String, title: String, meal: MealSlot?, mealID: UUID? = nil, recipeIDs: [UUID], entryIDs: [UUID?], deducted: Bool) {
        cancelCookTimers(key)
        cookSessions.removeAll { $0.key == key }
        cookSessions.append(CookSession(key: key, title: title, meal: meal, mealID: mealID, recipeIDs: recipeIDs, entryIDs: entryIDs, deducted: deducted))
        saveCookState()
    }

    /// 翻步骤时记下进度（退出后回来停在原处）
    func saveCookProgress(_ key: String, dish: Int, step: Int) {
        guard let i = cookSessions.firstIndex(where: { $0.key == key }) else { return }
        cookSessions[i].dish = dish
        cookSessions[i].step = step
        cookSessions[i].updatedAt = .now
        saveCookState()
    }

    /// 食材清单里勾一样 / 取消
    func toggleCookIngredient(_ key: String, recipeID: UUID, ingredientID: UUID) {
        guard let i = cookSessions.firstIndex(where: { $0.key == key }) else { return }
        var set = cookSessions[i].checkedIngredients[recipeID] ?? []
        if set.contains(ingredientID) { set.remove(ingredientID) } else { set.insert(ingredientID) }
        cookSessions[i].checkedIngredients[recipeID] = set
        saveCookState()
    }

    /// 做着做着临时加一道：先按这道菜扣库存（连服务器时记一次做饭），再排到最后
    func addDishToCook(_ key: String, recipeID: UUID, deductions: [Deduction], addToShopping: [ShoppingItem]) {
        guard let i = cookSessions.firstIndex(where: { $0.key == key }),
              !cookSessions[i].recipeIDs.contains(recipeID), let r = recipe(recipeID) else { return }
        // 这道菜本来就在这顿饭里（开始时没选上）：算这顿饭的，带上 meal_id，做好时也在餐计划里标上
        let meal = cookSessions[i].mealID.flatMap { plannedMeal($0) }.flatMap { $0.isPlanned ? $0 : nil }
        let entry = meal?.dishes.first { d in
            d.recipeID == recipeID && !d.isCooked && !cookSessions[i].entryIDs.contains(d.id)
        }
        if isServerMode, !deductions.isEmpty {
            MainActor.assumeIsolated { pushCook(recipeIDs: [recipeID], deductions: deductions, mealID: entry == nil ? nil : meal?.id) }
        }
        applyDeductions(deductions)
        for s in addToShopping { shopping.insert(s, at: 0) }
        cookSessions[i].recipeIDs.append(recipeID)
        cookSessions[i].entryIDs.append(entry?.id)
        if !deductions.isEmpty {
            cookSessions[i].deducted = true
            cookSessions[i].recorded.insert(recipeID)
        }
        cookSessions[i].updatedAt = .now
        saveCookState()
        log(L("在\(cookSessions[i].title)里加了「\(r.name)」，扣减 \(deductions.count) 项家庭库存"), symbol: "plus.circle")
    }

    /// 这一道做好了：菜单里标做好，其余不动
    func markDishDone(_ key: String, recipeID: UUID) {
        guard let i = cookSessions.firstIndex(where: { $0.key == key }),
              let idx = cookSessions[i].recipeIDs.firstIndex(of: recipeID) else { return }
        cookSessions[i].done.insert(recipeID)
        cookSessions[i].updatedAt = .now
        cookHistory[recipeID] = .now
        if let eid = cookSessions[i].entryIDs[idx] {
            // 没扣库存时服务器还没有这次做饭，补记一次，收尾刷新后才不会变回没做
            if isServerMode, !cookSessions[i].recorded.contains(recipeID), dish(eid)?.isCooked == false,
               let meal = mealContaining(eid), meal.isPlanned {
                cookSessions[i].recorded.insert(recipeID)
                MainActor.assumeIsolated { recordPlannedCook(recipeID, mealID: meal.id) }
            }
            markMealDishCooked(eid)
        }
        saveCookState()
        if let r = recipe(recipeID) { log(L("做好了「\(r.name)」"), symbol: "checkmark.circle") }
    }

    /// 明确收尾：这一餐（这一道）结束，入口消失，计时一并取消。还没标的菜一并算做好
    func finishCook(_ key: String) {
        guard let s = cookSession(key) else { return }
        for rid in s.recipeIDs where !s.done.contains(rid) { markDishDone(key, recipeID: rid) }
        cancelCookTimers(key)
        cookSessions.removeAll { $0.key == key }
        saveCookState()
        log(L("做完了\(s.title)"), symbol: "flame")
    }

    /// 放弃：结束进度，计时一并取消。没做的菜留在菜单里（还能再做），扣过的库存不回滚
    func abandonCook(_ key: String) {
        guard let s = cookSession(key) else { return }
        cancelCookTimers(key)
        cookSessions.removeAll { $0.key == key }
        saveCookState()
        let left = s.recipeIDs.filter { !s.done.contains($0) }.count
        showToast(left > 0 ? L("已结束「\(s.title)」，没做的 \(left) 道还在菜单里") : L("已结束「\(s.title)」"), symbol: "stop.circle")
    }

    /// 回到烹饪：打开原来的弹窗，停在原来的步骤
    func resumeCook(_ s: CookSession) {
        if let id = s.mealID ?? s.meal.flatMap({ todayMealToCook($0)?.id }) { sheet = .cookMeal(id) }
        else if let rid = s.recipeIDs.first { sheet = .cook(rid, s.entryIDs.first ?? nil) }
    }
}
