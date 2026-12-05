import Foundation

struct LexiconMatch: Decodable, Hashable {
    let conceptID: String
    let formID: String?

    private enum CodingKeys: String, CodingKey {
        case conceptID = "concept_id", formID = "form_id"
    }
}

final class IngredientLexicon: @unchecked Sendable {
    struct Rule: Decodable, Equatable {
        let fit: Fit
        let note: [String: String]

        func description(haveName: String) -> String {
            (note[AppLanguage.current.serverLocale] ?? note["zh-CN"] ?? "")
                .replacingOccurrences(of: "{have_name}", with: haveName)
        }
    }

    private struct Names: Decodable {
        let name: String
        let aliases: [String]
    }

    private struct Form: Decodable {
        let id: String
        let names: [String: [String]]
        let specNames: [String: [String]]?
    }

    private struct Concept: Decodable {
        let id: String
        let names: [String: Names]
        let forms: [Form]?
        let noSubstring: [String]?
    }

    private struct FitEntry: Decodable {
        let concept: String?
        let want: String
        let have: String
        let wantForm: String?
        let haveForm: String?
        let fit: Fit
        let note: [String: String]

        var rule: Rule { Rule(fit: fit, note: note) }
    }

    private struct Affixes: Decodable {
        let jaPrefixes: [String]?
        let jaSuffixes: [String]?
        let enModifiers: [String]?
        let zhDerivedSuffixes: [String]?
    }

    private struct Document: Decodable {
        let version: Int
        let concepts: [Concept]
        let substitutes: [FitEntry]
        let formFit: [FitEntry]
        let recipeAliases: [String: [String: String]]?
        let unresolved: [String]?
        let aliasPriority: [String: String]?
        let affixes: Affixes?
    }

    private struct RuleKey: Hashable {
        let want: LexiconMatch
        let have: LexiconMatch
    }

    private struct LookupKey: Hashable {
        let name: String
        let japanese: Bool
    }

    struct Resolution {
        let match: LexiconMatch?
        let normalizedName: String
    }

    private enum InvalidLexicon: Error { case document, alias }

    static let bundled: IngredientLexicon = {
        guard let url = Bundle.main.url(forResource: "ingredient_lexicon", withExtension: "json"),
              let lexicon = try? IngredientLexicon(data: Data(contentsOf: url)) else {
            preconditionFailure("Missing or invalid bundled ingredient lexicon")
        }
        return lexicon
    }()

    let version: Int
    private let concepts: [String: Concept]
    private let indexes: [String: [String: LexiconMatch]]
    private let substrings: [String]
    private let unresolved: Set<String>
    private let recipeAliases: [String: [String: LexiconMatch]]
    private let jaPrefixes: [String]
    private let jaSuffixes: [String]
    private let modifiers: Set<String>
    private let derivedSuffixes: [String]
    private let formRules: [RuleKey: Rule]
    private let substitutes: [RuleKey: Rule]
    private let targets: [String: Set<String>]

    private let cacheLock = NSLock()
    private var lookupCache: [LookupKey: Resolution] = [:]

    init(data: Data) throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let document = try decoder.decode(Document.self, from: data)
        guard document.version > 0, !document.concepts.isEmpty else { throw InvalidLexicon.document }
        version = document.version

        var concepts: [String: Concept] = [:]
        var candidates: [String: [String: Set<LexiconMatch>]] = [:]
        var excluded: Set<String> = []
        func add(_ labels: [String], locale: String, match: LexiconMatch) throws {
            for label in labels {
                let key = Self.normalize(label)
                guard !key.isEmpty else { throw InvalidLexicon.alias }
                candidates[locale, default: [:]][key, default: []].insert(match)
            }
        }
        for concept in document.concepts {
            guard concepts.updateValue(concept, forKey: concept.id) == nil else { throw InvalidLexicon.document }
            excluded.formUnion((concept.noSubstring ?? []).map(Self.normalize))
            for (locale, names) in concept.names {
                try add([names.name] + names.aliases, locale: locale,
                        match: LexiconMatch(conceptID: concept.id, formID: nil))
            }
            for form in concept.forms ?? [] {
                for (locale, labels) in form.names {
                    try add(labels, locale: locale, match: LexiconMatch(conceptID: concept.id, formID: form.id))
                }
            }
        }
        self.concepts = concepts

