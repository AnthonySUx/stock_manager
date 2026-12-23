import SwiftUI

/// The source controls display only. Stored units still drive matching and conversion.
enum UnitSource: String, Codable {
    case stored
    case localized
}

/// 单位只在显示时处理，存储和换算仍使用原值。
func qtyText(_ value: Double, _ unit: String, source: UnitSource = .stored, language: AppLanguage = .current) -> String {
    qtyText(fmt(value), unit, value: value, source: source, language: language)
}

/// 保留已有的数字格式，例如草稿中的手填数字和服务器预览的本地数字格式。
func qtyText(_ number: String, _ unit: String, value: Double? = nil, source: UnitSource = .stored,
             language: AppLanguage = .current) -> String {
    let value = value ?? parseNumber(number)
    let display = QuantityDisplay(unit, value: value, source: source, language: language)
    return formattedQuantity(number, display: display)
}

private func formattedQuantity(_ number: String, display: QuantityDisplay) -> String {
    guard !number.isEmpty else { return display.unit }
    guard !display.unit.isEmpty else { return number }
    return number + (display.usesSpace ? " " : "") + display.unit
}

fileprivate enum UnitAmount {
    case value(Double)
    case fraction(Double)
    case range(Double, Double)

    var isSingular: Bool {
        switch self {
        case .value(let value): return value == 1
        case .fraction(let value): return value > 0 && value <= 1
        case .range: return false
        }
    }

    func gramsText(perUnit: Double, language: AppLanguage) -> String {
        func format(_ value: Double) -> String {
            value.formatted(.number.locale(Locale(identifier: "en_US_POSIX"))
                .grouping(.never).precision(.fractionLength(0...9)))
        }

        switch self {
        case .value(let value), .fraction(let value): return format(value * perUnit)
        case .range(let lower, let upper):
            let separator = language == .japanese ? "〜" : "–"
            return format(lower * perUnit) + separator + format(upper * perUnit)
        }
    }
}

extension RecipeIngredient {
    var unitSource: UnitSource { sourceName == nil ? .stored : .localized }

    func quantityText(language: AppLanguage = .current) -> String {
        if let rawQuantity {
            if let range = rawQuantity.firstMatch(of: /^([0-9]+(?:\.[0-9]+)?)\s*[-–—~～－〜到至]\s*([0-9]+(?:\.[0-9]+)?)$/),
               let lower = Double(range.1), let upper = Double(range.2) {
                let text = language.resolved == .english ? "\(range.1)–\(range.2)" : rawQuantity
                let display = QuantityDisplay(unit, amount: .range(lower, upper), source: unitSource, language: language)
                return formattedQuantity(text, display: display)
            }
            // A proper fraction takes the singular unit in English ("1/2 cup").
            let parsed = amount ?? parseNumber(rawQuantity)
            let quantity = parsed.map { rawQuantity.contains("/") ? UnitAmount.fraction($0) : .value($0) }
            let display = QuantityDisplay(unit, amount: quantity, source: unitSource, language: language)
            return formattedQuantity(rawQuantity, display: display)
        }
        return amount.map { qtyText($0, unit, source: unitSource, language: language) }
            ?? qtyText("", unit, source: unitSource, language: language)
    }
}

extension ShoppingItem {
    func quantityText(_ quantity: Double, language: AppLanguage = .current) -> String {
        qtyText(quantity, unit, source: unitSource, language: language)
    }
}

struct QuantityDisplay {
    private static let plurals = [
        "box": "boxes", "bag": "bags", "bottle": "bottles", "can": "cans",
        "roll": "rolls", "bunch": "bunches", "head": "heads", "piece": "pieces",
        "slice": "slices", "tube": "tubes", "cup": "cups", "bulb": "bulbs",
        "fillet": "fillets", "pack": "packs", "carton": "cartons", "jar": "jars",
        "loaf": "loaves", "clove": "cloves", "sheet": "sheets", "floret": "florets",
        "bowl": "bowls", "drop": "drops", "serving": "servings", "leaf": "leaves",
        "ring": "rings", "section": "sections", "handful": "handfuls", "pinch": "pinches",
        "capful": "capfuls", "small piece": "small pieces", "short section": "short sections",
        "small box": "small boxes", "thumb-sized piece": "thumb-sized pieces",
        "multipack": "multipacks", "stick": "sticks",
    ]

    let unit: String
    let usesSpace: Bool

