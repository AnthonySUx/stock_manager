import XCTest
@testable import StockManager

@MainActor
final class RecipeTranslationTests: XCTestCase {
    private struct Request: Equatable {
        let path: String
        let language: String?
        let locale: String?
    }

    private final class RequestLog: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [Request] = []

        func append(_ request: Request) { lock.withLock { requests.append(request) } }
        var entries: [Request] { lock.withLock { requests } }
    }

    private static func recipeJSON(locale: String) -> String {
        let title: String
        let instruction: String
        let timer: String
        let ingredients: String
        switch locale {
        case "ja":
            (title, instruction, timer) = ("トマト煮", "トマトを10〜15分煮る。", "10〜15分")
            ingredients = #"[{"ingredient_name":"トマト","source_name":"番茄","quantity":"2","unit":"個","is_optional":false,"is_seasoning":false,"sort_order":0}]"#
        case "en":
            (title, instruction, timer) = ("Stewed Tomatoes", "Simmer the tomatoes for 10–15 minutes.", "10–15 min")
            ingredients = #"[{"ingredient_name":"Tomatoes","source_name":"番茄","quantity":"2","unit":"","is_optional":false,"is_seasoning":false,"sort_order":0}]"#
        default:
            (title, instruction, timer) = ("炖番茄", "番茄炖10～15分钟。", "10～15分钟")
            ingredients = #"[{"ingredient_name":"番茄","quantity":"2","unit":"个","is_optional":false,"is_seasoning":false,"sort_order":0}]"#
        }
        let translation = locale == "zh-CN" ? "" :
            #""title_original":"炖番茄的做法","translation":{"locale":"\#(locale)","machine":true,"reviewed":false},"#
        return #"""
        {"id":359,"source_type":"howtocook","source_name":"HowToCook",
         "title":"\#(title)",\#(translation)
         "category":"vegetable_dish","is_user_created":false,"is_favorite":false,"has_been_cooked":false,
         "ingredients":\#(ingredients),
         "steps":[{"step_number":1,"instruction":"\#(instruction)",
                   "timers":[{"seconds":900,"min_seconds":600,"text":"\#(timer)"}]}],
         "equipment":[],"missing_equipment":[],"updated_at":"2026-11-29T00:00:00"}
        """#
    }

    private func stubHousehold() -> RequestLog {
        let log = RequestLog()
        StubProtocol.handler = { request in
            let url = request.url!
            let language = request.value(forHTTPHeaderField: "Accept-Language")
            let locale = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "locale" })?.value
            log.append(Request(path: url.path, language: language, locale: locale))
            switch url.path {
            case "/api/recipes":
                return (200, "[\(Self.recipeJSON(locale: language ?? "zh-CN"))]")
            case "/api/recipes/359":
                return (200, Self.recipeJSON(locale: locale ?? language ?? "zh-CN"))
            case "/api/items":
                let (status, body) = ServerModeTests.household(request)
                return (status, body.replacingOccurrences(of: "鸡蛋", with: "番茄"))
            default:
                return ServerModeTests.household(request)
            }
        }
        return log
    }

    func testSwitchingLanguageInvalidatesAndReloadsLocalizedDetails() async throws {
        let savedLanguage = UserDefaults.standard.object(forKey: AppLanguage.storageKey)
        AppLanguage.testOverride = .japanese
        defer {
            AppLanguage.testOverride = nil
            AppLanguage.apply(.chinese)
            UserDefaults.standard.set(savedLanguage, forKey: AppLanguage.storageKey)
            StubProtocol.handler = nil
        }
        let log = stubHousehold()
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        let summary = try XCTUnwrap(store.recipes.first)
        XCTAssertEqual(summary.originalName, "炖番茄")
        XCTAssertEqual(summary.translation, RecipeTranslation(locale: "ja", machine: true, reviewed: false))
        XCTAssertTrue(summary.matchesTitle("炖番茄"))
        XCTAssertEqual(summary.ingredients.first?.matchName, "番茄")

        let id = summary.id
        let japaneseLoaded = await store.loadRecipeDetail(id)
        XCTAssertTrue(japaneseLoaded)
        XCTAssertEqual(store.recipe(id)?.steps.first?.suggestedTimers.first?.text, "10〜15分")
        let oldSnapshot = store.syncSnapshot()

        AppLanguage.testOverride = .english
        store.language = .english
        XCTAssertTrue(store.recipeDetailsLoaded.isEmpty)
        XCTAssertTrue(store.recipeDetailVersions.isEmpty)
        XCTAssertTrue(store.recipeNeedsServerDetails(id))

        // The detail view re-runs this load when the locale revision changes.
        let englishLoaded = await store.loadRecipeDetail(id)
        XCTAssertTrue(englishLoaded)
        for _ in 0..<100 where store.recipeListLocale != "en" {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(store.recipeListLocale, "en")
        store.restore(oldSnapshot)
        XCTAssertEqual(store.recipe(id)?.name, "Stewed Tomatoes")
        XCTAssertEqual(store.recipe(id)?.steps.first?.text, "Simmer the tomatoes for 10–15 minutes.")
        XCTAssertEqual(store.recipe(id)?.steps.first?.suggestedTimers.first?.text, "10–15 min")

        let cached = await store.loadRecipeDetail(id)
        XCTAssertTrue(cached)
        for path in ["/api/recipes", "/api/recipes/359"] {
            XCTAssertEqual(log.entries.filter { $0.path == path }, [
                Request(path: path, language: "ja", locale: nil),
                Request(path: path, language: "en", locale: nil),
            ])
        }
    }

    func testOriginalRecipeUsesExplicitLocaleAndDoesNotReplaceTheTranslation() async throws {
        AppLanguage.testOverride = .english
        defer {
            AppLanguage.testOverride = nil
            StubProtocol.handler = nil
        }
        let log = stubHousehold()
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        let id = try XCTUnwrap(store.recipes.first?.id)
        let loaded = await store.loadRecipeDetail(id)
        XCTAssertTrue(loaded)
        let translated = store.recipe(id)
        let version = store.recipeDetailVersions[id]

        let original = try await store.fetchOriginalRecipe(id)
        XCTAssertEqual(original.name, "炖番茄")
        XCTAssertEqual(original.ingredients.map(\.name), ["番茄"])
        XCTAssertEqual(original.steps.map(\.text), ["番茄炖10～15分钟。"])
        XCTAssertNil(original.translation)
        XCTAssertEqual(store.recipe(id), translated)
        XCTAssertEqual(store.recipeDetailVersions[id], version)
        XCTAssertTrue(store.recipeDetailsLoaded.contains(id))
        XCTAssertEqual(log.entries.filter { $0.path == "/api/recipes/359" }, [
            Request(path: "/api/recipes/359", language: "en", locale: nil),
            Request(path: "/api/recipes/359", language: "en", locale: "zh-CN"),
        ])
    }

    func testJapaneseTomatoMatchesAndDeductsChineseInventory() async throws {
        AppLanguage.testOverride = .japanese
        defer {
            AppLanguage.testOverride = nil
            StubProtocol.handler = nil
        }
        _ = stubHousehold()
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        let recipe = try XCTUnwrap(store.recipes.first)
        XCTAssertEqual(recipe.ingredients.first?.name, "トマト")
        XCTAssertTrue(store.evaluate(recipe).missing.isEmpty)

        let prep = CookPlanner.prep([recipe], store: store)
        XCTAssertEqual(prep.first?.item?.name, "番茄")
        let deduction = try XCTUnwrap(CookPlanner.deductions(prep, store: store).first)
        let amount = try XCTUnwrap(deduction.amount)
        XCTAssertEqual(amount, 2)
        store.applyDeductions([.init(itemID: deduction.itemID, amount: amount)])
        XCTAssertEqual(store.items.first?.quantity, 4)
    }

    func testShoppingGapsDeduplicateBySourceNameAndKeepTranslatedDisplayName() {
        let store = AppStore()
        XCTAssertTrue(store.addToShopping(name: "トマト", qty: 2, unit: "個",
                                          source: .recipeGap("トマト煮"), silent: true, sourceName: "番茄"))
        XCTAssertEqual(store.pendingShopping(named: "番茄")?.name, "トマト")
        XCTAssertFalse(store.addToShopping(name: "Tomatoes", qty: 2, unit: "",
                                           source: .recipeGap("Stewed Tomatoes"), silent: true, sourceName: "番茄"))
        XCTAssertEqual(store.shopping.count, 1)
    }

    func testRecipeWriteOmitsDecodedSourceName() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let translated = try decoder.decode(API.Recipe.self, from: Data(Self.recipeJSON(locale: "ja").utf8))
        XCTAssertEqual(translated.ingredients.first?.sourceName, "番茄")

        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let body = API.RecipeWrite(title: translated.title, category: "vegetable_dish", ingredients: translated.ingredients)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(body)) as? [String: Any])
        let ingredients = try XCTUnwrap(json["ingredients"] as? [[String: Any]])
        XCTAssertEqual(ingredients.first?["ingredient_name"] as? String, "トマト")
        XCTAssertNil(ingredients.first?["source_name"])
    }
}
