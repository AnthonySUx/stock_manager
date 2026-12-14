import SwiftUI
import UIKit

// MARK: - Color primitives

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255,
                  alpha: alpha)
    }

    static func dynamic(_ light: UInt32, _ dark: UInt32) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) }
    }
}

extension Color {
    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: .dynamic(light, dark))
    }
}

/// 一张色卡：底、卡片、凹陷、三级文字、分割线、主色、辅助色、四个状态色。
/// 每个颜色都有浅色 / 深色两个版本。
struct ColorCard {
    typealias Pair = (light: UInt32, dark: UInt32)
    let paper: Pair, card: Pair, wash: Pair
    let ink: Pair, inkSoft: Pair, inkFaint: Pair, hairline: Pair
    let accent: Pair, accent2: Pair
    let expired: Pair, urgent: Pair, soon: Pair, fresh: Pair, restock: Pair
    let shadow: Pair

    // 小字还会出现在纸色背景上，图标颜色在这里达不到正文对比度。
    var secondaryText: Pair { (0x5C554E, inkSoft.dark) }
    var warningText: Pair { (0x855A12, soon.dark) }
}

/// 当前生效的色卡。Tone 里的每个颜色在渲染时才去读它，所以切换配色 = 整套一起换。
enum ThemeRuntime {
    nonisolated(unsafe) static var palette: Palette = .terracotta
}

private func live(_ pick: @escaping (ColorCard) -> ColorCard.Pair) -> UIColor {
    UIColor { trait in
        let p = pick(ThemeRuntime.palette.colors)
        return UIColor(hex: trait.userInterfaceStyle == .dark ? p.dark : p.light)
    }
}

/// 全 App 只从这里取颜色。状态色只出现在小圆点、细条和数字上，从不大面积铺色。
enum Tone {
    static let inkUI = live(\.ink)
    static let paperUI = live(\.paper)

    static let paper = Color(uiColor: paperUI)
    static let card = Color(uiColor: live(\.card))
    /// 卡片里的凹陷区（输入、胶囊、轨道）
    static let wash = Color(uiColor: live(\.wash))
    static let ink = Color(uiColor: inkUI)
    static let inkSoft = Color(uiColor: live(\.inkSoft))
    static let secondaryText = Color(uiColor: live(\.secondaryText))
    static let warningText = Color(uiColor: live(\.warningText))
    static let inkFaint = Color(uiColor: live(\.inkFaint))
    static let hairline = Color(uiColor: live(\.hairline))
    static let shadow = Color(uiColor: live(\.shadow))

    static let accent = Color(uiColor: live(\.accent))
    /// 辅助色：数据图形里的“中性进度”（购物进度环、备齐分段格、分布条里的正常库存）
    static let accent2 = Color(uiColor: live(\.accent2))

    // 状态：按后果排的紧急度
    static let expired = Color(uiColor: live(\.expired))
    static let urgent = Color(uiColor: live(\.urgent))
    static let soon = Color(uiColor: live(\.soon))
    static let fresh = Color(uiColor: live(\.fresh))
    static let restock = Color(uiColor: live(\.restock))
}

// MARK: - Palette（三张完整色卡）

enum Palette: String, CaseIterable, Identifiable {
    case terracotta, pine, plum

    var id: String { rawValue }

    var title: String {
        switch self {
        case .terracotta: return L("暖陶")
        case .pine: return L("松绿")
        case .plum: return L("梅子")
        }
    }

    var subtitle: String {
        switch self {
        case .terracotta: return L("陶土 · 可可 · 橄榄")
        case .pine: return L("松针 · 湖蓝 · 青玉")
        case .plum: return L("梅子 · 雾蓝 · 鼠尾草")
        }
    }

