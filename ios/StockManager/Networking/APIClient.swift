import CryptoKit
import Foundation
import UIKit

// iOS App → stock_manager 后端的 HTTP 客户端。
// 约定沿用 stock_manager/ios 里已经跑通的 StockManager 客户端：
//   · 根地址形如 http://127.0.0.1:8000/api（只填主机时自动补 /api）
//   · 除 /api/health 和登录注册外都带 `Authorization: Bearer <账号会话令牌>`（#208）
//   · 业务请求带 `X-Space-Id`（当前空间）
//   · JSON 字段 snake_case，错误体 {code, params, detail}
//
// 这一层只负责收发，不碰 AppStore；切换数据源时由同步层调用它。

enum APIError: LocalizedError, Equatable {
    case invalidURL
    case invalidResponse
    case unauthorized
    case offline
    case server(status: Int, code: String?, message: String)
    case decoding(String)
    /// 这台设备上这个账号的会话失效了（被撤销、过期或账号已删除），要重新登录（#208）
    case sessionInvalid

    var errorDescription: String? {
        switch self {
        case .invalidURL: return L("服务器地址不对，形如 http://192.168.1.5:8000")
        case .invalidResponse: return L("服务器回了看不懂的内容")
        case .unauthorized: return L("登录已失效，请重新登录")
        case .sessionInvalid: return L("这个账号在这台设备上的登录已失效，请重新登录")
        case .offline: return L("连不上服务器，检查一下网络和地址")
        case .server(let status, let code, let message): return APIErrorText.text(code: code, status: status, fallback: message)
        case .decoding(let m): return L("服务器数据和 App 对不上：\(m)")
        }
    }
}

/// 后端错误码 → 人话（只收常见的，其余用后端 detail）
enum APIErrorText {
    /// 这些错误把 params 里的一项放进 message：429 几秒后再试、扣多了家里还剩多少、哪一栏没填
    static let paramKey: [String: String] = [
        "rate_limited": "retry_after", "consume_exceeds_stock": "available", "restock_item_invalid": "field",
        "login_locked": "retry_after", "email_code_locked": "retry_after",
    ]