        var priorities: [String: String] = [:]
        for (alias, owner) in document.aliasPriority ?? [:] { priorities[Self.normalize(alias)] = owner }
        var indexes: [String: [String: LexiconMatch]] = [:]
        var exact: [String: LexiconMatch] = [:]
        for locale in ["en", "ja", "zh-CN"] {
            for (key, matches) in candidates[locale] ?? [:] {
                let owners = Set(matches.map(\.conceptID))
                var eligible = matches
                if owners.count > 1 {
                    guard let owner = priorities[key], owners.contains(owner) else { throw InvalidLexicon.alias }
                    eligible = matches.filter { $0.conceptID == owner }
                }
                let explicit = eligible.filter { $0.formID != nil }
                guard explicit.count <= 1, let match = explicit.first ?? eligible.first else {
                    throw InvalidLexicon.alias
                }
                indexes[locale, default: [:]][key] = match
                exact[key] = match
            }
        }
        self.indexes = indexes
        substrings = Self.longestFirst((indexes["zh-CN"] ?? [:]).keys.filter {
            $0.unicodeScalars.count >= 2 && !excluded.contains($0)
        })
        unresolved = Set((document.unresolved ?? []).map(Self.normalize))

        var recipeAliases: [String: [String: LexiconMatch]] = [:]
        for (path, aliases) in document.recipeAliases ?? [:] {
            for (alias, target) in aliases {
                guard let match = exact[Self.normalize(target)] else { throw InvalidLexicon.alias }
                recipeAliases[path, default: [:]][Self.normalize(alias)] = match
            }
        }
        self.recipeAliases = recipeAliases
        let affixes = document.affixes
        jaPrefixes = [""] + Self.longestFirst((affixes?.jaPrefixes ?? []).map(Self.normalize))
        jaSuffixes = [""] + Self.longestFirst((affixes?.jaSuffixes ?? []).map(Self.normalize))
        derivedSuffixes = (affixes?.zhDerivedSuffixes ?? []).map(Self.normalize)
        modifiers = Set((affixes?.enModifiers ?? []).map(Self.casefold))

        var forms: [RuleKey: Rule] = [:]
        for entry in document.formFit {
            guard let concept = entry.concept else { throw InvalidLexicon.document }
            let key = RuleKey(want: LexiconMatch(conceptID: concept, formID: entry.want),
                              have: LexiconMatch(conceptID: concept, formID: entry.have))
            forms[key] = entry.rule
        }
        formRules = forms