    var colors: ColorCard {
        switch self {
        case .terracotta:
            // 暖：陶土、可可、橄榄。底是带一点温度的灰白（不是米黄），墨色偏棕
            return ColorCard(
                paper: (0xF5F2EF, 0x14110F), card: (0xFFFFFF, 0x1F1B18), wash: (0xEEE9E4, 0x2B2622),
                ink: (0x26201B, 0xF3EEE9), inkSoft: (0x7A7067, 0xAEA49A), inkFaint: (0xB5ACA3, 0x6E655E), hairline: (0xE8E2DC, 0x332D29),
                accent: (0xC0532E, 0xEC8B63), accent2: (0x8A6A50, 0xC9A88A),
                expired: (0xB0412A, 0xEF735A), urgent: (0xD9772A, 0xF2A35F), soon: (0xC29A38, 0xDEC072),
                fresh: (0x7A8F4E, 0xAFC384), restock: (0x7A6E96, 0xAEA3CF),
                shadow: (0x3A2A1E, 0x000000))
        case .pine:
            // 清：松针、湖蓝、青玉。底是微冷的灰绿，墨色偏青；状态色也更冷更通透
            return ColorCard(
                paper: (0xEEF3F1, 0x0B110F), card: (0xFFFFFF, 0x161F1C), wash: (0xE3EBE8, 0x202A27),
                ink: (0x10201B, 0xE7F1ED), inkSoft: (0x586C66, 0x95A9A3), inkFaint: (0x9BAAA5, 0x5A6A65), hairline: (0xDAE4E0, 0x27322F),
                accent: (0x2C6B52, 0x72C29B), accent2: (0x3F7AA6, 0x86B6DE),
                expired: (0xCF4049, 0xF27A7E), urgent: (0xE08A2E, 0xF2B266), soon: (0xB0A82A, 0xD9D168),
                fresh: (0x2A9C7E, 0x6FD3B4), restock: (0x3D6CC4, 0x8EB0F0),
                shadow: (0x0F2C25, 0x000000))
        case .plum:
            // 柔：梅子、雾蓝、鼠尾草。底是淡玫瑰灰，墨色偏紫；状态色偏莓果与焦糖
            return ColorCard(
                paper: (0xF6F1F3, 0x130F12), card: (0xFFFFFF, 0x1F191D), wash: (0xEFE7EB, 0x2B2428),
                ink: (0x2A1822, 0xF5ECF0), inkSoft: (0x7B6670, 0xAE9CA5), inkFaint: (0xB8A6AE, 0x6F6069), hairline: (0xEADFE4, 0x342B30),
                accent: (0x8C3D60, 0xDA8DAF), accent2: (0x6A8AA6, 0xA3BED6),
                expired: (0xC42E5A, 0xF26F90), urgent: (0xD5684A, 0xF29A7A), soon: (0xC08E5C, 0xE0BC8E),
                fresh: (0x6C9A86, 0x9CCBB5), restock: (0x7D6FBF, 0xB2A8E6),
                shadow: (0x33202A, 0x000000))
        }
    }

    private func color(_ p: ColorCard.Pair) -> Color { .dynamic(p.light, p.dark) }

    /// 固定取本色卡（用于设置页的色卡预览，不受当前配色影响）
    var accent: Color { color(colors.accent) }
    var accent2: Color { color(colors.accent2) }
    var paperColor: Color { color(colors.paper) }
    var cardColor: Color { color(colors.card) }
    var inkColor: Color { color(colors.ink) }
    var inkSoftColor: Color { color(colors.inkSoft) }
    var washColor: Color { color(colors.wash) }
    var statusColors: [Color] { [colors.expired, colors.urgent, colors.soon, colors.fresh, colors.restock].map(color) }

    /// 主卡片的一层极淡的主色光
    var glow: [Color] {
        let a = colors.accent, c = colors.card
        return [Color(uiColor: UIColor { t in
            let dark = t.userInterfaceStyle == .dark
            return UIColor(hex: dark ? a.dark : a.light).withAlphaComponent(dark ? 0.10 : 0.07)
        }), color(c).opacity(0)]
    }
}

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return L("跟随系统")
        case .light: return L("浅色")
        case .dark: return L("深色")
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

// MARK: - Spacing / radius / elevation（全 App 只用这几档）