    /// 秒 → 「N 分钟」，至少 1 分钟
    static func minutes(_ seconds: String) -> Int? {
        Double(seconds).map { max(1, Int(($0 / 60).rounded(.up))) }
    }
    /// 解码时 params 的键也会被转成驼峰（retry_after → retryAfter）
    static func camel(_ s: String) -> String {
        let parts = s.split(separator: "_")
        return ([String(parts.first ?? "")] + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }).joined()
    }

    static func text(code: String?, status: Int, fallback: String) -> String {
        switch code {
        case "validation_error": return L("有字段没填对")
        case "recipe_not_found", "ai_job_not_found", "not_found": return L("这条记录已经不在了")
        case "invalid_category": return L("分类不存在")
        case "ai_unavailable": return L("服务器还没开 AI")
        case "recipe_inventory_invalid": return L("选的食材有的已经用完或不能做菜了，重新选一下")
        case "job_interrupted": return L("服务器重启了，识别中断。")
        case "ai_upstream_error": return L("AI 服务暂时出错，稍后再试")
        case "too_many_requests": return L("AI 用得太频繁，稍等一会儿")
        case "conflict": return L("这条已经被别人处理过了")
        case "member_invalid": return L("这个成员已经不在了，请重新选一次")
        case "cook_nothing_consumed": return L("选的食材一样都没扣成功，可能已经被别人用掉了")
        case "consume_exceeds_stock": return Double(fallback).map { L("要扣的比家里剩的多，现在只剩 \(fmt($0))") } ?? L("要扣的比家里剩的多")
        case "recipe_not_deletable": return L("这道菜谱不能删除（导入的菜谱只能隐藏，不能删）")
        case "category_required": return L("要先给它选一个分类")
        case "member_name_taken": return L("已经有同名的成员了")
        case "pin_incorrect": return L("现在的密码不对")
        case "category_delete_conflict": return L("这个分类删不了：系统自带的分类、下面还有小类、或者还有库存 / 购物项在用它")
        case "ai_vision_unavailable": return L("服务器还没开看图识别，先用文字或语音")
        case "asr_unavailable": return L("服务器还没开语音转文字，先用文字")
        case "asr_upstream_error": return L("语音转文字暂时出错，稍后再试")
        case "rate_limited": return Int(fallback).map { L("AI 请求太频繁，请 \($0) 秒后再试") } ?? L("AI 请求太频繁，稍等一会儿")
        case "restock_already_done": return L("这一项已经入过库了")
        case "item_not_found": return L("这件库存已经不在了")
        case "item_status_readonly": return L("已经用完或扔掉的库存不能再改")
        case "item_already_consumed": return L("这件已经用完了")
        case "restock_item_invalid":
            switch fallback {
            case "location", "owner": return L("入库要填存放位置或归属人")
            case "category_id": return L("入库要选一个分类")
            default: return L("这一项没填全，入不了库")
            }
        case "expiration_before_purchase": return L("过期日不能早于购买日")
        case "opened_expiration_before_opened": return L("开封后的过期日不能早于开封日")
        case "duplicate_item": return L("已经有一件一模一样的库存了")
        case "intake_text_empty": return L("先写点买了什么")
        case "intake_text_too_long": return L("写得太长了，分几次识别")
        case "intake_images_too_many": return L("照片太多了，一次最多 8 张")
        case "intake_images_missing", "intake_multipart_invalid": return L("照片没传上去，再试一次")
        case "intake_draft_too_large": return L("这一批太多了，一次最多 100 项")
        case "intake_item_invalid": return L("有一项没填全（名称、分类、数量、单位、位置都要有）")
        case "audio_too_long": return L("录音太长了，最多 2 分钟")
        case "audio_too_large", "audio_upload_invalid": return L("录音没传上去，再录一次")
        case "item_owner_conflict": return L("归属人对不上，请重新选一次")
        case "photo_limit_reached": return L("这样东西最多 3 张备注图，先删一张再加")
        case "photo_upload_busy": return L("家里有人正在改这样东西的照片，稍后再试")
        case "photo_type_unsupported": return L("只能传 JPEG、PNG 或 WebP 照片")
        case "photo_too_large": return L("照片太大了，最大 5 MB")
        case "photo_not_found": return L("这张照片已经不在了")
        case "media_unavailable": return L("服务器没开照片存储")
        case "restock_not_found": return L("这条购物项已经不在了")
        case "email_taken": return L("这个邮箱已经注册过了，直接登录就行")
        case "login_invalid": return L("邮箱或密码不对")
        case "login_locked": return minutes(fallback).map { L("请 \($0) 分钟后再试") } ?? L("试得太多了，请稍后再试")
        case "email_code_locked": return minutes(fallback).map { L("请 \($0) 分钟后再试") } ?? L("验证码试得太多了，请稍后再试")
        case "email_code_invalid": return L("验证码不对或已过期，重新获取一个")
        case "auth_key_invalid": return L("密码不对")
        case "session_invalid": return L("这个账号在这台设备上的登录已失效，请重新登录")
        case "space_required", "space_not_found": return L("这个空间已经不在了，换一个空间再试")
        case "member_managed_by_space": return L("成员通过空间加入和离开，这里不能改")
        case "member_not_self": return L("只能改自己的名字和颜色")
        case "invite_invalid": return L("邀请码不对、已过期或已经用过了")
        case "already_member": return L("你已经在这个空间里了")
        case "personal_space_locked": return L("个人空间不能邀请别人，也不能离开")
        case "removal_not_allowed": return L("你不能移除这位成员")
        case "trash_not_found": return L("这条已经恢复过，或者已经彻底删除了")
        case "item_not_movable": return L("这件已经用完或移走了")
        case "move_quantity_invalid": return L("移走的数量要大于 0，而且不能超过现有的")
        case "target_space_invalid": return L("不能移到或复制到现在这个空间")
        case "meal_not_found": return L("这顿饭已经不在了，可能刚被家人删掉")
        case "meal_entry_not_found": return L("这道菜已经不在这顿饭里了")
        case "meal_not_planned": return L("这顿饭已经做完或跳过了，不能再投票")
        case "meal_entry_invalid": return L("这道菜谱已经不在了")
        case "meal_entry_order_invalid": return L("菜的顺序和服务器上的对不上，刷新后再排一次")
        case "meal_recipe_mismatch": return L("这道菜不在这顿饭里了")
        case "meal_date_range_invalid": return L("一次最多看 62 天的餐计划")
        case "calendar_range_invalid": return L("一次最多看 62 天的日历")
        case "wish_not_found": return L("这条想吃已经不在了")
        case "wish_not_open": return L("这条想吃已经排进餐计划，或者不采纳了")
        case "wish_entry_invalid": return L("这道菜谱已经不在了")
        default: return fallback.isEmpty ? L("请求失败（\(status)）") : fallback
        }
    }
}

