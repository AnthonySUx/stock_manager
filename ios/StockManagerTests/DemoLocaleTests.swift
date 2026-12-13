import XCTest
@testable import StockManager

@MainActor
final class DemoLocaleTests: XCTestCase {
    private let languages: [AppLanguage] = [.chinese, .japanese, .english]

    func testHouseholdsTellTheSameStory() throws {
        let chinese = MockData.demoFamily(language: .chinese)
        let reference = scenario(chinese)
        let expected = [
            ("林家小厨", ["林晓", "周屿", "林妈妈", "小满"], "年糕"),
            ("佐藤家", ["佐藤 美咲", "佐藤 健太", "佐藤 和子", "佐藤 はる"], "もち"),
            ("The Parkers", ["Emily Parker", "Daniel Parker", "Linda Parker", "Ellie Parker"], "Maple"),
        ]

        for (language, profile) in zip(languages, expected) {
            let sample = MockData.demoFamily(language: language)
            XCTAssertEqual(sample.family.name, profile.0)
            XCTAssertEqual(sample.members.map(\.name), profile.1)
            XCTAssertEqual(sample.items.filter { $0.note.contains(profile.2) }.count, 1)
            XCTAssertEqual(sample.members.filter(\.hasPin).count, 1)
            XCTAssertEqual(sample.family.memberIDs, sample.members.map(\.id))
            XCTAssertEqual(scenario(sample), reference, language.rawValue)

            let subcategoryIDs = Set(sample.categories.flatMap(\.subs).map(\.id))
            let memberIDs = Set(sample.members.map(\.id))
            let recipeIDs = Set(sample.recipes.map(\.id))
            for item in sample.items {
                let subcategoryID = try XCTUnwrap(item.subcategoryID, item.name)
                XCTAssertTrue(subcategoryIDs.contains(subcategoryID), item.name)
                XCTAssertTrue(sample.locations.contains(item.location), item.name)
                XCTAssertTrue(item.ownerID.map(memberIDs.contains) ?? true, item.name)
                XCTAssertTrue(memberIDs.contains(item.createdBy), item.name)
            }
            let shoppingIDs = Set(sample.shoppingCategories.map(\.id))
            for entry in sample.shopping {
                XCTAssertTrue(entry.categoryID.map(shoppingIDs.contains) ?? true, entry.name)
                XCTAssertTrue(entry.linkedItemID.map { id in sample.items.contains { $0.id == id } } ?? true, entry.name)
            }
            XCTAssertTrue(sample.meals.flatMap(\.dishes).allSatisfy { $0.recipeID.map(recipeIDs.contains) ?? ($0.text?.isEmpty == false) })
            XCTAssertTrue(sample.cookHistory.keys.allSatisfy(recipeIDs.contains))
            XCTAssertEqual(sample.recipes.filter { $0.source == .howToCook }.count, 18)
        }
        let dishes = chinese.meals.flatMap(\.dishes)
        XCTAssertTrue(dishes.contains { if case .proposed = $0.status { return true }; return false })
        XCTAssertTrue(dishes.contains(where: \.isCooked))
        XCTAssertTrue(dishes.contains(where: \.isFreeText), "the calendar shows a free-text entry")
        XCTAssertTrue(chinese.meals.contains { $0.isPlanned && $0.day < Calendar.current.startOfDay(for: .now) },
                      "an earlier unfinished meal shows at the top of the meal plan")
        XCTAssertEqual(Set(dishes.map(\.light)), [.red, .yellow, .green], "every traffic-light colour appears")
    }

    func testLocalizedRecipesUseExactStockNamesAndUnits() throws {
        for language in [AppLanguage.japanese, .english] {
            let sample = MockData.demoFamily(language: language)
            let store = AppStore()
            store.apply(sample)
            let stock = Dictionary(uniqueKeysWithValues: store.foodItems.map { ($0.name, $0) })
            for recipe in sample.recipes {
                XCTAssertNotNil(recipe.sampleScene, recipe.name)
                for ingredient in recipe.ingredients {
                    let item = try XCTUnwrap(stock[ingredient.name], "\(language): \(recipe.name) → \(ingredient.name)")
                    XCTAssertEqual(item.unit, ingredient.unit, ingredient.name)
                    XCTAssertTrue(store.ingredientMatches(ingredient).contains { $0.item.id == item.id }, ingredient.name)
                }
            }
        }
    }

