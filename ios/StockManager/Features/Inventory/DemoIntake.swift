import Foundation

enum DemoIntakeSample: CaseIterable {
    case text, voice, supermarketReceipt, neighborhoodReceipt, drinksPhoto, fridgePhoto

    var mode: AIIntakeView.Mode {
        switch self {
        case .text: return .text
        case .voice: return .voice
        case .supermarketReceipt, .neighborhoodReceipt: return .receipt
        case .drinksPhoto, .fridgePhoto: return .photo
        }
    }

    var label: String {
        switch self {
        case .text: return L("文字")
        case .voice: return L("语音")
        case .supermarketReceipt: return L("盒马小票 · 11月26日")
        case .neighborhoodReceipt: return L("社区超市小票 · 11月24日")
        case .drinksPhoto: return L("一箱可乐")
        case .fridgePhoto: return L("冰箱里一层的照片")
        }
    }

    var input: String {
        switch self {
        case .text: return L("土鸡蛋30枚，纯牛奶2盒，西兰花1颗，五花肉500g，抽纸1提，猫砂2袋")
        case .voice: return L("买了两斤五花肉，一把小葱，还有一盒嫩豆腐和六罐可乐")
        case .supermarketReceipt: return L("土鸡蛋30枚，纯牛奶2盒，西兰花1颗，三文鱼1份，抽纸1提，洗洁精1瓶")
        case .neighborhoodReceipt: return L("挂面2把，生抽1瓶，苹果6个，猫粮2kg")
        case .drinksPhoto: return L("可乐24罐")
        case .fridgePhoto: return L("老酸奶4杯，西红柿6个，青椒3个，土鸡蛋10枚")
        }
    }
}

/// Local demo only. The server supplies its own intake candidates.
enum AIParser {
    private static let chineseNumbers = ["一": "1", "两": "2", "二": "2", "三": "3", "四": "4", "五": "5",
                                         "六": "6", "七": "7", "八": "8", "九": "9", "十": "10"]
    private static let englishUnits = [
        "carton": "carton", "cartons": "carton", "box": "box", "boxes": "box",
        "bag": "bag", "bags": "bag", "pack": "pack", "packs": "pack",
        "bunch": "bunch", "bunches": "bunch", "head": "head", "heads": "head",
        "bottle": "bottle", "bottles": "bottle", "can": "can", "cans": "can",
        "cup": "cup", "cups": "cup", "fillet": "fillet", "fillets": "fillet",
        "oz": "oz", "fl oz": "fl oz", "lb": "lb", "lbs": "lb", "g": "g", "kg": "kg",
        "ml": "ml", "pcs": "pcs",
    ]

    private static let japaneseUnits = ["パック", "カップ", "ロール", "個", "本", "枚", "株", "袋", "束", "缶", "箱", "切れ", "kg", "g", "ml"]

    static func parse(_ raw: String, store: AppStore) -> [AICandidate] {
        let content = MockData.Content(.current)
        let separator: String
        switch content.language {
        case .english: separator = #"(?i)^\s*I (?:bought|picked up|got)\s+|\band\b|[,;\n]|[.!?](?=\s|$)"#
        case .japanese: separator = #"[、，,。;；\n]|を買いました(?=[。!?！]?$)|を買った(?=[。!?！]?$)"#
        default: separator = #"买了|还有|以及|另外|和|[，,、;；\n。]"#
        }
        return raw
            .replacingOccurrences(of: separator, with: "\n", options: .regularExpression)
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .compactMap { part in
                let parsed = content.language == .english ? englishLine(part) : countedLine(part, language: content.language)
                guard !parsed.name.isEmpty else { return nil }
                let salmon = L("三文鱼")
                let key = content.stockKey(for: parsed.name)
                    ?? (parsed.name.caseInsensitiveCompare(salmon) == .orderedSame ? "三文鱼" : parsed.name)
                let name = key == "三文鱼" ? salmon : content.name(key)
                let category = Matcher.guessSubcategoryName(key).map { content.subcategory($0, for: key) }
                let sub = store.items.first { $0.name == name }?.subcategoryID
                    ?? store.guessSubcategory(for: name)
                    ?? category.flatMap { store.subID(named: $0) }
                let food = sub.flatMap { store.sub($0)?.sub.entersRecipes } ?? false
                var review = parsed.review
                if parsed.unit == "斤" { review = L("单位是“斤”，不会自动换算成克") }
                if key == "三文鱼" && store.intake.mode == .receipt {
                    review = L("小票上这行有点模糊，核对一下数量")
                }
                return AICandidate(name: name, qty: parsed.quantity, unit: parsed.unit ?? content.unit("个"),
                                   subcategoryID: sub, expiryDays: food ? defaultDays(key) : nil, needsReview: review)
            }
    }