struct QuantityConflict: Error {
    let quantity: Double?
    let unit: String?
}

struct FormWriteIdentity {
    private var fingerprint: SHA256.Digest?
    private var operation = UUID()

    mutating func client(for body: some Encodable, form: UUID, using client: APIClient) throws -> APIClient {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let digest = SHA256.hash(data: Data(form.uuidString.utf8) + (try encoder.encode(body)))
        if digest != fingerprint {
            fingerprint = digest
            operation = UUID()
        }
        return client.forWrite(operation)
    }
}

struct APIClient: Sendable {
    let baseURL: URL
    let token: String
    private(set) var contextID = UUID()
    var session: URLSession = .shared
    /// 当前空间：业务请求带 `X-Space-Id`。账号和空间接口不带（#208）
    var spaceID: Int? = nil
    /// 哪个账号的会话（只用来区分本机保存的东西，不发给服务器）
    var accountID: Int? = nil

    /// 会话失效时发出，userInfo["token"] 是失效的令牌：AppStore 据此删掉对应账号的令牌
    static let sessionInvalidNotification = Notification.Name("APIClient.sessionInvalid")

    /// 同一个服务器和令牌、换一个空间
    func inSpace(_ id: Int?) -> APIClient {
        var c = self
        c.spaceID = id
        c.contextID = UUID()
        return c
    }

    private(set) var writeID: UUID?
    private(set) var retrying = false

    func forWrite(_ operation: UUID, retrying: Bool = false) -> APIClient {
        var copy = self
        copy.writeID = operation
        copy.retrying = retrying
        return copy
    }