enum Space {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let s: CGFloat = 12
    static let m: CGFloat = 16
    static let l: CGFloat = 20
    static let xl: CGFloat = 28
    /// 两个大区块之间
    static let section: CGFloat = 36
    /// 页面左右边距
    static let page: CGFloat = 20
}

enum Radius {
    /// 卡片、封面
    static let card: CGFloat = 26
    /// 卡片内部的块、输入框
    static let inner: CGFloat = 16
    /// 小方块图标、缩略图
    static let tile: CGFloat = 12
}

extension View {
    /// 唯一一种阴影：很淡、很散，只负责把卡片从底上托起来
    func softShadow() -> some View {
        self.shadow(color: Tone.shadow.opacity(0.06), radius: 18, x: 0, y: 8)
            .shadow(color: Tone.shadow.opacity(0.04), radius: 2, x: 0, y: 1)
    }
}

// MARK: - Typography
//
// 四个层级：
//   Display  粗大标题 / 菜名主角        —— heavy，字距收紧
//   Title    区块标题                  —— bold
//   Data     数字（剩余天数、数量、计数）—— SF Rounded bold，等宽数字
//   Label    小号标签 / 眉题             —— semibold，字距放开，弱色

extension Font {
    static func display(_ style: Font.TextStyle = .largeTitle, weight: Font.Weight = .heavy) -> Font {
        .system(style, design: .default, weight: weight)
    }
    static func title(_ style: Font.TextStyle = .title2) -> Font {
        .system(style, design: .default, weight: .bold)
    }
    static func data(_ style: Font.TextStyle = .title, weight: Font.Weight = .bold) -> Font {
        .system(style, design: .rounded, weight: weight).monospacedDigit()
    }
    static var label: Font { .system(.caption2, design: .default, weight: .semibold) }
}

extension Text {
    /// 小号眉题：弱色、放开字距
    func eyebrow(_ color: Color = Tone.inkSoft) -> some View {
        self.font(.label).tracking(1.4).foregroundStyle(color).textCase(.uppercase)
    }
}

/// 超大数字（首页主数据）：随系统字号缩放
struct BigNumberFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    init(_ base: CGFloat) { _size = ScaledMetric(wrappedValue: base, relativeTo: .largeTitle) }
    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: .bold, design: .rounded).monospacedDigit()).tracking(-1)
    }
}

extension View {
    func bigNumber(_ base: CGFloat = 56) -> some View { modifier(BigNumberFont(base)) }
}

// MARK: - Motion（同类动效统一时长和曲线）

enum Motion {
    /// 状态切换、列表增删：快、稳、不回弹
    static let snappy = Animation.snappy(duration: 0.28, extraBounce: 0)
    /// 卡片出现、页面内大块变化
    static let smooth = Animation.smooth(duration: 0.42, extraBounce: 0)
    /// 数据“长出来”：进度条、计数
    static let grow = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.9)
    /// 依次出现时每个元素的间隔
    static let stagger: Double = 0.05
}

/// 出现时从下方 12pt 淡入，按序号错开
struct Reveal: ViewModifier {
    let index: Int
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 12)
            .onAppear {
                guard !shown else { return }
                withAnimation(Motion.smooth.delay(Double(min(index, 10)) * Motion.stagger)) { shown = true }
            }
    }
}

extension View {
    func reveal(_ index: Int = 0) -> some View { modifier(Reveal(index: index)) }
}

enum NavBarStyle {
    static func configure() {
        let large = UIFont.systemFont(ofSize: 34, weight: .heavy)
        let inline = UIFont.systemFont(ofSize: 17, weight: .semibold)
        let bar = UINavigationBar.appearance()
        bar.largeTitleTextAttributes = [
            .font: UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: large),
            .foregroundColor: Tone.inkUI,
            .kern: -0.6,
        ]
        bar.titleTextAttributes = [
            .font: UIFontMetrics(forTextStyle: .headline).scaledFont(for: inline),
            .foregroundColor: Tone.inkUI,
        ]
    }
}
