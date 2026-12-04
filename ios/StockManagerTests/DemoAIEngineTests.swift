import XCTest
@testable import StockManager

@MainActor
final class DemoAIEngineTests: XCTestCase {
    func testAllIntakeSamplesUseLocalizedNamesUnitsAndCategories() {
        let expectations: [(AppLanguage, [[String]], [[String]])] = [
            (.chinese, [
                ["土鸡蛋", "纯牛奶", "西兰花", "五花肉", "抽纸", "猫砂"],
                ["五花肉", "小葱", "嫩豆腐", "可乐"],
                ["土鸡蛋", "纯牛奶", "西兰花", "三文鱼", "抽纸", "洗洁精"],
                ["挂面", "生抽", "苹果", "猫粮"], ["可乐"], ["老酸奶", "西红柿", "青椒", "土鸡蛋"],
            ], [
                ["枚", "盒", "颗", "g", "提", "袋"], ["斤", "把", "盒", "罐"],
                ["枚", "盒", "颗", "份", "提", "瓶"], ["把", "瓶", "个", "kg"], ["罐"], ["杯", "个", "个", "枚"],
            ]),
            (.english, [
                ["Eggs", "Milk", "Broccoli", "Chicken breasts", "Tissues", "Cat litter"],
                ["Chicken breasts", "Green onions", "Tofu", "Sparkling water"],
                ["Eggs", "Milk", "Broccoli", "Salmon", "Tissues", "Dish soap"],
                ["Spaghetti", "Soy sauce", "Apples", "Cat food"], ["Sparkling water"],
                ["Greek yogurt", "Tomatoes", "Bell peppers", "Eggs"],
            ], [
                ["pcs", "carton", "head", "lb", "box", "bag"], ["lb", "bunch", "pack", "can"],
                ["pcs", "fl oz", "head", "fillet", "box", "bottle"], ["box", "fl oz", "pcs", "lb"], ["can"],
                ["cup", "pcs", "pcs", "pcs"],
            ]),
            (.japanese, [
                ["卵", "牛乳", "ブロッコリー", "牛こま", "ティッシュ", "猫砂"],
                ["牛こま", "小ねぎ", "絹ごし豆腐", "麦茶"],
                ["卵", "牛乳", "ブロッコリー", "サーモン", "ティッシュ", "食器用洗剤"],
                ["そうめん", "めんつゆ", "りんご", "キャットフード"], ["麦茶"],
                ["納豆", "トマト", "ピーマン", "卵"],
            ], [
                ["パック", "本", "株", "g", "箱", "袋"], ["g", "束", "パック", "本"],
                ["個", "ml", "株", "切れ", "箱", "本"], ["束", "本", "個", "g"], ["本"], ["パック", "個", "個", "個"],
            ]),
        ]

        for (language, names, units) in expectations {
            withDemo(language) { store in
                for (index, sample) in DemoIntakeSample.allCases.enumerated() {
                    store.intake.mode = sample.mode
                    let candidates = AIParser.parse(sample.input, store: store)
                    let context = "\(language.rawValue): \(sample.input)"
                    XCTAssertEqual(candidates.map(\.name), names[index], context)
                    XCTAssertEqual(candidates.map(\.unit), units[index], context)
                    XCTAssertTrue(candidates.allSatisfy { $0.subcategoryID != nil }, context)
                    for candidate in candidates {
                        if let item = store.items.first(where: { $0.name == candidate.name }) {
                            XCTAssertEqual(candidate.subcategoryID, item.subcategoryID, context)
                        }
                        if ![.voice, .supermarketReceipt].contains(sample) {
                            XCTAssertNil(candidate.needsReview, context)
                        }
                    }
                }
                store.intake.mode = .receipt
                let receipt = AIParser.parse(DemoIntakeSample.supermarketReceipt.input, store: store)
                XCTAssertNotNil(receipt.first { $0.expiryDays == 2 && $0.needsReview != nil })
            }
        }
    }

    func testIntakeQuantitiesAndMissingQuantityWarning() {
        withDemo(.english) { store in
            let candidates = AIParser.parse("2 cartons of milk and a dozen eggs", store: store)
            XCTAssertEqual(candidates.map(\.name), ["Milk", "Eggs"])
            XCTAssertEqual(candidates.map(\.qty), ["2", "12"])
            XCTAssertEqual(candidates.map(\.expiryDays), [7, 14])
            XCTAssertEqual(AIParser.parse("Milk", store: store).first?.needsReview, "No quantity given. Using 1 for now.")
            XCTAssertEqual(L("保质期至"), "Expires")
        }
        withDemo(.japanese) { store in
            let candidates = AIParser.parse("牛乳２本、卵1パック", store: store)
            XCTAssertEqual(candidates.map(\.qty), ["2", "1"])
            XCTAssertEqual(candidates.map(\.expiryDays), [7, 14])
            XCTAssertEqual(AIParser.parse("牛乳", store: store).first?.needsReview, "数量の記載がないため、いったん1としています。")
            XCTAssertEqual(L("保质期至"), "期限")
        }
        withDemo(.chinese) { store in
            XCTAssertEqual(AIParser.parse(DemoIntakeSample.voice.input, store: store).map(\.qty), ["2", "1", "1", "6"])
            XCTAssertEqual(L("保质期至"), "保质期至")
        }
    }

