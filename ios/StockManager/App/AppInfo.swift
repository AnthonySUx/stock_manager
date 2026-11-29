import Foundation

/// App 的名字和版本只在这里定义。正式名称还没定，暂用仓库原来的「Stock Manager」；
/// 改名时改这里和工程里的 INFOPLIST_KEY_CFBundleDisplayName 两处。
enum AppInfo {
    static let displayName = "Stock Manager"

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    /// 家庭令牌在钥匙串里的 service 名（与旧版 StockManager 一致）
    static let keychainService = "com.stockmanager.native.api"
}