    init(_ unit: String, value: Double?, source: UnitSource = .stored, language: AppLanguage = .current) {
        self.init(unit, amount: value.map(UnitAmount.value), source: source, language: language)
    }

    fileprivate init(_ unit: String, amount: UnitAmount?, source: UnitSource, language: AppLanguage) {
        let language = language.resolved
        let entry = language != .chinese && source == .stored ? RecipeUnitTable.bundled.entry(for: unit) : nil
        let name = entry?.name(in: language) ?? unit
        usesSpace = language == .english && name.range(of: #"^\p{Latin}"#, options: .regularExpression) != nil
        if let grams = entry?.grams {
            let total = (amount ?? .value(1)).gramsText(perUnit: grams, language: language)
            self.unit = language == .japanese ? "\(name)（\(total)g）" : "\(name) (\(total) g)"
        } else if usesSpace, let amount {
            if amount.isSingular {
                self.unit = name == "pcs" ? "pc" : name
            } else {
                self.unit = Self.plurals[name] ?? name
            }
        } else {
            self.unit = name
        }
    }

    /// A standalone option needs a readable label even when the count suffix is empty.
    static func unitLabel(_ unit: String, language: AppLanguage = .current) -> String {
        let display = QuantityDisplay(unit, value: nil, language: language)
        return language.resolved == .english && !unit.isEmpty && display.unit.isEmpty ? "piece" : display.unit
    }

    /// 基线对齐的数值组件保留中日现有字距。
    var spacing: CGFloat { usesSpace ? 4 : 2 }
}

// 定数量的统一做法：先给一个聪明的默认值 → 加减号一键微调 → 点数字才自由输入（最后手段）。

enum QuantityContext {
    /// 用掉一部分：做饭扣减、消耗。包装类可以只用一点（0.1）。
    case use
    /// 按整包计数：库存数量、入库、购物、补货量。包装类按整包（1）。
    case stock
}

enum QuantityStep {
    private static let fine: Set<String> = ["g", "ml"]
    private static let big: Set<String> = ["kg", "l", "斤", "两"]
    private static let package: Set<String> = ["盒", "包", "瓶", "把", "头", "块"]

    /// 步长规则：
    /// - 克重 / 容量（g、ml）：库存或当前量 < 1000 时 10，≥ 1000 时 50
    /// - 大单位（kg、L、斤、两）：0.1
    /// - 包装类（盒、袋/包、瓶、把、头、块）：用掉时 0.1，入库 / 购物时 1
    /// - 计数类（个/枚/只/颗、根/条、瓣、片、支、节、卷、提、罐、杯、份）及其他：1
    static func step(unit: String, reference: Double, context: QuantityContext) -> Double {
        let k = Matcher.unitKey(unit)
        if fine.contains(k) { return reference >= 1000 ? 50 : 10 }
        if big.contains(k) { return 0.1 }
        if package.contains(k) { return context == .use ? 0.1 : 1 }
        return 1
    }
}

/// − 数量 ＋ 。数字可点，弹出键盘输入。
struct QtyStepper: View {
    @Binding var value: Double?
    var unit: String
    var unitSource: UnitSource = .stored
    var context: QuantityContext = .stock
    var perDay = false
    var min: Double = 0
    var max: Double? = nil
    /// nil 时显示的字（比如“不写”“默认 3”）；为 nil 表示不允许空
    var emptyLabel: String? = nil
    /// 0 时显示的字（比如扣减里的“不扣”）
    var zeroLabel: String? = nil
    var title: String = L("数量")
    var fractionDigits: Int? = nil
    var clampsTypedInput = true

    @State private var tooLarge = false
    @State private var typing = false
    @State private var input = ""
    @State private var invalidNumber = false

    private var step: Double {
        QuantityStep.step(unit: formattedUnit(unit), reference: Swift.max(value ?? 0, max ?? 0), context: context)
    }

    private func formattedNumber(_ value: Double) -> String {
        guard let fractionDigits else { return editableQuantity(value) }
        return value.formatted(.number.grouping(.never).precision(.fractionLength(0...fractionDigits)))
    }

    private func quantityText(_ value: Double) -> String {
        qtyText(formattedNumber(value), unit, value: value, source: unitSource)
    }

    private func formattedUnit(_ unit: String) -> String {
        guard perDay else { return unit }
        return unit.isEmpty ? L("/天") : L("\(unit)/天")
    }

