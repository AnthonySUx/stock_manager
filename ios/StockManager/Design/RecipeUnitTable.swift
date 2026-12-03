import Foundation

/// Reads the same data used to translate recipes on the server. The app uses
/// display labels and gram equivalents without applying the recipe conversion factor.
struct RecipeUnitTable: Decodable {
    struct Entry: Decodable {
        let ja: String
        let en: String
        let display: [String: String]?
        let grams: Double?

        func name(in language: AppLanguage) -> String {
            display?[language.rawValue] ?? (language == .japanese ? ja : en)
        }
    }

    let units: [String: Entry]

    static let bundled: RecipeUnitTable = {
        guard let url = Bundle.main.url(forResource: "recipe_units", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode(RecipeUnitTable.self, from: data) else {
            return RecipeUnitTable(units: [:])
        }
        return table
    }()

    func entry(for unit: String) -> Entry? {
        units[unit] ?? units[Matcher.unitKey(unit)]
    }
}
