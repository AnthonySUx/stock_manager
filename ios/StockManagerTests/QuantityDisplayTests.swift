import SwiftUI
import XCTest
@testable import StockManager

final class QuantityDisplayTests: XCTestCase {
    func testEditableQuantitiesRoundTripInTheirLocale() {
        for identifier in ["en_US", "ja_JP", "de_DE", "fr_FR"] {
            let locale = Locale(identifier: identifier)
            for value in [1.5, 1.25, 0.125, 1_000, 1_234.5] {
                let text = editableQuantity(value, locale: locale)
                XCTAssertEqual(parseNumber(text, locale: locale), value, "\(identifier): \(text)")
            }
        }
    }

    func testConsumeShortcutsUseLocalizedStockPrecision() throws {
        let locale = Locale(identifier: "de_DE")
        var draft = ConsumeDraft()

        draft.useAll(of: 1.25, locale: locale)
        XCTAssertEqual(draft.amount, "1,25")
        XCTAssertEqual(parseNumber(draft.amount, locale: locale), 1.25)

        draft.useHalf(of: 1.25, locale: locale)
        XCTAssertEqual(draft.amount, "0,6")
        XCTAssertEqual(parseNumber(draft.amount, locale: locale), 0.6)

        for stock in [0.05, 0.09, 0.001] {
            draft.useHalf(of: stock, locale: locale)
            let amount = try XCTUnwrap(parseNumber(draft.amount, locale: locale))
            XCTAssertGreaterThan(amount, 0)
            XCTAssertLessThanOrEqual(amount, stock)
        }
        draft.useHalf(of: 0.05, locale: locale)
        XCTAssertEqual(draft.amount, "0,025")
    }

    func testGroupedNumbersUseTheLocalesDecimalMark() {
        for identifier in ["en_US", "ja_JP", "zh_CN"] {
            let locale = Locale(identifier: identifier)
            XCTAssertEqual(parseNumber("1.5", locale: locale), 1.5)
            XCTAssertEqual(parseNumber("1,000", locale: locale), 1000)
            XCTAssertEqual(parseNumber("1,000.5", locale: locale), 1000.5)
            XCTAssertEqual(parseNumber(" +12，000，003.5 ", locale: locale), 12_000_003.5)
            XCTAssertNil(parseNumber("1,5", locale: locale))
            XCTAssertNil(parseNumber("12,34,567.5", locale: locale))
            XCTAssertNil(parseNumber("1.23,000", locale: locale))
        }

        let german = Locale(identifier: "de_DE")
        XCTAssertEqual(parseNumber("1,5", locale: german), 1.5)
        XCTAssertEqual(parseNumber("1，5", locale: german), 1.5)
        XCTAssertEqual(parseNumber("1.000", locale: german), 1000)
        XCTAssertEqual(parseNumber("1.000,5", locale: german), 1000.5)
        XCTAssertEqual(parseNumber("-12.000.003,5", locale: german), -12_000_003.5)
        XCTAssertNil(parseNumber("1.5", locale: german))
        XCTAssertNil(parseNumber("1,2.000", locale: german))
    }

    func testNumberParserRejectsEmptyAndNonNumericText() {
        for identifier in ["en_US", "ja_JP", "zh_CN", "de_DE"] {
            let locale = Locale(identifier: identifier)
            for raw in ["", "   ", "abc"] {
                XCTAssertNil(parseNumber(raw, locale: locale))
            }
        }
    }

