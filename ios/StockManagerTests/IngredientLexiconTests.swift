import XCTest
@testable import StockManager

@MainActor
final class IngredientLexiconTests: XCTestCase {
    private struct Fixture: Decodable {
        struct Resolution: Decodable {
            let name: String
            let locale: String
            let recipePath: String?
            let expected: LexiconMatch?

            private enum CodingKeys: String, CodingKey {
                case name, locale, expected
                case recipePath = "recipe_path"
            }
        }

        struct Substitution: Decodable {
            let want: String
            let have: String
            let wantForm: String?
            let haveForm: String?
            let expected: IngredientLexicon.Rule?

            private enum CodingKeys: String, CodingKey {
                case want, have, expected
                case wantForm = "want_form", haveForm = "have_form"
            }
        }

        let version: Int
        let resolutions: [Resolution]
        let substitutions: [Substitution]
    }

    func testSwiftMatchesServerFixture() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "lexicon_cases", withExtension: "json"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        let lexicon = IngredientLexicon.bundled
        XCTAssertEqual(lexicon.version, fixture.version)
        XCTAssertGreaterThanOrEqual(fixture.resolutions.count, 300)
        for row in fixture.resolutions {
            XCTAssertEqual(lexicon.resolve(row.name, recipePath: row.recipePath, householdLocale: row.locale),
                           row.expected, "\(row.locale) \(row.recipePath ?? "") \(row.name)")
        }
        XCTAssertFalse(fixture.substitutions.isEmpty)
        for row in fixture.substitutions {
            let want = LexiconMatch(conceptID: row.want, formID: row.wantForm)
            let have = LexiconMatch(conceptID: row.have, formID: row.haveForm)
            XCTAssertEqual(lexicon.substitute(want: want, have: have), row.expected, "\(want) ← \(have)")
        }
    }

    private func matches(_ want: String, stock: String, locale: String = "zh-CN") -> [IngredientMatch] {
        let store = AppStore()
        store.server = APIClient(baseURL: URL(string: "https://stub.invalid/api")!, token: "test")
        store.serverHouseholdLocale = locale
        store.categories = MockData.categories(for: .chinese)
        store.items = [InventoryItem(name: stock, quantity: 2, unit: "个",
                                     subcategoryID: store.subID(named: "蔬菜"), createdBy: UUID())]
        return store.ingredientMatches(RecipeIngredient(name: want, amount: nil, unit: ""))
    }

    func testCrossLanguageStockAndDerivedProducts() {
        XCTAssertEqual(matches("大葱", stock: "白ねぎ", locale: "ja").first?.fit, .exact)
        XCTAssertEqual(matches("鸡蛋", stock: "eggs", locale: "en").first?.fit, .exact)
        XCTAssertTrue(matches("苹果", stock: "苹果汁").isEmpty)
        XCTAssertEqual(matches("胡萝卜", stock: "人参", locale: "ja").first?.fit, .exact)
        XCTAssertTrue(matches("胡萝卜", stock: "人参").isEmpty)
        XCTAssertEqual(Matcher.Ingredients(householdLocale: "zh-CN").canonical("人参").base, "ginseng")
        XCTAssertEqual(Matcher.guessSubcategoryName("eggs"), "蛋奶")
        XCTAssertEqual(Matcher.guessSubcategoryName("白ねぎ"), "蔬菜")
    }

    func testSplitConceptsKeepDirectionalFits() {
        for (want, have, fit) in [
            ("猪肉片", "猪肉末", Fit.poor), ("猪肉末", "猪肉片", .ok),
            ("猪肉", "猪肉末", .good), ("猪肉末", "猪肉", .good),
            ("酱油", "生抽", .good), ("生抽", "酱油", .good),
            ("面条", "鸡蛋面", .good), ("挂面", "鸡蛋面", .good), ("鸡蛋面", "挂面", .good),
            ("蒜", "蒜蓉", .good), ("蒜蓉", "蒜", .good),
            ("姜", "姜片", .good), ("姜片", "姜", .good),
            ("白糖", "绵白糖", .good), ("绵白糖", "白糖", .good),
            ("大葱", "小葱", .good), ("小葱", "大葱", .good),
            ("土鸡蛋", "鸡蛋", .good), ("鸡蛋", "土鸡蛋", .good),
            ("猪肉片", "里脊", .good),
        ] {
            XCTAssertEqual(matches(want, stock: have).first?.fit, fit, "\(want) ← \(have)")
        }
    }

    func testFitLabelsAndSubstituteNotesFollowDisplayLanguage() {
        let defaults = UserDefaults.standard
        let key = AppLanguage.storageKey
        let saved = defaults.object(forKey: key)
        let previous = AppLanguage.testOverride
        defer {
            AppLanguage.testOverride = previous
            defaults.set(saved, forKey: key)
            AppLanguage.applySaved()
        }
        let text: [(AppLanguage, [String], String)] = [
            (.chinese, ["完全匹配", "很适合", "可替代", "勉强"], "肉末做不出片的口感"),
            (.japanese, ["完全一致", "よく合う", "代用可", "やや不向き"], "ひき肉では薄切りの食感にならない"),
            (.english, ["Exact match", "Good fit", "Can substitute", "Poor fit"], "Mince cannot reproduce the texture of slices"),
        ]
        for (language, labels, note) in text {
            AppLanguage.testOverride = language
            AppLanguage.apply(language)
            XCTAssertEqual([Fit.exact, .good, .ok, .poor].map(\.label), labels)
            let result = matches("猪肉片", stock: "猪肉末").first
            XCTAssertEqual(result?.fit, .poor)
            XCTAssertTrue(result?.note.contains(note) == true)
            XCTAssertTrue(result?.note.contains("猪肉末") == true)
        }
    }

    func testOfflineDemoRecommendationCountsMatchMainBaseline() {
        // Reference counts measured on origin/main before replacing Matcher.
        for (language, ready, near) in [(AppLanguage.chinese, 14, 5), (.japanese, 15, 4), (.english, 15, 4)] {
            let store = AppStore()
            store.simulateOffline = true
            store.apply(MockData.demoFamily(language: language))
            XCTAssertFalse(store.isServerMode)
            XCTAssertTrue(store.ingredientMatcher.lexicon === IngredientLexicon.bundled)
            XCTAssertEqual(store.recommendations.filter(\.canMake).count, ready, language.rawValue)
            XCTAssertEqual(store.recommendations.filter { $0.tier == 1 }.count, near, language.rawValue)
        }
    }

    func testServerIDsAndLegacyIngredientCache() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let payload = #"""
        {"id":1,"source_type":"user","source_name":"User","title":"Recipe","is_user_created":true,
         "is_favorite":false,"has_been_cooked":false,"equipment":[],"missing_equipment":[],
         "ingredients":[{"ingredient_name":"原名","concept_id":"pork","form_id":"slice","sort_order":0,
                         "is_optional":false,"is_seasoning":false,"quantity":"1","unit":"g"}]}
        """#
        let summary = try decoder.decode(API.RecipeSummary.self, from: Data(payload.utf8))
        let mapped = RemoteMapper(members: [], actingMemberID: UUID()).recipe(summary: summary)
        let local = try XCTUnwrap(mapped.ingredients.first)
        XCTAssertEqual(local.conceptID, "pork")
        XCTAssertEqual(local.formID, "slice")
        XCTAssertEqual(Matcher.Ingredients().canonical(local), Canon(base: "pork", form: "slice"))
        XCTAssertEqual(try JSONDecoder().decode(RecipeIngredient.self, from: JSONEncoder().encode(local)), local)
        var edited = local
        edited.name = "鸡蛋"
        XCTAssertEqual(Matcher.Ingredients().canonical(edited), Canon(base: "egg", form: nil))
        let legacy = #"{"id":"7CA3E3AE-044F-4EF0-9694-7B8BBFB71844","name":"鸡蛋","unit":"个","optional":false}"#
        let old = try JSONDecoder().decode(RecipeIngredient.self, from: Data(legacy.utf8))
        XCTAssertNil(old.conceptID)
        XCTAssertNil(old.formID)
        XCTAssertEqual(Matcher.Ingredients().canonical(old).base, "egg")
    }
}