    private typealias Line = (name: String, quantity: String, unit: String?, review: String?)

    private static func englishLine(_ text: String) -> Line {
        guard let match = text.firstMatch(of: /(?i)^(a dozen|one dozen|a|an|[0-9]+(?:\.[0-9]+)?)\s+(.+)$/) else {
            return missingQuantity(text)
        }
        let quantity: String
        switch match.1.lowercased() {
        case "a dozen", "one dozen": quantity = "12"
        case "a", "an": quantity = "1"
        default: quantity = String(match.1)
        }
        let rest = String(match.2)
        if let measure = rest.firstMatch(of: /(?i)^(fl oz|\S+)\s+(?:of\s+)?(.+)$/),
           let unit = englishUnits[measure.1.lowercased()] {
            return (String(measure.2), quantity, unit, nil)
        }
        return (rest, quantity, "pcs", nil)
    }

    private static func countedLine(_ text: String, language: AppLanguage) -> Line {
        let units = language == .japanese ? japaneseUnits :
            (Matcher.commonUnits + ["枚", "颗", "斤", "份", "杯", "支", "听", "只"]).sorted { $0.count > $1.count }
        var text = text
        if language == .japanese {
            // Only fold the numeric fields. Keep Japanese kana in their original width.
            text = text.map { character in
                if let code = character.unicodeScalars.first, (0xFF10...0xFF19).contains(code.value),
                   let value = UnicodeScalar(code.value - 0xFEE0) { return String(value) }
                if character == "．" { return "." }
                return String(character)
            }.joined()
        } else {
            text = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
            for (word, number) in chineseNumbers {
                for unit in units { text = text.replacingOccurrences(of: word + unit, with: number + unit) }
            }
        }
        guard let range = text.range(of: #"[0-9]+(?:\.[0-9]+)?"#, options: .regularExpression) else {
            return missingQuantity(text)
        }
        let quantity = String(text[range])
        let before = text[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        let after = text[range.upperBound...].trimmingCharacters(in: .whitespaces)
        if let unit = units.first(where: { after.hasPrefix($0) }) {
            let name = before.isEmpty ? after.dropFirst(unit.count).trimmingCharacters(in: .whitespaces) : before
            return (name, quantity, unit, nil)
        }
        if let unit = units.first(where: { before.hasSuffix($0) }), !after.isEmpty {
            return (after, quantity, unit, nil)
        }
        return (before.isEmpty ? after : before, quantity, nil, L("没认出单位，请补上"))
    }

    private static func missingQuantity(_ name: String) -> Line {
        (name, "1", nil, L("没写数量，先按 1 处理"))
    }

    static func defaultDays(_ name: String) -> Int? {
        let s = Matcher.guessSubcategoryName(name)
        switch s {
        case "蔬菜": return 3
        case "水果": return 7
        case "肉禽", "水产": return 2
        case "蛋奶": return name.contains("蛋") ? 14 : 7
        case "主食": return 90
        case "调味": return 365
        default: return nil
        }
    }
}