    func testShoppingAndUnitWarningContrast() {
        func brightness(_ value: UInt32) -> Double {
            func component(_ shift: Int) -> Double {
                let c = Double((value >> shift) & 255) / 255
                return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * component(16) + 0.7152 * component(8) + 0.0722 * component(0)
        }
        for theme in Palette.allCases {
            let colors = theme.colors
            for dark in [false, true] {
                func luminance(_ pair: ColorCard.Pair) -> Double { brightness(dark ? pair.dark : pair.light) }
                func ratio(_ text: ColorCard.Pair, _ background: ColorCard.Pair) -> Double {
                    let a = luminance(text)
                    let b = luminance(background)
                    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
                }
                let values = [ratio(colors.secondaryText, colors.paper), ratio(colors.secondaryText, colors.card),
                              ratio(colors.secondaryText, colors.wash), ratio(colors.warningText, colors.card)]
                print("Contrast", theme, dark ? "dark" : "light", values.map { String(format: "%.2f", $0) })
                for value in values { XCTAssertGreaterThanOrEqual(value, 4.5) }
            }
        }
    }


    @MainActor
    func testStepperFitsLongUnitsAndLargeText() {
        let regular = UIHostingController(rootView: QtyStepper(value: .constant(1), unit: ""))
        let size = regular.sizeThatFits(in: CGSize(width: 320, height: 1000))
        XCTAssertGreaterThanOrEqual(size.height, 44)
        XCTAssertGreaterThanOrEqual(size.width, 44 * 2 + 52)
        let large = UIHostingController(rootView:
            QtyStepper(value: .constant(999999999.999), unit: "individual packets of baking powder")
                .dynamicTypeSize(.accessibility5))
        let wrapped = large.sizeThatFits(in: CGSize(width: 190, height: 2000))
        XCTAssertLessThanOrEqual(wrapped.width, 190)
        XCTAssertGreaterThan(wrapped.height, 88)
    }

    func testRoundingHalfwayValuesForDisplay() {
        XCTAssertEqual(fmt(0.25), "0.3")
        XCTAssertEqual(fmt(0.15), "0.2")
        XCTAssertEqual(fmt(0.05), "0.1")
        XCTAssertEqual(fmt(-0.25), "-0.3")
        XCTAssertEqual(fmt(1.0), "1")
        XCTAssertEqual(fmt(2.5), "2.5")
    }

    func testDisplayAndDeductionRoundMeasurementsTheSameWay() {
        for unit in ["g", "kg", "oz", "lb", "ml", "L", "fl oz"] {
            for value in [0.01, 0.05, 0.15, 0.25, 1.0, 2.5, 2.55] {
                XCTAssertEqual(fmt(Matcher.roundFor(unit: unit, value)), fmt(value), "\(value) \(unit)")
            }
        }
        XCTAssertEqual(Matcher.roundFor(unit: "lb", 0.25), 0.3)
    }

    func testChineseJapaneseAndEnglishCountUnitsUseTheSameRounding() {
        let units = [
            "个", "根", "瓶", "盒", "包", "罐", "片", "支", "节", "卷", "提", "颗",
            "個", "本", "枚", "パック", "缶", "袋", "株",
            "pcs", "pc", "bottle", "bottles", "box", "boxes", "pack", "packs", "can", "cans",
            "slice", "slices", "tube", "tubes", "roll", "rolls", "head", "heads", "bag", "bags",
        ]
        for unit in units {
            XCTAssertEqual(Matcher.roundFor(unit: unit, 0), 0.1, unit)
            XCTAssertEqual(Matcher.roundFor(unit: unit, 0.25), 0.3, unit)
            XCTAssertEqual(fmt(Matcher.roundFor(unit: unit, 0.25)), fmt(0.25), unit)
            XCTAssertEqual(Matcher.roundFor(unit: unit, 0.5), 0.5, unit)
            XCTAssertEqual(Matcher.roundFor(unit: unit, 1), 1, unit)
            XCTAssertEqual(Matcher.roundFor(unit: unit, 1.5), 2, unit)
        }
        XCTAssertEqual(Matcher.roundFor(unit: " PCS ", 0.5), 0.5)
    }

    func testGarlicUnitsDoNotRoundUpToWholeUnits() {
        for unit in ["头", "玉", "bulb", "bulbs"] {
            XCTAssertEqual(Matcher.roundFor(unit: unit, 0.5), 0.5, unit)
            XCTAssertEqual(Matcher.roundFor(unit: unit, 1), 1, unit)
            XCTAssertEqual(Matcher.roundFor(unit: unit, 1.5), 1.5, unit)
        }
    }

    func testEnglishPiecesAbbreviationIsSingularOnlyAtExactlyOne() {
        XCTAssertEqual(qtyText(1, "pcs", language: .english), "1 pc")
        XCTAssertEqual(qtyText(0, "pcs", language: .english), "0 pcs")
        XCTAssertEqual(qtyText(0.5, "pcs", language: .english), "0.5 pcs")
        XCTAssertEqual(qtyText(1.01, "pcs", language: .english), "1 pcs")
        XCTAssertEqual(qtyText(2, "pcs", language: .english), "2 pcs")
        XCTAssertEqual(qtyText(1, "pcs", language: .chinese), "1pcs")
        XCTAssertEqual(qtyText(1, "pcs", language: .japanese), "1個")
    }

    func testEnglishSpacingDependsOnFirstCharacter() {
        XCTAssertEqual(qtyText(300, "g", language: .english), "300 g")
        XCTAssertEqual(qtyText(64, "fl oz", language: .english), "64 fl oz")
        XCTAssertEqual(qtyText(12, "pcs", language: .english), "12 pcs")
        XCTAssertEqual(qtyText(2, "L", language: .english), "2 L")
        XCTAssertEqual(qtyText(2, "échantillon", language: .english), "2 échantillon")
        XCTAssertEqual(qtyText(2, "袋", language: .english), "2 bags")
        XCTAssertEqual(qtyText(2, "パック", language: .english), "2パック")
        XCTAssertEqual(qtyText(2, "％", language: .english), "2％")
        XCTAssertEqual(qtyText(2, "", language: .english), "2")
    }

    func testEnglishPluralizesOnlyKnownUnits() {
        let units = [
            ("box", "boxes"), ("bag", "bags"), ("bottle", "bottles"), ("can", "cans"),
            ("roll", "rolls"), ("bunch", "bunches"), ("head", "heads"), ("piece", "pieces"),
            ("slice", "slices"), ("tube", "tubes"), ("cup", "cups"), ("bulb", "bulbs"),
            ("fillet", "fillets"), ("pack", "packs"), ("carton", "cartons"),
            ("jar", "jars"), ("loaf", "loaves"),
        ]
        for (singular, plural) in units {
            XCTAssertEqual(qtyText(1, singular, language: .english), "1 \(singular)")
            XCTAssertEqual(qtyText(0, singular, language: .english), "0 \(plural)")
            XCTAssertEqual(qtyText(2, singular, language: .english), "2 \(plural)")
        }
        XCTAssertEqual(qtyText(0.5, "cup", language: .english), "0.5 cups")
        XCTAssertEqual(qtyText(1.01, "cup", language: .english), "1 cups")
        XCTAssertEqual(qtyText(2, "sachet", language: .english), "2 sachet")
        XCTAssertEqual(qtyText(2, "bags", language: .english), "2 bags")
    }

    func testTranslatedRecipeCountUnitsUseSingularAndPluralForms() {
        let units = [
            ("clove", "cloves"), ("sheet", "sheets"), ("floret", "florets"), ("bowl", "bowls"),
            ("drop", "drops"), ("serving", "servings"), ("leaf", "leaves"), ("ring", "rings"),
            ("section", "sections"), ("handful", "handfuls"), ("pinch", "pinches"), ("capful", "capfuls"),
            ("bunch", "bunches"), ("roll", "rolls"), ("small piece", "small pieces"),
            ("short section", "short sections"), ("small box", "small boxes"),
            ("thumb-sized piece", "thumb-sized pieces"),
        ]
        for (singular, plural) in units {
            XCTAssertEqual(qtyText(1, singular, language: .english), "1 \(singular)")
            XCTAssertEqual(qtyText(2, singular, language: .english), "2 \(plural)")
            let ingredient = RecipeIngredient(name: "test", amount: nil, unit: singular, rawQuantity: "1-2")
            XCTAssertEqual(ingredient.quantityText(language: .english), "1–2 \(plural)")
        }
    }

    func testRemoteRecipePreservesNonNumericQuantities() throws {
        let data = Data(#"""
        {"id":1,"source_type":"howtocook","source_name":"HowToCook","title":"Test",
         "is_user_created":false,"is_favorite":false,"has_been_cooked":false,
         "equipment":[],"missing_equipment":[],"steps":[],
         "ingredients":[
           {"ingredient_name":"one","quantity":"a few","unit":"","is_optional":false,"is_seasoning":false,"sort_order":0},
           {"ingredient_name":"two","quantity":"1.5-2","unit":"g","is_optional":false,"is_seasoning":false,"sort_order":1},
           {"ingredient_name":"three","quantity":"1/2","unit":"cup","is_optional":false,"is_seasoning":false,"sort_order":2},
           {"ingredient_name":"four","quantity":"to taste","unit":"","is_optional":false,"is_seasoning":false,"sort_order":3},
           {"ingredient_name":"five","quantity":"適量","unit":"","is_optional":false,"is_seasoning":false,"sort_order":4},
           {"ingredient_name":"six","quantity":"适量","unit":null,"is_optional":false,"is_seasoning":false,"sort_order":5},
           {"ingredient_name":"seven","quantity":"1.5～2","unit":"克","is_optional":false,"is_seasoning":false,"sort_order":6}
         ]}
        """#.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let remote = try decoder.decode(API.Recipe.self, from: data)
        let ingredients = RemoteMapper(members: [], actingMemberID: UUID()).recipe(remote).ingredients
        XCTAssertEqual(ingredients.prefix(4).map { $0.quantityText(language: .english) },
                       ["a few", "1.5–2 g", "1/2 cup", "to taste"])
        XCTAssertEqual(ingredients[2].amount, 0.5)
        XCTAssertEqual(ingredients[4].quantityText(language: .japanese), "適量")
        XCTAssertEqual(ingredients.suffix(2).map { $0.quantityText(language: .chinese) }, ["适量", "1.5～2克"])
    }

    func testChineseAndJapaneseKeepOriginalSpacingAndUnits() {
        for language in [AppLanguage.chinese, .japanese] {
            XCTAssertEqual(qtyText(300, "g", language: language), "300g")
            XCTAssertEqual(qtyText(2, "box", language: language), "2box")
            XCTAssertEqual(qtyText(1, "個", language: language), "1個")
            XCTAssertEqual(qtyText(4, "枚", language: language), "4枚")
            XCTAssertEqual(qtyText(2, "", language: language), "2")
        }
    }

    func testStoredUnitsUseDirectTranslationsBeforeAliases() {
        let cases = [
            ("个", "2個", "2"), ("盒", "2パック", "2 boxes"), ("袋", "2袋", "2 bags"),
            ("包", "2パック", "2 packs"), ("瓶", "2本", "2 bottles"), ("听", "2缶", "2 cans"),
            ("支", "2本", "2 sticks"), ("提", "2パック", "2 multipacks"), ("勺", "2大さじ", "2 tbsp"),
            ("杯", "2カップ", "2 cups"), (" K G ", "2 K G ", "2 K G "),
            (" KG ", "2kg", "2 kg"),
        ]
        for (unit, japanese, english) in cases {
            XCTAssertEqual(qtyText(2, unit, language: .chinese), "2\(unit)", unit)
            XCTAssertEqual(qtyText(2, unit, language: .japanese), japanese, unit)
            XCTAssertEqual(qtyText(2, unit, language: .english), english, unit)
        }
        for unit in ["g", "kg", "ml", "L"] {
            XCTAssertEqual(qtyText(2, unit, language: .japanese), "2\(unit)")
            XCTAssertEqual(qtyText(2, unit, language: .english), "2 \(unit)")
        }
        XCTAssertEqual(qtyText(1, "盒", language: .english), "1 box")
    }

    func testLocalizedRecipeUnitsSkipTheStoredUnitTable() {
        for unit in ["個", "本", "枚", "杯", "袋", "g"] {
            let ingredient = RecipeIngredient(name: "食材", amount: 2, unit: unit, sourceName: "食材")
            XCTAssertEqual(ingredient.quantityText(language: .japanese), "2\(unit)")
        }
        XCTAssertEqual(qtyText(2, "枚", source: .localized, language: .english), "2枚")
        XCTAssertEqual(qtyText(2, "slice", source: .localized, language: .english), "2 slices")
        XCTAssertEqual(qtyText(2, "slices", source: .localized, language: .english), "2 slices")
        XCTAssertEqual(qtyText(2, "g", source: .localized, language: .english), "2 g")

        let use = PrepUse(recipeName: "料理", ingredient: RecipeIngredient(name: "食材", amount: 1,
                                                                         unit: "杯", sourceName: "食材"))
        let line = PrepLine(id: "ingredient", name: "食材", item: nil, options: [], uses: [use, use])
        let previousLanguage = AppLanguage.testOverride
        AppLanguage.testOverride = .japanese
        defer { AppLanguage.testOverride = previousLanguage }
        XCTAssertEqual(line.totalText, "2杯")
    }

    func testMarketUnitsShowGramEquivalentsOnlyForStoredUnits() {
        XCTAssertEqual(qtyText(1.5, "斤", language: .english), "1.5 jin (750 g)")
        XCTAssertEqual(qtyText(2, "斤", language: .english), "2 jin (1000 g)")
        XCTAssertEqual(qtyText(1.5, "斤", language: .japanese), "1.5斤（750g）")
        XCTAssertEqual(qtyText(1.5, "两", language: .english), "1.5 liang (75 g)")
        XCTAssertEqual(qtyText(1.5, "两", language: .japanese), "1.5两（75g）")
        XCTAssertEqual(qtyText("", "斤", language: .english), "jin (500 g)")
        XCTAssertEqual(qtyText("", "斤", language: .japanese), "斤（500g）")
        XCTAssertEqual(qtyText("", "两", language: .english), "liang (50 g)")
        XCTAssertEqual(qtyText("", "两", language: .japanese), "两（50g）")
        XCTAssertEqual(qtyText(1.5, "斤", language: .chinese), "1.5斤")
        XCTAssertEqual(qtyText("", "两", language: .chinese), "两")
        XCTAssertEqual(qtyText(2, "斤", source: .localized, language: .japanese), "2斤")

        let range = RecipeIngredient(name: "肉", amount: nil, unit: "斤", rawQuantity: "1-2")
        XCTAssertEqual(range.quantityText(language: .english), "1–2 jin (500–1000 g)")
        let fraction = RecipeIngredient(name: "肉", amount: 0.5, unit: "两", rawQuantity: "1/2")
        XCTAssertEqual(fraction.quantityText(language: .english), "1/2 liang (25 g)")
    }

    func testStandaloneUnitLabelsUsePieceForEmptyEnglishCountSuffixes() {
        for unit in ["个", "只", "颗", "枚"] {
            XCTAssertEqual(QuantityDisplay.unitLabel(unit, language: .english), "piece")
            XCTAssertEqual(qtyText(3, unit, language: .english), "3")
            XCTAssertEqual(QuantityDisplay.unitLabel(unit, language: .chinese), unit)
        }
        XCTAssertEqual(QuantityDisplay.unitLabel("袋", language: .japanese), "袋")
        XCTAssertEqual(QuantityDisplay.unitLabel("袋", language: .english), "bag")
        XCTAssertEqual(QuantityDisplay.unitLabel("custom", language: .english), "custom")
    }

    func testPreformattedNumbersKeepTheirOriginalDigits() {
        XCTAssertEqual(qtyText("1.00", "cup", language: .english), "1.00 cup")
        XCTAssertEqual(qtyText("1,000", "cup", value: 1000, language: .english), "1,000 cups")
        XCTAssertEqual(qtyText("1,000", "g", value: 1000, language: .japanese), "1,000g")
        XCTAssertEqual(qtyText("", "g", language: .english), "g")
    }
}