        var substitutes: [RuleKey: Rule] = [:]
        var targets: [String: Set<String>] = [:]
        for entry in document.substitutes {
            let key = RuleKey(want: LexiconMatch(conceptID: entry.want, formID: entry.wantForm),
                              have: LexiconMatch(conceptID: entry.have, formID: entry.haveForm))
            guard substitutes.updateValue(entry.rule, forKey: key) == nil else { throw InvalidLexicon.document }
            targets[entry.have, default: []].insert(entry.want)
        }
        self.substitutes = substitutes
        self.targets = targets
    }

    func resolve(_ name: String, recipePath: String? = nil, householdLocale: String? = nil) -> LexiconMatch? {
        resolution(name, recipePath: recipePath, householdLocale: householdLocale).match
    }

    func resolution(_ name: String, recipePath: String?, householdLocale: String?) -> Resolution {
        if let aliases = recipeAliases[recipePath ?? ""] {
            let key = Self.normalize(name)
            if let match = aliases[key] { return Resolution(match: match, normalizedName: key) }
        }
        let lookup = LookupKey(name: name, japanese: householdLocale == "ja")
        cacheLock.lock()
        let cached = lookupCache[lookup]
        cacheLock.unlock()
        if let cached { return cached }

        let key = Self.normalize(name)
        let result = Resolution(match: resolveUncached(name, key: key, japanese: lookup.japanese), normalizedName: key)
        cacheLock.lock()
        if lookupCache.count >= 8192 { lookupCache.removeAll(keepingCapacity: true) }
        lookupCache[lookup] = result
        cacheLock.unlock()
        return result
    }

    func preferredName(for concept: String, locale: String) -> String? {
        concepts[concept]?.names[locale]?.name
    }

    func formName(for concept: String, form: String, locale: String) -> String? {
        concepts[concept]?.forms?.first { $0.id == form }?.names[locale]?.first
    }

    func specForm(for concept: String, spec: String) -> String? {
        guard !spec.isEmpty, let forms = concepts[concept]?.forms else { return nil }
        let normalized = Self.normalize(spec)
        return forms.first { form in
            form.names.values.joined().contains { Self.normalize($0) == normalized } ||
                (form.specNames ?? [:]).values.joined().contains { normalized.contains(Self.normalize($0)) }
        }?.id
    }

    func formFit(want: LexiconMatch, have: LexiconMatch) -> Rule? {
        formRules[RuleKey(want: want, have: have)]
    }

    func substitutionTargets(for concept: String) -> Set<String> { targets[concept] ?? [] }

    func substitute(want: LexiconMatch, have: LexiconMatch) -> Rule? {
        let genericWant = LexiconMatch(conceptID: want.conceptID, formID: nil)
        let genericHave = LexiconMatch(conceptID: have.conceptID, formID: nil)
        return substitutes[RuleKey(want: want, have: have)] ??
            substitutes[RuleKey(want: want, have: genericHave)] ??
            substitutes[RuleKey(want: genericWant, have: have)] ??
            substitutes[RuleKey(want: genericWant, have: genericHave)]
    }

    private func resolveUncached(_ name: String, key: String, japanese: Bool) -> LexiconMatch? {
        guard !key.isEmpty, !unresolved.contains(key) else { return nil }
        let text = Self.stripBrackets(name.precomposedStringWithCompatibilityMapping)
        if Self.hasKana(text) { return resolveJapanese(key) }
        if text.utf8.allSatisfy({ $0 < 128 }), text.utf8.contains(where: { (65...90).contains($0) || (97...122).contains($0) }) {
            if let match = indexes["en"]?[key] { return match }
            let words = Self.casefold(text).split(separator: Self.wordSplit).map(String.init)
            let kept = words.filter { !modifiers.contains($0) }
            guard !kept.isEmpty, kept.count < words.count else { return nil }
            let reduced = Self.normalize(kept.joined(separator: " "))
            return unresolved.contains(reduced) ? nil : indexes["en"]?[reduced]
        }

        let chinese = indexes["zh-CN"] ?? [:]
        let japaneseIndex = indexes["ja"] ?? [:]
        if let match = japanese ? japaneseIndex[key] ?? chinese[key] : chinese[key] ?? japaneseIndex[key] {
            return match
        }
        for alias in substrings {
            guard let range = key.range(of: alias, options: [.backwards, .literal]) else { continue }
            let suffix = key[range.upperBound...]
            if !derivedSuffixes.contains(where: { suffix.hasPrefix($0) }) { return chinese[alias] }
        }
        return resolveJapanese(key)
    }

    private func resolveJapanese(_ key: String) -> LexiconMatch? {
        let index = indexes["ja"] ?? [:]
        if let match = index[key] { return match }
        var rests: Set<String> = []
        for prefix in jaPrefixes where key.hasPrefix(prefix) {
            let head = key.unicodeScalars.dropFirst(prefix.unicodeScalars.count)
            for suffix in jaSuffixes where String(head).hasSuffix(suffix) {
                let rest = String(head.dropLast(suffix.unicodeScalars.count))
                if !rest.isEmpty, rest != key, !unresolved.contains(rest) { rests.insert(rest) }
            }
        }
        for rest in Self.longestFirst(Array(rests)) {
            if let match = index[rest] { return match }
            if !Self.hasKana(rest), let match = indexes["zh-CN"]?[rest] { return match }
        }
        return nil
    }

    private static func longestFirst(_ names: [String]) -> [String] {
        names.sorted {
            let a = $0.unicodeScalars, b = $1.unicodeScalars
            return a.count == b.count ? a.lexicographicallyPrecedes(b) : a.count > b.count
        }
    }

    private static func hasKana(_ name: String) -> Bool {
        name.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x31F0...0x31FF).contains($0.value) }
    }

    private static func casefold(_ text: String) -> String {
        text.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static let brackets = /\([^()]*\)|【[^【】]*】/
    private static let prefix = /^(?:新鲜|有机|冷冻|冰鲜|进口|散装|精品|带皮|国産|冷凍|有機|輸入|生鮮|(?:fresh|organic|frozen|imported)\b[\s-]*)/
    private static let lastWord = /[a-z]+$/
    private static let wordSplit = /[\s\-_,\/&+]+/
    private static let whitespace = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\u{001C}\u{001D}\u{001E}\u{001F}\u{0085}"))

    private static func stripBrackets(_ text: String) -> String {
        var result = text
        while result.contains(brackets) { result = result.replacing(brackets, with: "") }
        return result
    }

    private static let plurals = [
        "tomatoes": "tomato", "potatoes": "potato", "leaves": "leaf", "knives": "knife", "olives": "olive",
    ]

    static func normalize(_ name: String) -> String {
        var text = stripBrackets(casefold(name.precomposedStringWithCompatibilityMapping))
            .trimmingCharacters(in: whitespace)
        while let match = text.firstMatch(of: prefix) {
            let rest = text[match.range.upperBound...].trimmingCharacters(in: whitespace)
            guard !rest.isEmpty else { break }
            text = rest
        }
        text = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            (0x30A1...0x30F6).contains(scalar.value) ? UnicodeScalar(scalar.value - 0x60)! : scalar
        }))
        if let match = text.firstMatch(of: lastWord) {
            let word = String(match.output)
            let singular: String
            if let irregular = plurals[word] { singular = irregular }
            else if word.count > 4, word.hasSuffix("ies") { singular = word.dropLast(3) + "y" }
            else if word.count > 4, ["ches", "shes", "xes", "sses", "zzes"].contains(where: word.hasSuffix) {
                singular = String(word.dropLast(2))
            } else if word.count > 3, word.hasSuffix("s"),
                      !["ss", "us", "is", "ous"].contains(where: word.hasSuffix) {
                singular = String(word.dropLast())
            } else { singular = word }
            text.replaceSubrange(match.range, with: singular)
        }
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { !whitespace.contains($0) }))
    }
}