    func testLocalizedSeedQuantitiesUseWholePackageCountsAndMeasurements() throws {
        for language in [AppLanguage.japanese, .english] {
            let sample = MockData.demoFamily(language: language)
            let store = AppStore()
            store.apply(sample)
            for item in sample.items {
                XCTAssertEqual(item.quantity, item.quantity.rounded(), item.name)
                if let restock = item.restockQty { XCTAssertEqual(restock, restock.rounded(), item.name) }
            }
            for entry in sample.shopping {
                if let quantity = entry.quantity { XCTAssertEqual(quantity, quantity.rounded(), entry.name) }
                XCTAssertEqual(entry.boughtQty, entry.boughtQty.rounded(), entry.name)
                XCTAssertEqual(entry.stockedQty, entry.stockedQty.rounded(), entry.name)
                if let id = entry.linkedItemID {
                    let item = try XCTUnwrap(sample.items.first { $0.id == id })
                    XCTAssertEqual(entry.unit, item.unit, entry.name)
                }
            }
            for suggestion in store.suggestions {
                XCTAssertEqual(suggestion.qty, suggestion.qty.rounded(), suggestion.item.name)
            }
        }

        let english = MockData.demoFamily(language: .english)
        for name in english.items.map(\.name) + english.shopping.map(\.name) {
            let initial = try XCTUnwrap(name.first)
            XCTAssertEqual(String(initial), initial.uppercased(), name)
        }
        XCTAssertTrue(english.items.contains { $0.name == "Greek yogurt" && $0.quantity == 4 && $0.unit == "cup" })
        XCTAssertTrue(english.items.contains { $0.name == "Spinach" && $0.quantity == 10 && $0.unit == "oz" })
    }

    func testRecommendationCountsMatchChineseDemo() throws {
        let summaries = languages.map { language in
            let store = AppStore()
            store.apply(MockData.demoFamily(language: language))
            return RecipeScene.allCases.map { scene in
                let recipes = store.recommendations(for: scene)
                return (ready: recipes.filter(\.canMake).count, near: recipes.filter { $0.tier == 1 }.count)
            }
        }

        for (language, counts) in zip(languages, summaries) {
            for (scene, pair) in zip(RecipeScene.allCases, zip(summaries[0], counts)) {
                let (reference, actual) = pair
                print("Demo \(language.rawValue) \(scene.rawValue): \(actual.ready) ready, \(actual.near) missing one or two")
                XCTAssertLessThanOrEqual(abs(reference.ready - actual.ready), 1, "\(language) \(scene) ready")
                XCTAssertLessThanOrEqual(abs(reference.near - actual.near), 1, "\(language) \(scene) near")
            }
        }
    }

    func testDemoLanguageChangeDiscardsEditsAndReturnsToProfilePicker() throws {
        try withLanguageSettings {
            let store = AppStore()
            store.accounts = MockData.accounts()
            store.language = .chinese
            try store.login(email: MockData.legacyDemoEmail, password: MockData.demoPassword)
            XCTAssertEqual(store.account?.email, MockData.demoEmail)
            XCTAssertTrue(store.isDemoFamily)
            XCTAssertEqual(store.family?.name, "林家小厨")
            store.chooseMember(try XCTUnwrap(store.members.first?.id))
            let previousFamily = store.family?.id
            store.items.removeAll()
            store.selectedTab = .settings
            store.settingsPath = [.language]
            store.sheet = .menuPicker

            store.language = .japanese
            XCTAssertEqual(store.family?.name, "佐藤家")
            XCTAssertNotEqual(store.family?.id, previousFamily)
            XCTAssertEqual(store.phase, .profilePicker)
            XCTAssertEqual(store.selectedTab, .home)
            XCTAssertTrue(store.settingsPath.isEmpty)
            XCTAssertNil(store.sheet)
            XCTAssertEqual(store.items.count, 42)
            XCTAssertEqual(store.lastLocation, "冷蔵庫")

            let japaneseFamily = store.family?.id
            store.language = .japanese
            XCTAssertEqual(store.family?.id, japaneseFamily)

            store.logout()
            store.language = .english
            try store.login(email: MockData.demoEmail, password: MockData.demoPassword)
            XCTAssertEqual(store.family?.name, "The Parkers")
        }
    }

