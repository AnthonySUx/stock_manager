import SwiftUI

/// 烹饪进度：从「确认扣库存」开始，到用户明确点「完成这顿饭 / 完成」或「放弃」为止。
/// 中途关掉 = 暂停：做好的菜保持做好，没做的保持没做，扣过的库存不回滚；首页「接着做」里可以继续。
struct CookSession: Identifiable, Hashable {
    var id: String { key }
    let key: String
    let title: String
    let meal: MealSlot?
    var recipeIDs: [UUID]
    /// 和 recipeIDs 一一对应：这道菜在今日菜单里的条目（单做一道、不在菜单里的为 nil）
    var entryIDs: [UUID?]
    var dish = 0
    var step = 0
    var done: Set<UUID> = []
    var deducted: Bool
    var startedAt: Date = .now
    var updatedAt: Date = .now

    var isMeal: Bool { meal != nil }
    var allDone: Bool { recipeIDs.allSatisfy { done.contains($0) } }

    static func key(_ meal: MealSlot) -> String { "meal:\(meal.rawValue)" }
    static func key(_ recipeID: UUID) -> String { "dish:\(recipeID.uuidString)" }
}

extension AppStore {

    func cookSession(_ key: String) -> CookSession? { cookSessions.first { $0.key == key } }
    func cookSession(for meal: MealSlot) -> CookSession? { cookSession(CookSession.key(meal)) }

    func startCookSession(key: String, title: String, meal: MealSlot?, recipeIDs: [UUID], entryIDs: [UUID?], deducted: Bool) {
        cookSessions.removeAll { $0.key == key }
        cookSessions.append(CookSession(key: key, title: title, meal: meal, recipeIDs: recipeIDs, entryIDs: entryIDs, deducted: deducted))
    }

    /// 翻步骤时记下进度（退出后回来停在原处）
    func saveCookProgress(_ key: String, dish: Int, step: Int) {
        guard let i = cookSessions.firstIndex(where: { $0.key == key }) else { return }
        cookSessions[i].dish = dish
        cookSessions[i].step = step
        cookSessions[i].updatedAt = .now
    }

    /// 这一道做好了：菜单里标做好，其余不动
    func markDishDone(_ key: String, recipeID: UUID) {
        guard let i = cookSessions.firstIndex(where: { $0.key == key }),
              let idx = cookSessions[i].recipeIDs.firstIndex(of: recipeID) else { return }
        cookSessions[i].done.insert(recipeID)
        cookSessions[i].updatedAt = .now
        cookHistory[recipeID] = .now
        if let eid = cookSessions[i].entryIDs[idx], let m = menu.firstIndex(where: { $0.id == eid }) {
            menu[m].status = .cooked(by: meID, at: .now)
        }
        if let r = recipe(recipeID) { log("做好了「\(r.name)」", symbol: "checkmark.circle") }
    }

    /// 明确收尾：这一餐（这一道）结束，入口消失。还没标的菜一并算做好
    func finishCook(_ key: String) {
        guard let s = cookSession(key) else { return }
        for rid in s.recipeIDs where !s.done.contains(rid) { markDishDone(key, recipeID: rid) }
        cookSessions.removeAll { $0.key == key }
        log("做完了\(s.title)", symbol: "flame")
    }

    /// 放弃：结束进度。没做的菜留在菜单里（还能再做），扣过的库存不回滚
    func abandonCook(_ key: String) {
        guard let s = cookSession(key) else { return }
        cookSessions.removeAll { $0.key == key }
        let left = s.recipeIDs.filter { !s.done.contains($0) }.count
        showToast(left > 0 ? "已结束「\(s.title)」，没做的 \(left) 道还在菜单里" : "已结束「\(s.title)」", symbol: "stop.circle")
    }

    /// 回到烹饪：打开原来的弹窗，停在原来的步骤
    func resumeCook(_ s: CookSession) {
        if let m = s.meal { sheet = .cookMeal(m) }
        else if let rid = s.recipeIDs.first { sheet = .cook(rid, s.entryIDs.first ?? nil) }
    }
}
