import XCTest
@testable import StockManager

final class AppLanguageTests: XCTestCase {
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