    func testLocalRegistrationKeepsItsOriginalDataAcrossLanguageChanges() throws {
        try withLanguageSettings {
            for language in languages {
                for withSamples in [false, true] {
                    let store = AppStore()
                    store.accounts = MockData.accounts()
                    store.language = language
                    try store.registerFamily(familyName: "Local test", email: "sample@example.com", password: "test-only",
                                             myName: "Alex", colorHex: 0x123456, withSamples: withSamples)
                    let family = store.family
                    let categories = store.categories
                    let recipes = store.recipes
                    let items = store.items
                    let members = store.members
                    let locations = store.locations
                    XCTAssertEqual(categories.map(\.name), MockData.categories(for: language).map(\.name))
                    XCTAssertEqual(recipes.count, withSamples ? 21 : 18)
                    XCTAssertEqual(items.count, withSamples ? 42 : 0)
                    XCTAssertEqual(members.map(\.name), ["Alex"])
                    XCTAssertEqual(locations, MockData.Content(language).locations)
                    XCTAssertTrue(recipes.allSatisfy { $0.createdBy == nil || $0.createdBy == members[0].id })

                    store.language = language == .english ? .japanese : .english
                    XCTAssertEqual(store.family, family)
                    XCTAssertEqual(store.categories, categories)
                    XCTAssertEqual(store.recipes, recipes)
                    XCTAssertEqual(store.items, items)
                    XCTAssertEqual(store.members, members)
                    XCTAssertEqual(store.locations, locations)
                    XCTAssertEqual(store.phase, .main)
                }
            }
        }
    }

    func testLanguageChangeDoesNotRebuildServerHousehold() throws {
        try withLanguageSettings {
            let store = AppStore()
            store.language = .chinese
            store.loginDemo()
            // Deliberately exercise an overlapping account label in server mode.
            // The client is only assigned, so it never sends a request.
            let url = try XCTUnwrap(URL(string: "http://stub.invalid"))
            store.server = APIClient(baseURL: url, token: "test-only")
            let family = store.family
            let items = store.items
            let recipes = store.recipes

            store.language = .english

            XCTAssertEqual(store.family, family)
            XCTAssertEqual(store.items, items)
            XCTAssertEqual(store.recipes, recipes)
            XCTAssertTrue(store.isServerMode)
            XCTAssertFalse(store.isDemoFamily)
        }
    }

    private func scenario(_ sample: MockData.Bundle) -> [String: Int] {
        let store = AppStore()
        store.apply(sample)
        var counts: [String: Int] = [
            "members": sample.members.count,
            "items": sample.items.count,
            "recipes": sample.recipes.count,
            "shopping": sample.shopping.count,
            "meals": sample.meals.count,
            "activities": sample.activities.count,
            "cook history": sample.cookHistory.count,
        ]
        counts["expired"] = store.count(.expired)
        counts["expiring soon"] = store.count(.expiringSoon)
        counts["today"] = sample.items.filter { store.daysLeft($0) == 0 }.count
        counts["opened"] = sample.items.filter(store.expiryDrivenByOpening).count
        counts["running low"] = store.count(.lowStock)
        counts["fine"] = store.count(.normal)
        counts["planned"] = sample.items.filter(\.planPriority).count
        counts["personal"] = sample.items.filter { $0.ownerID != nil }.count
        counts["non-food"] = sample.items.filter {
            guard let group = store.sub($0.subcategoryID)?.group else { return false }
            return (group.presetName ?? group.name) != "食品"
        }.count
        counts["excluded from recipes"] = sample.items.filter { !store.entersRecipes($0) }.count
        counts["today shopping"] = sample.shopping.filter(\.forToday).count
        counts["bought shopping"] = sample.shopping.filter(\.isDone).count
        counts["partial shopping"] = sample.shopping.filter { $0.boughtQty > 0 && !$0.isDone }.count
        for entry in sample.meals.flatMap(\.dishes) {
            counts[entry.isCooked ? "cooked" : "proposed", default: 0] += 1
        }
        print("Demo \(sample.family.name) scenarios: \(counts)")
        return counts
    }

    private func withLanguageSettings(_ run: () throws -> Void) rethrows {
        let defaults = UserDefaults.standard
        let key = AppLanguage.storageKey
        let saved = defaults.object(forKey: key)
        let override = AppLanguage.testOverride
        defer {
            AppLanguage.testOverride = override
            defaults.set(saved, forKey: key)
            AppLanguage.applySaved()
        }
        try run()
    }
}
