import XCTest
@testable import StockManager

/// #215：空着的那一餐给适合这一餐的几道菜（早餐推早餐，午餐晚餐推正餐），不含酱料、不含已经在菜单里的。
@MainActor
final class HomeOrderTests: XCTestCase {

    private func recipe(_ name: String, _ category: String) -> Recipe {
        Recipe(name: name, emoji: "", category: category, source: .user, minutes: 10, servings: 2, difficulty: "简单",
               ingredients: [], tools: [], steps: [RecipeStep(text: "做")])
    }

    private func store() -> AppStore {
        let s = AppStore()
        s.recipes = [recipe("燕麦", "早餐"), recipe("鸡蛋羹", "早餐"), recipe("红烧肉", "荤菜"), recipe("清炒菠菜", "素菜"),
                     recipe("番茄汤", "汤"), recipe("米饭", "主食"), recipe("蒜香酱油", "酱料")]
        return s
    }

    func testEmptyMealPicksMatchTheMeal() {
        let s = store()
        XCTAssertEqual(Set(s.mealPicks(for: .breakfast).map(\.recipe.name)), ["燕麦", "鸡蛋羹"])
        let lunch = s.mealPicks(for: .lunch).map(\.recipe.name)
        XCTAssertEqual(lunch.count, 3, "two or three picks")
        XCTAssertTrue(lunch.allSatisfy { ["红烧肉", "清炒菠菜", "番茄汤", "米饭"].contains($0) })
        XCTAssertFalse(s.mealPicks(for: .dinner, limit: 10).contains { $0.recipe.name == "蒜香酱油" }, "no condiments")
    }

    func testPicksLeaveOutDishesAlreadyOnTheMenu() {
        let s = store()
        let pork = s.recipes.first { $0.name == "红烧肉" }!
        s.propose(pork.id, origin: .recommendation, meal: .dinner)
        XCTAssertFalse(s.mealPicks(for: .lunch, limit: 10).contains { $0.recipe.id == pork.id })
    }
}
