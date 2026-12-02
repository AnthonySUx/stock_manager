import Foundation
import Observation
import Security

// 服务器连接：地址存 UserDefaults，家庭令牌存 Keychain（仅本机、首次解锁后可读），界面上不回显令牌。
// 这一步只做「连得上、看得懂」：测试连接 + 只读预览后端数据能否映射到App 模型。
// 不替换演示数据，也不往后端写任何东西。

struct KeychainToken {
    let service = AppInfo.keychainService
    let account = "household-token"

    private var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    func read() -> String? {
        var q = base
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    @discardableResult
    func save(_ token: String) -> Bool {
        let data = Data(token.utf8)
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = base
            q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    func remove() { SecItemDelete(base as CFDictionary) }
}

/// 只读预览的结果：后端有多少数据、映射成App 模型后是什么样、哪些地方对不上
struct RemotePreview: Hashable {
    var items = 0, expired = 0, expiringSoon = 0
    var restockPending = 0, restockChecked = 0
    var recipes = 0, favorites = 0
    var categoryGroups = 0
    var cookware: [String] = []
    var reminderDays = ""
    var sampleItems: [String] = []
    var sampleRecipes: [String] = []
    /// 对不上的地方（人话），如：3 件库存的主人不是任何成员
    var mismatches: [String] = []
}

@MainActor @Observable
final class ServerConnection {
    enum State: Equatable {
        case notConfigured
        case checking
        case connected(version: String, aiText: Bool, aiVision: Bool, aiSpeech: Bool)
        case failed(String)
    }

    private(set) var state: State = .notConfigured
    private(set) var preview: RemotePreview?
    private(set) var previewing = false
    private(set) var previewError: String?

    private let keychain = KeychainToken()
    private static let urlKey = "server.apiBaseURL"

    var urlText: String = UserDefaults.standard.string(forKey: ServerConnection.urlKey) ?? ""
    var hasSavedToken: Bool { keychain.read()?.isEmpty == false }

    /// 已保存的地址 + 令牌（启动时自动连接用）
    static func savedClient() -> APIClient? {
        guard let text = UserDefaults.standard.string(forKey: urlKey), let url = APIClient.normalizedURL(text),
              let token = KeychainToken().read(), !token.isEmpty else { return nil }
        return APIClient(baseURL: url, token: token)
    }

    static func clearSaved() {
        KeychainToken().remove()
        UserDefaults.standard.removeObject(forKey: urlKey)
    }

    var client: APIClient? {
        guard let url = APIClient.normalizedURL(urlText), let token = keychain.read(), !token.isEmpty else { return nil }
        return APIClient(baseURL: url, token: token)
    }

    /// 测试连接：/health（不要令牌）→ /settings（验令牌）→ /capabilities。全部通过才保存地址和令牌
    func connect(urlText: String, token newToken: String) async {
        let token = newToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (keychain.read() ?? "") : newToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = APIClient.normalizedURL(urlText) else { state = .failed(APIError.invalidURL.localizedDescription); return }
        guard !token.isEmpty else { state = .failed(L("请填家庭令牌（后端 .env 里的 API_TOKEN）")); return }
        state = .checking
        preview = nil
        let c = APIClient(baseURL: url, token: token)
        do {
            let health = try await c.health()
            _ = try await c.settings()
            let caps = try await c.capabilities()
            keychain.save(token)
            self.urlText = url.absoluteString
            UserDefaults.standard.set(url.absoluteString, forKey: Self.urlKey)
            state = .connected(version: health.version, aiText: caps.ai.text, aiVision: caps.ai.vision, aiSpeech: caps.ai.asr)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func disconnect() {
        keychain.remove()
        UserDefaults.standard.removeObject(forKey: Self.urlKey)
        urlText = ""
        preview = nil
        state = .notConfigured
    }

    /// 只读：把后端的库存、补货、菜谱、分类、厨具拉下来，用 RemoteMapper 转一遍，统计结果和对不上的地方
    func loadPreview(members: [Member], me: UUID) async {
        guard let c = client else { return }
        previewing = true
        previewError = nil
        defer { previewing = false }
        do {
            async let itemsReq = c.items()
            async let restockReq = c.restock(status: "pending")
            async let recipesReq = c.allRecipes()
            async let treeReq = c.categoryTree()
            async let settingsReq = c.settings()
            let (items, restock, recipes, tree, settings) = try await (itemsReq, restockReq, recipesReq, treeReq, settingsReq)

            let mapper = RemoteMapper(members: members, actingMemberID: me)
            let live = items.filter { $0.status != .consumed }
            let mappedItems = live.map(mapper.item)
            let groups = mapper.categories(tree)

            var p = RemotePreview()
            p.items = live.count
            p.expired = live.filter { $0.status == .expired }.count
            p.expiringSoon = live.filter { $0.status == .expiringSoon }.count
            p.restockPending = restock.filter { !$0.shoppingChecked }.count
            p.restockChecked = restock.filter(\.shoppingChecked).count
            p.recipes = recipes.count
            p.favorites = recipes.filter(\.isFavorite).count
            p.categoryGroups = groups.count
            p.cookware = settings.kitchenEquipment.map(EquipmentCatalog.name)
            p.reminderDays = settings.expirationReminderDays
            p.sampleItems = mappedItems.prefix(5).map { "\($0.name) \(qtyText($0.quantity.formatted(), $0.unit, value: $0.quantity))" }
            p.sampleRecipes = recipes.prefix(5).map { mapper.recipe(summary: $0).name }

            let unknownOwners = Set(live.map(\.owner).filter { mapper.memberID(forOwner: $0) == nil && !RemoteMapper.sharedOwnerNames.contains($0.lowercased()) })
            if !unknownOwners.isEmpty {
                p.mismatches.append(L("库存主人「\(unknownOwners.sorted().prefix(4).joined(separator: ")、L("))」不是 App 里的家庭成员，会按全家共用显示"))
            }
            let onTop = live.filter { $0.category.parentId == nil }.count
            if onTop > 0 { p.mismatches.append(L("\(onTop) 件库存只选了大类（如「食品」），会放进该大类的「未细分」")) }
            let noCategory = recipes.filter { $0.category == nil }.count
            if noCategory > 0 { p.mismatches.append(L("\(noCategory) 道菜谱没有分类")) }
            let noTime = recipes.filter { $0.cookTimeMinutes == nil }.count
            if noTime > 0 { p.mismatches.append(L("\(noTime) 道菜谱没有用时，界面要显示「用时未知」而不是 0 分钟")) }
            if !settings.kitchenEquipmentConfigured { p.mismatches.append(L("后端还没设置家里的厨具")) }
            preview = p
        } catch {
            previewError = error.localizedDescription
        }
    }
}
