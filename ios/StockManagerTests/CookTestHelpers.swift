import Foundation
@testable import StockManager

/// 做饭测试里按菜谱找那一份（没有同一道菜两份时够用），和「开始做、全部做好」一步走完
extension AppStore {
    func markDishDone(_ key: String, recipeID: UUID) {
        guard let p = cookSession(key)?.portions.first(where: { $0.recipeID == recipeID && !$0.done }) else { return }
        markDishDone(key, portionID: p.id)
    }

    func toggleCookIngredient(_ key: String, recipeID: UUID, ingredientID: UUID) {
        guard let p = cookSession(key)?.portions.first(where: { $0.recipeID == recipeID }) else { return }
        toggleCookIngredient(key, portionID: p.id, ingredientID: ingredientID)
    }

    func cookToTheEnd(recipeIDs: [UUID], deductions: [Deduction]) {
        startCookSession(key: "test", title: "Test", meal: nil, recipeIDs: recipeIDs, entryIDs: recipeIDs.map { _ in nil }, deductions: deductions)
        finishCook("test")
    }
}