    private var decrease: some View {
        button("minus", enabled: value.map { $0 > min + 0.0001 || emptyLabel != nil } ?? false) {
            guard let v = value else { return }
            if v <= min + 0.0001, emptyLabel != nil { value = nil; return }
            set(v - step)
        }
        .accessibilityLabel("减少")
    }

    private var increase: some View {
        button("plus", enabled: max.map { (value ?? 0) < $0 - 0.0001 } ?? true) {
            set((value ?? (min > 0 ? min - step : 0)) + step)
        }
        .accessibilityLabel("增加")
    }

    private func amount(stacked: Bool) -> some View {
        let display = QuantityDisplay(unit, value: value, source: unitSource)
        let displayUnit = formattedUnit(display.unit)
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: display.spacing))
        return Button { input = value.map(formattedNumber) ?? ""; typing = true } label: {
            layout {
                if let v = value, !(v == 0 && zeroLabel != nil) {
                    Text(formattedNumber(v)).font(.data(.headline)).foregroundStyle(Tone.ink)
                        .contentTransition(.numericText(value: v))
                    if !displayUnit.isEmpty { Text(displayUnit).font(.caption.weight(.medium)).foregroundStyle(Tone.inkSoft) }
                } else {
                    Text(value == nil ? (emptyLabel ?? "—") : (zeroLabel ?? "0"))
                        .font(.subheadline.weight(.medium)).foregroundStyle(Tone.inkFaint)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: stacked ? 0 : 52, minHeight: 32)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)：\(value.map { perDay ? L("\(quantityText($0))/天") : quantityText($0) } ?? (emptyLabel ?? L("未填")))，点按输入")
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                decrease
                amount(stacked: false)
                increase
            }
            .fixedSize(horizontal: true, vertical: false)
            .background(Tone.wash, in: Capsule())
            VStack(spacing: 0) {
                amount(stacked: true).padding(.horizontal, 4)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        decrease
                        increase
                    }
                    VStack(spacing: 0) {
                        decrease
                        increase
                    }
                }
            }
            .background(Tone.wash, in: RoundedRectangle(cornerRadius: 18))
        }
        .animation(Motion.snappy, value: value)
        .alert(L("数量不能超过 999999999.999"), isPresented: $tooLarge) {}
        .alert(L("数量要填数字，比如 2 或 0.5"), isPresented: $invalidNumber) {}
        .alert(title, isPresented: $typing) {
            TextField(formattedNumber(value ?? 0), text: $input).keyboardType(.decimalPad)
            Button("取消", role: .cancel) {}
            Button("好") {
                let t = input.trimmingCharacters(in: .whitespaces)
                if t.isEmpty {
                    if emptyLabel != nil { value = nil }
                    return
                }
                guard let v = parseNumber(t) else { invalidNumber = true; return }
                guard v.isFinite, v <= maxStockQuantity else { tooLarge = true; return }
                if clampsTypedInput { set(v) } else { value = v }
            }
        } message: {
            if let max { Text(L("最多 \(quantityText(max))")) }
        }
    }

    private func button(_ symbol: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            Image(systemName: symbol)
                .font(.footnote.weight(.bold))
                .foregroundStyle(enabled ? AnyShapeStyle(.tint) : AnyShapeStyle(Tone.inkFaint))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .buttonRepeatBehavior(.enabled)
    }

    private func set(_ raw: Double) {
        guard raw <= maxStockQuantity else {
            tooLarge = true
            return
        }
        let scale = pow(10.0, Double(fractionDigits ?? 3))
        var v = (raw * scale).rounded() / scale
        v = Swift.max(min, v)
        if let max { v = Swift.min(max, v) }
        value = v
    }
}

extension QtyStepper {
    /// 表单里的数量是字符串：包一层
    init(text: Binding<String>, unit: String, unitSource: UnitSource = .stored, context: QuantityContext = .stock,
         perDay: Bool = false, min: Double = 0, max: Double? = nil, emptyLabel: String? = nil, title: String = L("数量")) {
        self.init(value: Binding(get: { parseNumber(text.wrappedValue) },
                                 set: { text.wrappedValue = $0.map(editableQuantity) ?? "" }),
                  unit: unit, unitSource: unitSource, context: context, perDay: perDay, min: min, max: max, emptyLabel: emptyLabel, title: title)
    }
}
