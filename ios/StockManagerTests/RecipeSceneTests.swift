import XCTest
@testable import StockManager

/// #214：首页按时间段推荐早餐或正餐，酱料不出现；没有分类的自建菜谱算正餐。
@MainActor
final class RecipeSceneTests: XCTestCase {

    private func recipe(_ name: String, _ category: String) -> Recipe {
        Recipe(name: name, emoji: "", category: category, source: .user, minutes: 10, servings: 2, difficulty: "简单",
               ingredients: [], tools: [], steps: [RecipeStep(text: "做")])
    }

    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: .now)!
    }

    func testSceneFollowsTheHour() {
        XCTAssertEqual(RecipeScene.current(at: at(7)), .breakfast)
        XCTAssertEqual(RecipeScene.current(at: at(10, 29)), .breakfast)
        XCTAssertEqual(RecipeScene.current(at: at(12)), .meal)
        XCTAssertEqual(RecipeScene.current(at: at(19)), .meal)
        XCTAssertEqual(RecipeScene.for(.breakfast), .breakfast)
        XCTAssertEqual(RecipeScene.for(.lunch), .meal)
        XCTAssertEqual(RecipeScene.for(.dinner), .meal)
    }

    func testCategoriesMapLikeTheServer() {
        XCTAssertEqual(recipe("燕麦", "早餐").scene, .breakfast)
        XCTAssertEqual(recipe("红烧肉", "荤菜").scene, .meal)
        XCTAssertEqual(recipe("番茄汤", "汤").scene, .meal)
        XCTAssertEqual(recipe("布丁", "甜品").scene, .dessertDrink)
        XCTAssertEqual(recipe("柠檬水", "饮品").scene, .dessertDrink)
        XCTAssertNil(recipe("蒜香酱油", "酱料").scene, "condiments belong to no scene")
        XCTAssertEqual(recipe("回锅肉", "川菜").scene, .meal, "an older free-text category counts as a meal")
        XCTAssertEqual(recipe("我的菜", "").scene, .meal, "no category counts as a meal")
    }

    func testCondimentsAreLeftOutOfEveryScene() {
        let store = AppStore()
        store.recipes = [recipe("蒜香酱油", "酱料"), recipe("红烧肉", "荤菜"), recipe("燕麦", "早餐")]
        XCTAssertEqual(store.recommendations(for: .meal).map(\.recipe.name), ["红烧肉"])
        XCTAssertEqual(store.recommendations(for: .breakfast).map(\.recipe.name), ["燕麦"])
        XCTAssertEqual(Set(store.recommendations(for: .all).map(\.recipe.name)), ["蒜香酱油", "红烧肉", "燕麦"],
                       "the full list's \"all\" still shows everything")
    }
}
