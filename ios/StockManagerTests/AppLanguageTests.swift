import XCTest
@testable import StockManager

final class AppLanguageTests: XCTestCase {
    @MainActor
    func testRecipeMetadataSingularAndPlural() {
        let previous = AppLanguage.current
        let previousOverride = AppLanguage.testOverride
        defer {
            AppLanguage.testOverride = previousOverride
            AppLanguage.apply(previous)
        }
        let labels: [(AppLanguage, [String])] = [
            (.english, ["serving", "servings", "day", "days", "day overdue", "days overdue"]),
            (.japanese, ["人前", "人前", "日", "日", "日前に期限切れ", "日前に期限切れ"]),
            (.chinese, ["人份", "人份", "天", "天", "天前过期", "天前过期"]),
        ]
        for (language, expected) in labels {
            AppLanguage.testOverride = language
            AppLanguage.apply(language)
            XCTAssertEqual(servingLabel(1), expected[0])
            for count in [0, 2, -1] { XCTAssertEqual(servingLabel(count), expected[1]) }
            for (days, index) in [(1, 2), (0, 3), (2, 3), (-1, 4), (-2, 5)] {
                XCTAssertEqual(DaysLeftBadge(days: days, tone: .primary).dayLabel, expected[index])
            }
        }
    }

    func testSystemLanguageResolution() {
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguage: "ja"), .japanese)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguage: "ja-JP"), .japanese)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguage: "zh-Hans-CN"), .chinese)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguage: "en-US"), .english)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguage: "fr-FR"), .english)
        XCTAssertEqual(AppLanguage.system.resolved(preferredLanguage: nil), .english)
    }

    func testJapaneseSelectionAndLocale() {
        XCTAssertEqual(AppLanguage(rawValue: "ja"), .japanese)
        XCTAssertEqual(AppLanguage.japanese.resolved(preferredLanguage: "en-US"), .japanese)
        XCTAssertEqual(AppLanguage.english.resolved(preferredLanguage: "ja-JP"), .english)
        XCTAssertEqual(AppLanguage.japanese.title, "日本語")
        XCTAssertEqual(AppLanguage.japanese.locale.identifier, "ja_JP")
        XCTAssertEqual(AppLanguage.japanese.serverLocale, "ja")
        XCTAssertEqual(AppLanguage.chinese.serverLocale, "zh-CN")
        XCTAssertEqual(AppLanguage.english.serverLocale, "en")
    }

    func testApplyingJapanesePersistsSelectionAndChangesRuntimeLookup() {
        let defaults = UserDefaults.standard
        let key = AppLanguage.storageKey
        let saved = defaults.object(forKey: key)
        defer {
            defaults.set(saved, forKey: key)
            AppLanguage.applySaved()
        }

        AppLanguage.apply(.japanese)
        XCTAssertEqual(defaults.string(forKey: key), "ja")
        XCTAssertEqual(Bundle.main.localizedString(forKey: "库存", value: nil, table: nil), "在庫")
        XCTAssertEqual(LD("简单"), "簡単")
        XCTAssertEqual(String(format: LD("%lld 天"), locale: AppLanguage.japanese.locale, 3), "3日")

        AppLanguage.apply(.english)
        XCTAssertEqual(defaults.string(forKey: key), "en")
        XCTAssertEqual(Bundle.main.localizedString(forKey: "库存", value: nil, table: nil), "Stock")
    }

    func testAttentionAndFamilyCountUseSelectedLanguage() {
        let defaults = UserDefaults.standard
        let key = AppLanguage.storageKey
        let saved = defaults.object(forKey: key)
        let previousOverride = AppLanguage.testOverride
        defer {
            AppLanguage.testOverride = previousOverride
            defaults.set(saved, forKey: key)
            AppLanguage.applySaved()
        }

        let family = "Demo"
        let one = 1
        let four = 4

        AppLanguage.testOverride = .english
        AppLanguage.apply(.english)
        XCTAssertEqual(L("\(one) 样要先处理，库存"), "1 needs attention, Stock")
        XCTAssertEqual(L("\(four) 样要先处理，库存"), "4 need attention, Stock")
        XCTAssertEqual(L("\(family) · \(one) 人"), "Demo · 1 person")
        XCTAssertEqual(L("\(family) · \(four) 人"), "Demo · 4 people")

        AppLanguage.testOverride = .japanese
        AppLanguage.apply(.japanese)
        XCTAssertEqual(L("\(four) 样要先处理，库存"), "4件の要対応、在庫")
        XCTAssertEqual(L("\(family) · \(four) 人"), "Demo · 4人")

        AppLanguage.testOverride = .chinese
        AppLanguage.apply(.chinese)
        XCTAssertEqual(L("\(family) · \(four) 人"), "Demo · 4 人")
    }

    func testRecipeCategoryAndAttributionUseSelectedLanguage() {
        let defaults = UserDefaults.standard
        let key = AppLanguage.storageKey
        let saved = defaults.object(forKey: key)
        let previousOverride = AppLanguage.testOverride
        defer {
            AppLanguage.testOverride = previousOverride
            defaults.set(saved, forKey: key)
            AppLanguage.applySaved()
        }

        let origin = RecipeOrigin(name: "HowToCook")
        let recipe = Recipe(name: "Stewed Tomatoes", emoji: "", category: "素菜", source: .howToCook,
                            minutes: 15, servings: 2, difficulty: "简单", ingredients: [], tools: [], steps: [],
                            origin: origin)
        for (language, category, attribution) in [
            (AppLanguage.english, "Vegetable", "Source: HowToCook"),
            (.japanese, "野菜料理", "出典：HowToCook"),
            (.chinese, "素菜", "出处：HowToCook"),
        ] {
            AppLanguage.testOverride = language
            AppLanguage.apply(language)
            XCTAssertEqual(recipe.displayCategory, category)
            XCTAssertEqual(recipe.origin?.displayAttribution, attribution)
            XCTAssertEqual(recipe.category, "素菜")
        }
    }

    func testJapaneseResourcesAreBundled() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "ja", ofType: "lproj"))
        let japanese = try XCTUnwrap(Bundle(path: path))
        XCTAssertEqual(japanese.localizedString(forKey: "库存", value: nil, table: nil), "在庫")
        XCTAssertNotEqual(
            japanese.localizedString(forKey: "NSCameraUsageDescription", value: nil, table: "InfoPlist"),
            "NSCameraUsageDescription"
        )
    }
}
