import XCTest
@testable import StockManager

final class QuantityDisplayTests: XCTestCase {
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
        XCTAssertEqual(qtyText(1, "pcs", language: .japanese), "1pcs")
    }

    func testEnglishSpacingDependsOnFirstCharacter() {
        XCTAssertEqual(qtyText(300, "g", language: .english), "300 g")
        XCTAssertEqual(qtyText(64, "fl oz", language: .english), "64 fl oz")
        XCTAssertEqual(qtyText(12, "pcs", language: .english), "12 pcs")
        XCTAssertEqual(qtyText(2, "L", language: .english), "2 L")
        XCTAssertEqual(qtyText(2, "échantillon", language: .english), "2 échantillon")
        XCTAssertEqual(qtyText(2, "袋", language: .english), "2袋")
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

    func testChineseAndJapaneseKeepOriginalSpacingAndUnits() {
        for language in [AppLanguage.chinese, .japanese] {
            XCTAssertEqual(qtyText(300, "g", language: language), "300g")
            XCTAssertEqual(qtyText(2, "box", language: language), "2box")
            XCTAssertEqual(qtyText(1, "個", language: language), "1個")
            XCTAssertEqual(qtyText(4, "枚", language: language), "4枚")
            XCTAssertEqual(qtyText(2, "", language: language), "2")
        }
    }

    func testPreformattedNumbersKeepTheirOriginalDigits() {
        XCTAssertEqual(qtyText("1.00", "cup", language: .english), "1.00 cup")
        XCTAssertEqual(qtyText("1,000", "cup", value: 1000, language: .english), "1,000 cups")
        XCTAssertEqual(qtyText("1,000", "g", value: 1000, language: .japanese), "1,000g")
        XCTAssertEqual(qtyText("", "g", language: .english), "g")
    }
}