    private func requestKey(_ method: String, _ path: String, _ body: Data?) -> String? {
        let route = path.split(separator: "/", omittingEmptySubsequences: false)
            .map { Int($0) == nil ? String($0) : ":id" }.joined(separator: "/")
        switch "\(method) \(route)" {
        case "POST items", "PATCH items/:id", "POST items/:id/consume", "POST items/:id/move",
             "POST restock", "PATCH restock/:id", "POST restock/:id/done",
             "POST recipes", "POST recipes/:id/fork", "POST recipes/:id/copy", "POST recipes/:id/cook",
             "POST meals", "POST meals/:id/entries", "POST meals/:id/copy",
             "POST wishes", "POST wishes/:id/plan",
             "POST categories", "POST members", "POST intake/confirm":
            break
        default: return nil
        }
        // 重试可能跳过已完成的步骤，不能把序号作为键的一部分。
        let prefix = "\((writeID ?? UUID()).uuidString)\n\(method)\n\(path)\n"
        var bytes = Array(SHA256.hash(data: Data(prefix.utf8) + (body ?? Data())).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)).uuidString }
    }

    // MARK: 连接

    func health() async throws -> API.Health { try await get("health", authenticated: false) }
    func capabilities() async throws -> API.Capabilities { try await get("capabilities") }
    func settings() async throws -> API.Settings { try await get("settings") }
    func updateSettings(_ body: API.SettingsUpdate) async throws -> API.Settings { try await send("settings", method: "PATCH", body: body) }
    func equipmentCatalog() async throws -> API.EquipmentCatalogResponse { try await get("equipment") }

    // MARK: 成员

    func members() async throws -> [API.Member] { try await get("members") }
    func createMember(_ body: API.MemberCreate) async throws -> API.Member { try await send("members", method: "POST", body: body) }
    func updateMember(_ id: Int, _ body: API.MemberUpdate) async throws -> API.Member { try await send("members/\(id)", method: "PATCH", body: body) }
    func archiveMember(_ id: Int) async throws -> API.Member { try await send("members/\(id)/archive", method: "POST") }

    // MARK: 分类

    func categoryTree() async throws -> [API.Category] { try await get("categories") }
    func createCategory(_ body: API.CategoryCreate) async throws -> API.Category { try await send("categories", method: "POST", body: body) }
    func updateCategory(_ id: Int, _ body: API.CategoryUpdate) async throws -> API.Category { try await send("categories/\(id)", method: "PATCH", body: body) }
    func deleteCategory(_ id: Int) async throws { let _: API.Message = try await send("categories/\(id)", method: "DELETE") }

    // MARK: 库存

    /// 后端单页最多 100 条；不传 limit 时返回全部
    func items(status: API.ItemStatus? = nil, inStock: Bool = false) async throws -> [API.Item] {
        var query = status.map { [URLQueryItem(name: "status", value: $0.rawValue)] } ?? []
        if inStock { query.append(URLQueryItem(name: "in_stock", value: "true")) }
        return try await get("items", query: query)
    }
    func item(_ id: Int) async throws -> API.Item { try await get("items/\(id)") }
    func reminders() async throws -> [API.Item] { try await get("items/reminders") }
    func createItem(_ body: API.ItemCreate) async throws -> API.Item { try await send("items", method: "POST", body: body) }
    func updateItem(_ id: Int, _ body: API.ItemUpdate) async throws -> API.Item { try await send("items/\(id)", method: "PATCH", body: body) }
    func consumeItem(_ id: Int, _ body: API.ConsumeRequest) async throws -> API.ConsumeResponse { try await send("items/\(id)/consume", method: "POST", body: body) }
    func deleteItem(_ id: Int) async throws { let _: API.Message = try await send("items/\(id)", method: "DELETE") }
    /// #208：把全部或一部分移到当前账号的另一个空间，返回目标空间里的新物品
    func moveItem(_ id: Int, _ body: API.MoveItem) async throws -> API.Item { try await send("items/\(id)/move", method: "POST", body: body) }

    // MARK: 最近删除（#208）

    /// 当前空间删掉的记录，最新的在前；30 天后服务器彻底清除
    func trash() async throws -> [API.TrashEntry] { try await get("trash") }
    func restoreTrash(type: String, id: Int) async throws {
        let _: API.Message = try await send("trash/\(type)/\(id)/restore", method: "POST")
    }

    // MARK: 餐计划（#115）

    /// 不传日期：今天起 7 天，加上更早还没做的（planned）。传日期：两头都算，最多 62 天
    func meals(from: String? = nil, to: String? = nil) async throws -> [API.Meal] {
        var q: [URLQueryItem] = []
        if let from { q.append(.init(name: "from", value: from)) }
        if let to { q.append(.init(name: "to", value: to)) }
        return try await get("meals", query: q)
    }
    func meal(_ id: Int) async throws -> API.Meal { try await get("meals/\(id)") }
    func createMeal(_ body: API.MealCreate) async throws -> API.Meal { try await send("meals", method: "POST", body: body) }
    func updateMeal(_ id: Int, _ body: API.MealUpdate) async throws -> API.Meal { try await send("meals/\(id)", method: "PATCH", body: body) }
    func deleteMeal(_ id: Int) async throws { try await sendEmpty("meals/\(id)", method: "DELETE") }
    func setMealStatus(_ id: Int, _ status: String) async throws -> API.Meal {
        try await send("meals/\(id)/status", method: "POST", body: API.MealStatusUpdate(status: status))
    }
    func addMealEntry(_ id: Int, _ body: API.MealEntryInput) async throws -> API.Meal { try await send("meals/\(id)/entries", method: "POST", body: body) }
    func deleteMealEntry(_ meal: Int, _ entry: Int, deleteEmptyMeal: Bool = false) async throws {
        let query = deleteEmptyMeal ? [URLQueryItem(name: "delete_empty_meal", value: "true")] : []
        try await sendEmpty("meals/\(meal)/entries/\(entry)", method: "DELETE", query: query)
    }
    func orderMealEntries(_ id: Int, _ entryIDs: [Int]) async throws -> API.Meal {
        try await send("meals/\(id)/entries/order", method: "PUT", body: API.MealEntryOrder(entryIds: entryIDs))
    }
    /// 当前成员（登录的账号）对一道菜投票；value 为 nil = 撤回
    func voteMealEntry(_ meal: Int, _ entry: Int, _ value: String?) async throws {
        if let value {
            let _: API.MealEntry = try await send("meals/\(meal)/entries/\(entry)/vote", method: "PUT", body: API.VoteInput(value: value))
        } else {
            try await sendEmpty("meals/\(meal)/entries/\(entry)/vote", method: "DELETE")
        }
    }
    /// 家庭日历：from、to 都含在内，最多 62 天
    func calendar(from: String, to: String) async throws -> API.CalendarResponse {
        try await get("calendar", query: [URLQueryItem(name: "from", value: from), URLQueryItem(name: "to", value: to)])
    }

    func wishes(status: String = "open") async throws -> [API.Wish] {
        try await get("wishes", query: [URLQueryItem(name: "status", value: status)])
    }
    func createWish(_ body: API.WishCreate) async throws -> API.Wish { try await send("wishes", method: "POST", body: body) }
    func planWish(_ id: Int, _ body: API.WishPlan) async throws -> API.Wish { try await send("wishes/\(id)/plan", method: "POST", body: body) }
    func dismissWish(_ id: Int) async throws -> API.Wish { try await send("wishes/\(id)/dismiss", method: "POST") }
    func voteWish(_ id: Int, _ value: String?) async throws {
        if let value {
            let _: API.Wish = try await send("wishes/\(id)/vote", method: "PUT", body: API.VoteInput(value: value))
        } else {
            try await sendEmpty("wishes/\(id)/vote", method: "DELETE")
        }
    }

    /// #208：复制到当前账号的另一个空间，返回目标空间里的新的一顿饭
    func copyMeal(_ id: Int, to space: Int, status: String) async throws -> API.Meal {
        try await send("meals/\(id)/copy", method: "POST", body: API.MealCopy(targetSpaceId: space, status: status))
    }

    // MARK: 补货 / 购物

    func restock(status: String? = "pending") async throws -> [API.RestockItem] {
        try await get("restock", query: status.map { [URLQueryItem(name: "status", value: $0)] } ?? [])
    }
    func restockDuplicates(name: String) async throws -> API.RestockDuplicates {
        try await get("restock/duplicates", query: [URLQueryItem(name: "name", value: name)])
    }
    func createRestock(_ body: API.RestockCreate) async throws -> API.RestockItem { try await send("restock", method: "POST", body: body) }
    func updateRestock(_ id: Int, _ body: API.RestockUpdate) async throws -> API.RestockItem { try await send("restock/\(id)", method: "PATCH", body: body) }
    func completeRestock(_ id: Int, _ body: API.RestockDone) async throws -> String {
        let m: API.Message = try await send("restock/\(id)/done", method: "POST", body: body); return m.message
    }
    func setShoppingChecked(_ id: Int, _ checked: Bool) async throws -> API.RestockItem {
        try await send("restock/\(id)/\(checked ? "shopping-check" : "shopping-uncheck")", method: "POST")
    }
    func deleteRestock(_ id: Int) async throws { let _: API.Message = try await send("restock/\(id)", method: "DELETE") }

    // MARK: 菜谱

    func recipes(query: String? = nil, favoritesOnly: Bool = false, limit: Int = 100, offset: Int = 0) async throws -> [API.RecipeSummary] {
        var q = [URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "offset", value: String(offset))]
        if let query, !query.isEmpty { q.append(.init(name: "query", value: query)) }
        if favoritesOnly { q.append(.init(name: "favorite_only", value: "true")) }
        return try await get("recipes", query: q)
    }
    /// 分页拉完整个菜谱库（HowToCook 导入有几百道）
    func allRecipes(pageSize: Int = 100) async throws -> [API.RecipeSummary] {
        var out: [API.RecipeSummary] = []
        while true {
            let page = try await recipes(limit: pageSize, offset: out.count)
            out += page
            if page.count < pageSize { return out }
        }
    }
    func recipe(_ id: Int, locale: String? = nil) async throws -> API.Recipe {
        let query = locale.map { [URLQueryItem(name: "locale", value: $0)] } ?? []
        return try await get("recipes/\(id)", query: query)
    }
    func createRecipe(_ body: API.RecipeWrite) async throws -> API.Recipe { try await send("recipes", method: "POST", body: body) }
    func updateRecipe(_ id: Int, _ body: API.RecipeWrite) async throws -> API.Recipe { try await send("recipes/\(id)", method: "PATCH", body: body) }
    func deleteRecipe(_ id: Int) async throws { let _: API.Message = try await send("recipes/\(id)", method: "DELETE") }
    func forkRecipe(_ id: Int) async throws -> API.Recipe { try await send("recipes/\(id)/fork", method: "POST") }
    /// #208：复制到当前账号的另一个空间，返回目标空间里的新菜谱
    func copyRecipe(_ id: Int, to space: Int) async throws -> API.Recipe {
        try await send("recipes/\(id)/copy", method: "POST", body: API.CopyTarget(targetSpaceId: space))
    }
    func setFavorite(_ id: Int, _ on: Bool) async throws { let _: API.Message = try await send("recipes/\(id)/favorite", method: on ? "POST" : "DELETE") }
    /// scene: all | breakfast | meal（午/晚餐）| dessert_drink
    func recommendations(scene: String = "all", limit: Int = 20) async throws -> API.Recommendations {
        try await get("recipes/recommendations", query: [.init(name: "scene", value: scene), .init(name: "limit", value: String(limit))])
    }
    func consumePreview(recipeID: Int) async throws -> API.ConsumePreview { try await get("recipes/\(recipeID)/consume-preview") }
    /// 只读，不改数据：POST 只是因为要带一串菜谱 id
    func cookPreview(recipeIDs: [Int]) async throws -> API.CookPreview {
        try await send("recipes/cook-preview", method: "POST", body: API.CookPreviewRequest(recipeIds: recipeIDs))
    }
    func cook(recipeID: Int, _ body: API.CookRequest) async throws -> API.CookResponse { try await send("recipes/\(recipeID)/cook", method: "POST", body: body) }
    /// #282：这次做饭正在用的量，整份替换，重复发结果一样
    func replaceHolds(_ cook: UUID, _ body: API.StockHoldUpdate) async throws {
        let _: API.NoContent = try await send("stock-holds/\(cook.uuidString.lowercased())", method: "PUT", body: body)
    }
    func releaseHolds(_ cook: UUID) async throws { try await sendEmpty("stock-holds/\(cook.uuidString.lowercased())", method: "DELETE") }
    func missingToRestock(recipeID: Int) async throws -> API.MissingToRestock { try await send("recipes/\(recipeID)/missing-to-restock", method: "POST") }

    /// 菜谱照片（/api/photos/{id}/image 需要令牌，不能直接给 AsyncImage）
    func image(path: String) async throws -> UIImage {
        let request = try makeRequest(path, method: "GET", query: [], authenticated: true, body: nil, accept: "image/*", timeout: 30)
        let (data, response) = try await perform(request)
        try check(response, data: data, method: "GET", path: path)
        guard let img = UIImage(data: data) else { throw APIError.invalidResponse }
        return img
    }

    // MARK: - Plumbing

    private func get<R: Decodable>(_ path: String, query: [URLQueryItem] = [], authenticated: Bool = true) async throws -> R {
        try await raw(path, method: "GET", query: query, authenticated: authenticated, body: nil)
    }

    private func send<R: Decodable>(_ path: String, method: String) async throws -> R {
        try await raw(path, method: method, query: [], authenticated: true, body: nil)
    }

    private func send<R: Decodable, B: Encodable>(_ path: String, method: String, body: B) async throws -> R {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return try await raw(path, method: method, query: [], authenticated: true, body: try encoder.encode(body))
    }

    /// 204 之类没有响应体的请求
    /// 回 204、没有正文的请求。和别的请求一样走 raw，重试等处理只写一处
    private func sendEmpty(_ path: String, method: String, query: [URLQueryItem] = []) async throws {
        let _: API.NoContent = try await raw(path, method: method, query: query, authenticated: true, body: nil)
    }

    private func raw<R: Decodable>(_ path: String, method: String, query: [URLQueryItem], authenticated: Bool, body: Data?) async throws -> R {
        let request = try makeRequest(path, method: method, query: query, authenticated: authenticated, body: body, accept: "application/json", timeout: 15)
        let (data, response) = try await perform(request)
        do {
            try check(response, data: data, method: method, path: path)
        } catch APIError.server(404, let code, _) where retrying && method == "DELETE" && code?.hasSuffix("_not_found") == true && code != "space_not_found" {
            if let result = API.Message(message: "") as? R { return result }
            if let result = API.NoContent() as? R { return result }   // 回 204 的删除（餐计划）
            throw APIError.server(status: 404, code: code, message: "")
        }
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            if data.isEmpty, let empty = API.NoContent() as? R { return empty }
            return try decoder.decode(R.self, from: data)
        } catch let DecodingError.keyNotFound(key, ctx) {
            throw APIError.decoding(L("\(path) 缺少字段 \(key.stringValue)（\(ctx.codingPath.map(\.stringValue).joined(separator: "."))）"))
        } catch let DecodingError.typeMismatch(_, ctx) {
            throw APIError.decoding(L("\(path) 字段类型不符：\(ctx.codingPath.map(\.stringValue).joined(separator: "."))"))
        } catch {
            throw APIError.decoding("\(path)：\(error.localizedDescription)")
        }
    }

    func perform(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do { return try await session.data(for: request) }
        // 下拉刷新等场景里请求被取消：当作取消，不当作「加载失败」（同 #139）
        catch let e as URLError where e.code == .cancelled { throw CancellationError() }
        catch let e as URLError where [.notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .timedOut, .networkConnectionLost].contains(e.code) {
            throw APIError.offline
        }
    }

    func check(_ response: URLResponse, data: Data, method: String, path: String) throws {
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard 200..<300 ~= http.statusCode else {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let body = try? decoder.decode(API.ErrorBody.self, from: data)
            if http.statusCode == 409, body?.code == "item_quantity_changed" || body?.code == "restock_quantity_changed" {
                throw QuantityConflict(quantity: body?.params?["quantity"]?.number, unit: body?.params?["unit"]?.string)
            }
            if http.statusCode == 401 {
                // 登录时密码不对也是 401（login_invalid），不能当成会话失效
                if body?.code == "login_invalid" {
                    throw APIError.server(status: 401, code: "login_invalid", message: "")
                }
                // The app only holds account session tokens now. Account routes answer `session_invalid`;
                // business routes currently answer a plain `unauthorized` for a revoked session, so any 401
                // on a request that carried a token means this device's session is gone.
                if !token.isEmpty {
                    NotificationCenter.default.post(name: Self.sessionInvalidNotification, object: nil, userInfo: ["token": token])
                    throw APIError.sessionInvalid
                }
                throw APIError.unauthorized
            }
            // 有的错误带一个要说给人听的数字或字段（#122）：放进 message，由 APIErrorText 拼成一句话
            if let code = body?.code, let key = APIErrorText.paramKey[code], let p = body?.params,
               let v = p[key] ?? p[APIErrorText.camel(key)] {
                let shown = v.number.map { $0 == $0.rounded() ? String(Int($0)) : String($0) } ?? v.string ?? ""
                throw APIError.server(status: http.statusCode, code: code, message: shown)
            }
            throw APIError.server(status: http.statusCode, code: body?.code, message: body?.detail?.text ?? "")
        }
    }

    func makeRequest(_ path: String, method: String, query: [URLQueryItem], authenticated: Bool,
                             body: Data?, accept: String, timeout: TimeInterval) throws -> URLRequest {
        // 照片地址是 "/api/photos/1/image?size=thumb" 这种绝对路径：拼在主机上，不拼在 /api 后面
        let url: URL?
        if path.hasPrefix("/") {
            var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
            let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
            c?.path = parts[0]
            c?.query = parts.count > 1 ? parts[1] : nil
            url = c?.url
        } else {
            var c = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
            if !query.isEmpty { c?.queryItems = query }
            url = c?.url
        }
        guard let url else { throw APIError.invalidURL }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.timeoutInterval = timeout
        r.setValue(accept, forHTTPHeaderField: "Accept")
        r.setValue(AppLanguage.current.serverLocale, forHTTPHeaderField: "Accept-Language")
        if body != nil { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if authenticated && !token.isEmpty { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if authenticated, let spaceID, !AccountAPI.isAccountPath(path) {
            r.setValue(String(spaceID), forHTTPHeaderField: "X-Space-Id")
        }
        if let key = requestKey(method, path, body) {
            r.setValue(key, forHTTPHeaderField: "Idempotency-Key")
        }
        r.httpBody = body
        return r
    }

    /// "192.168.1.5:8000" / "http://host:8000/" / "http://host:8000/api" → http://host:8000/api
    static func normalizedURL(_ text: String) -> URL? {
        var clean = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !clean.contains("://") { clean = "http://" + clean }
        guard var c = URLComponents(string: clean), ["http", "https"].contains(c.scheme?.lowercased() ?? ""), c.host?.isEmpty == false else { return nil }
        if c.path.isEmpty { c.path = "/api" }
        return c.url
    }
}
