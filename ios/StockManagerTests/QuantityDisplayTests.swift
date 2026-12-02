import XCTest
@testable import StockManager

final class QuantityDisplayTests: XCTestCase {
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