    func testExploreMatchesLocalizedInventoryAndProducesThreeIdeasAndDrafts() {
        for language in [AppLanguage.chinese, .english, .japanese] {
            withDemo(language) { store in
                let content = MockData.Content(language)
                let names = ["菠菜", "西红柿", "里脊", "西兰花", "吐司"].map(content.name)
                for onlyMyTools in [true, false] {
                    for ingredient in names {
                        let ideas = IdeaEngine.ideas(idea: "", ingredients: [ingredient], tastes: [], store: store,
                                                     onlyMyTools: onlyMyTools)
                        XCTAssertEqual(ideas.count, 3, "\(language.rawValue): \(ingredient)")
                        guard let first = ideas.first else { continue }
                        XCTAssertEqual(first.ingredients.first?.0, ingredient)
                        XCTAssertTrue(!onlyMyTools || ideas.flatMap(\.tools).allSatisfy { store.hasTool($0) })
                        let draft = IdeaEngine.draft(from: first, store: store, tastes: [])
                        XCTAssertEqual(draft.name, first.title)
                        XCTAssertEqual(draft.ingredients.map(\.name), first.ingredients.map(\.0))
                        XCTAssertEqual(draft.tools.map(\.name), first.tools)
                        XCTAssertGreaterThanOrEqual(draft.steps.count, 2)
                        checkPunctuation(IdeaEngine.draftText(draft), language: language)
                    }
                    let expiring = store.urgentItems.filter { !store.isExpired($0) && store.entersRecipes($0) }.map(\.name)
                    XCTAssertFalse(expiring.isEmpty)
                    XCTAssertEqual(IdeaEngine.ideas(idea: "", ingredients: expiring, tastes: [], store: store,
                                                    onlyMyTools: onlyMyTools).count, 3)
                }
                let taste = ["en": "mildly spicy", "ja": "ピリ辛", "zh-Hans": "微辣"][language.rawValue] ?? ""
                let preface = IdeaEngine.preface(ingredients: names, tastes: [taste], tools: store.cookware.map(\.name))
                checkPunctuation(preface, language: language)
                XCTAssertTrue(preface.contains(names.prefix(2).joined(separator: language == .english ? ", " : "、")), preface)
                if language == .english {
                    XCTAssertFalse(preface.contains("Only "), preface)
                    XCTAssertTrue(preface.contains("Cooking with your wok, skillet, saucepan, steamer and 4 more."), preface)
                    let oneTool = IdeaEngine.preface(ingredients: [], tastes: [], tools: ["skillet"])
                    XCTAssertEqual(oneTool, "Cooking with your skillet. Here are three ideas:")
                } else {
                    let remaining = language == .japanese ? "ほか4点" : "另有 4 件厨具"
                    XCTAssertTrue(preface.contains(remaining), preface)
                }
            }
        }
    }

    func testRegionalStockSubstitutesDoNotMatchPorkIdeas() {
        for (language, name) in [(AppLanguage.english, "Chicken breasts"), (.english, "Ground beef"), (.japanese, "牛こま")] {
            withDemo(language) { store in
                let ideas = IdeaEngine.ideas(idea: "", ingredients: [name], tastes: [], store: store, onlyMyTools: false)
                XCTAssertEqual(ideas.count, 3)
                let porkLoin = MockData.Content(language).name("里脊")
                XCTAssertFalse(ideas.flatMap(\.ingredients).contains { $0.0 == porkLoin })
            }
        }
    }

    func testServerExploreLeadUsesLocalPunctuation() {
        let cases: [(AppLanguage, [String], [String], String, String)] = [
            (.english, ["Spinach", "Tomatoes"], ["mildly spicy"],
             "Got it. Using Spinach, Tomatoes. Leaning mildly spicy. Thinking…",
             "Got it. Using Spinach, Tomatoes. Leaning mildly spicy. Here are a few ideas:"),
            (.japanese, ["ほうれん草", "トマト"], ["ピリ辛"],
             "ほうれん草、トマトを使う。味付け：ピリ辛。料理を考えています…",
             "ほうれん草、トマトを使う。味付け：ピリ辛。おすすめの料理です："),
            (.chinese, ["菠菜", "番茄"], ["微辣"],
             "好的，用上 菠菜、番茄，口味偏 微辣，正在想…",
             "好的，用上 菠菜、番茄，口味偏 微辣，给你几个想法："),
        ]
        for (language, selected, tastes, thinking, intro) in cases {
            withDemo(language) { _ in
                let lead = ExploreLead.server(selected: selected, tastes: tastes)
                XCTAssertEqual(lead.thinking, thinking)
                XCTAssertEqual(lead.intro, intro)
                XCTAssertFalse(lead.thinking.contains("さん"), lead.thinking)
            }
        }
    }

    private func checkPunctuation(_ text: String, language: AppLanguage, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(text.contains(";") || text.contains("；"), text, file: file, line: line)
        guard language != .chinese else { return }
        XCTAssertFalse(text.contains("，") || text.contains("等"), text, file: file, line: line)
        if language == .english {
            XCTAssertNil(text.range(of: #"[、。：「」（）\p{Ideographic}]"#, options: .regularExpression), text, file: file, line: line)
        } else {
            XCTAssertFalse(text.contains(", "), text, file: file, line: line)
        }
    }

    private func withDemo(_ language: AppLanguage, run: (AppStore) -> Void) {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: AppLanguage.storageKey)
        let override = AppLanguage.testOverride
        defer {
            AppLanguage.testOverride = override
            defaults.set(saved, forKey: AppLanguage.storageKey)
            AppLanguage.applySaved()
        }
        AppLanguage.testOverride = language
        AppLanguage.apply(language)
        let store = AppStore()
        store.apply(MockData.demoFamily(language: language))
        run(store)
    }
}
