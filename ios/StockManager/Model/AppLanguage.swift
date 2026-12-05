import Foundation
import ObjectiveC

/// App 的显示语言（#74）。选一次，界面文字、后端编码的说法、错误提示和 AI 输出都跟着它。
/// 选择只存在这台设备上；「跟随系统」时识别中文和日语，其他语言回退到英文。
enum AppLanguage: String, CaseIterable, Identifiable, Hashable {
    case system
    case chinese = "zh-Hans"
    case english = "en"
    case japanese = "ja"

    var id: String { rawValue }

    /// 选项上的名字：语言名用它自己的写法，不翻译
    var title: String {
        switch self {
        case .system: return L("跟随系统")
        case .chinese: return "简体中文"
        case .english: return "English"
        case .japanese: return "日本語"
        }
    }

    /// 实际显示的语言。手动设置优先于系统语言。
    func resolved(preferredLanguage: String?) -> AppLanguage {
        guard self == .system else { return self }
        let code = preferredLanguage?.split(separator: "-").first?.lowercased()
        switch code {
        case "zh": return .chinese
        case "ja": return .japanese
        default: return .english
        }
    }

    var resolved: AppLanguage { resolved(preferredLanguage: Locale.preferredLanguages.first) }

    /// 日期、数字的格式
    var locale: Locale {
        switch resolved {
        case .chinese: return Locale(identifier: "zh_Hans_CN")
        case .japanese: return Locale(identifier: "ja_JP")
        case .system, .english: return Locale(identifier: "en_US")
        }
    }

    /// 发给服务器的语言（Accept-Language、AI 请求里的 locale）
    var serverLocale: String {
        let language = resolved
        return language == .chinese ? "zh-CN" : language.rawValue
    }

    // MARK: 存储与生效

    static let storageKey = "appLanguage"

    // This launch flag is fixed for the process. Reading ProcessInfo.environment
    // for each localized string rebuilds the entire environment dictionary.
    private static let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// 测试里临时换语言用（比如检查日语请求头）。只在单元测试里生效，App 运行时不读
    nonisolated(unsafe) static var testOverride: AppLanguage?

    /// 当前选择（各处都可以读，包括网络层）
    static var current: AppLanguage {
        // 单元测试断言的是中文文案：测试里固定用中文，不跟模拟器的系统语言走
        if isRunningTests { return testOverride ?? .chinese }
        return UserDefaults.standard.string(forKey: storageKey).flatMap(AppLanguage.init(rawValue:)) ?? .system
    }

    /// 保存并让之后取的文字都用这个语言（界面由 RootView 重建一次）
    static func apply(_ language: AppLanguage) {
        UserDefaults.standard.set(language.rawValue, forKey: storageKey)
        LanguageBundle.use(language.resolved)
    }

    /// App 启动时调用一次
    static func applySaved() { LanguageBundle.use(current.resolved) }

    /// 代码里拼出来的文字用的语言包。String(localized:) 不经过 Bundle.main 的改写，要明确传这个
    static var bundle: Bundle { LanguageBundle.target ?? LanguageBundle.source }
}

/// 代码里的界面文字：`L("缺\(n)样")`。按当前选的语言取，中文就是原文
func L(_ value: String.LocalizationValue) -> String {
    // locale 决定单复数规则（1 day / 2 days）和数字格式，要跟选中的语言一致
    String(localized: value, table: nil, bundle: AppLanguage.bundle, locale: AppLanguage.current.resolved.locale, comment: nil)
}

func servingLabel(_ count: Int) -> String {
    count == 1 ? L("人份（单数）") : L("人份")
}

/// 列举用的分隔符：中文「、」，英文「, 」
var listSep: String { L("、") }

/// 存成数据的中文（枚举原值、操作名、系统分类名…）显示时查译文；查不到就原样显示。
/// 这些键不会被编译器自动收集，要手动写进 Localizable.xcstrings
func LD(_ key: String) -> String {
    AppLanguage.bundle.localizedString(forKey: key, value: key, table: nil)
}

/// 把 Bundle.main 的取文字改到选中的语言包上。SwiftUI 的 Text、String(localized:) 都经过这里，
/// 所以在 App 里换语言不用重启。源语言是中文：没有中文语言包时直接返回原文（键本身就是中文）。
private final class LanguageBundle: Bundle, @unchecked Sendable {
    nonisolated(unsafe) static var target: Bundle?
    nonisolated(unsafe) private static var installed = false
    /// 中文（源语言）没有语言包：用一个空目录当语言包，查什么都返回原文
    static let source: Bundle = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("source-language.lproj")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return Bundle(url: dir) ?? .main
    }()

    static func use(_ language: AppLanguage) {
        if !installed {
            object_setClass(Bundle.main, LanguageBundle.self)
            installed = true
        }
        target = Bundle.main.path(forResource: language.rawValue, ofType: "lproj").flatMap(Bundle.init(path:))
    }

    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        // 选中的语言包里找；没有这个语言包（中文是源语言，可能没有）就用原文
        if let target = Self.target { return target.localizedString(forKey: key, value: value, table: tableName) }
        return value?.isEmpty == false ? value! : key
    }
}
