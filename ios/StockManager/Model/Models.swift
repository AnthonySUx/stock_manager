import SwiftUI

// MARK: - Family & members

struct Member: Identifiable, Hashable {
    var id = UUID()
    var name: String
    var emoji: String
    var colorHex: UInt32
    /// 旧版每人一个账号时的邮箱；第八轮起改为家庭共用账号，这里只保留不再使用
    var email: String
    /// 成员自己的进入密码（4 位数字）。nil = 没设，点选直接进
    var pin: String? = nil
    var sampleMonogram: String? = nil
    var color: Color { Color(uiColor: UIColor(hex: colorHex)) }
    var hasPin: Bool { pin != nil }
}

struct Family: Identifiable, Hashable {
    var id = UUID()
    var name: String
    var creatorID: UUID
    var memberIDs: [UUID]
    var inviteCode: String
    var inviteLink: String { "stockmanager://join/\(inviteCode)" }
}

/// 家庭账号：一个家庭一组账号密码。登进来以后在成员选择页选「以谁的身份用」
struct Account: Hashable {
    var email: String
}

// MARK: - Categories (two levels)

struct Subcategory: Identifiable, Hashable {
    var id = UUID()
    var name: String
    var emoji: String
    var entersRecipes: Bool
    /// 默认保质期（天）：新增库存时按它预填过期日。服务器的 default_shelf_life_days
    var shelfDays: Int? = nil
    var presetName: String? = nil
}

struct CategoryGroup: Identifiable, Hashable {
    var id = UUID()
    var name: String
    var emoji: String
    var subs: [Subcategory]
    var presetName: String? = nil
    var entersRecipes: Bool { subs.contains { $0.entersRecipes } }
}

// MARK: - Inventory

struct InventoryItem: Identifiable, Hashable {
    var id = UUID()
    var name: String
    var spec: String = ""
    var quantity: Double
    var unit: String
    var subcategoryID: UUID?
    var expiry: Date?
    var openedAt: Date?
    var daysAfterOpen: Int?
    var location: String = ""
    var ownerID: UUID?            // nil = 全家共用
    var createdAt: Date = .now
    var createdBy: UUID
    var updatedBy: UUID?
    var updatedAt: Date?
    var note: String = ""
    var dailyUsage: Double?
    var thresholdDays: Int?
    var restockQty: Double?
    var planPriority: Bool = false
}

/// 库存状态：四类互斥、合起来正好是全部库存。每件物品按 已过期 → 即将过期 → 待补货 → 正常 的顺序只落进第一个符合的类。
enum StatusFilter: String, CaseIterable, Hashable, Identifiable {
    /// 显示用：原值是中文数据，按当前语言显示
    var title: String { LD(rawValue) }
    case expired = "已过期"
    case expiringSoon = "即将过期"
    case lowStock = "待补货"
    case normal = "正常"
    var id: String { rawValue }
    var tone: Color {
        switch self {
        case .normal: return Tone.fresh
        case .expiringSoon: return Tone.urgent
        case .expired: return Tone.expired
        case .lowStock: return Tone.restock
        }
    }
    var symbol: String {
        switch self {
        case .normal: return "checkmark.seal"
        case .expiringSoon: return "hourglass"
        case .expired: return "exclamationmark.triangle"
        case .lowStock: return "arrow.down.to.line"
        }
    }
}

struct HistoryEntry: Hashable {
    var name: String
    var unit: String
    var subcategoryID: UUID?
    var location: String
    var lastQty: Double
}

// MARK: - Recipes

enum RecipeSource: String, CaseIterable, Hashable, Identifiable {
    /// 显示用：原值是中文数据，按当前语言显示
    var title: String { LD(rawValue) }
    case howToCook = "HowToCook 导入"
    case user = "自建"
    var id: String { rawValue }
}

struct RecipeIngredient: Identifiable, Hashable, Codable {
    var id = UUID()
    var name: String {
        didSet {
            guard oldValue != name else { return }
            sourceName = nil
            conceptID = nil
            formID = nil
            recipePath = nil
        }
    }
    var amount: Double?
    var unit: String
    var optional = false
    var sourceName: String?
    var rawQuantity: String?
    var conceptID: String?
    var formID: String?
    var recipePath: String?

    var matchName: String { sourceName ?? name }
}

struct RecipeTool: Identifiable, Hashable {
    var id = UUID()
    var name: String
    var isKey = true
}

struct RecipeStep: Identifiable, Hashable {
    var id = UUID()
    var text: String
    /// 服务器给的建议计时（#150）。nil = 没问过服务器（演示、本机新建），按文字现算
    var timers: [StepTimer]? = nil

    /// 这一步可以一键开始的计时
    var suggestedTimers: [StepTimer] { timers ?? StepTimer.parse(text) }

    // 计时是从文字推出来的，不算菜谱内容：比较和哈希只看 id 和文字
    static func == (a: RecipeStep, b: RecipeStep) -> Bool { a.id == b.id && a.text == b.text }
    func hash(into h: inout Hasher) { h.combine(id); h.combine(text) }
}

/// 步骤里的一个时长，例如「焖 20～30分钟」→ seconds 1800、minSeconds 1200、text「20～30分钟」
struct StepTimer: Hashable, Codable {
    var seconds: Int
    var minSeconds: Int?
    var text: String

    /// 一键开始用的时长：有范围时先按短的算，到点看一眼，不够再加
    var startSeconds: Int { minSeconds ?? seconds }

    /// 演示菜谱和本机新建的菜谱没有服务器的计时，用同样的规则粗略认一遍：
    /// 「20分钟」「20～30分钟」「1小时」「1小时20分钟」「30秒」，最多三个，10 秒到 12 小时
    static func parse(_ text: String) -> [StepTimer] {
        let unit = #"(小时|分钟|分|秒)"#
        let num = #"(\d+(?:\.\d+)?)"#
        let pattern = "\(num)\\s*(?:[~～\\-－到至]\\s*\(num)\\s*)?\(unit)(?:\\s*\(num)\\s*(分钟|分|秒))?"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        func g(_ m: NSTextCheckingResult, _ i: Int) -> String? {
            let r = m.range(at: i); return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
        func factor(_ u: String) -> Double { u == "小时" ? 3600 : (u == "秒" ? 1 : 60) }
        var out: [StepTimer] = []
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let a = g(m, 1).flatMap(Double.init), let u = g(m, 3) else { continue }
            let extra = (g(m, 4).flatMap(Double.init) ?? 0) * (g(m, 5).map(factor) ?? 0)
            let hi = (g(m, 2).flatMap(Double.init) ?? a) * factor(u) + extra
            let lo = g(m, 2) == nil ? nil : a * factor(u) + extra
            let secs = Int(hi.rounded())
            guard (10...43_200).contains(secs) else { continue }
            out.append(StepTimer(seconds: secs, minSeconds: lo.map { Int($0.rounded()) }, text: ns.substring(with: m.range)))
            if out.count == 3 { break }
        }
        return out
    }
}

struct RecipeTranslation: Hashable {
    let locale: String
    let machine: Bool
    let reviewed: Bool
}

struct Recipe: Identifiable, Hashable {
    var id = UUID()
    var name: String
    var emoji: String
    var category: String
    var source: RecipeSource
    var minutes: Int
    var servings: Int
    var difficulty: String
    var ingredients: [RecipeIngredient]
    var tools: [RecipeTool]
    var steps: [RecipeStep]
    var tastes: [String] = []
    var favorite = false
    var createdBy: UUID?
    var createdAt: Date = .now
    var note = ""
    var forkedFrom: String?
    /// 从哪道菜谱复刻来的（连服务器时用服务器的复刻接口，保留来源关联）
    var forkOf: UUID?
    /// 导入菜谱的出处（服务器的 source_name / source_url / license_name）
    var origin: RecipeOrigin?
    /// 由 AI 草稿保存而来——只作内部记录，筛选里不暴露“AI保存”
    var fromAIDraft = false
    /// 用户拍的封面照片：本地文件的相对路径（PhotoStore），不上传
    var photoFile: String?
    /// 连服务器时服务器上的封面：取图路径（"/api/photos/{id}/image"），要带令牌
    var serverCover: String?
    var serverCoverThumb: String?
    /// 从服务器 AI 草稿来的：原样保存时要把草稿原文和 hash 一起送回去
    var aiDraft: AIDraftOrigin?
    /// Original local samples keep the built-in recipe behavior and carry their scene independently of the stored title.
    var sampleScene: RecipeScene?
    var originalName: String?
    var translation: RecipeTranslation?

    func matchesTitle(_ query: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query) ||
            originalName?.localizedCaseInsensitiveContains(query) == true
    }

    /// 会写到服务器的内容（不含收藏、封面、来源记录），用来判断「改没改」
    var content: RecipeContent {
        RecipeContent(name: name, category: category, minutes: minutes, servings: servings, difficulty: difficulty,
                      ingredients: ingredients, tools: tools, steps: steps, note: note)
    }
}

struct RecipeOrigin: Hashable {
    let name: String
    var url: String?
    var license: String?

    var displayAttribution: String {
        L("出处：\(name)") + (license.map { " · \($0)" } ?? "")
    }
}

struct RecipeContent: Hashable {
    let name: String
    let category: String
    let minutes: Int
    let servings: Int
    let difficulty: String
    let ingredients: [RecipeIngredient]
    let tools: [RecipeTool]
    let steps: [RecipeStep]
    let note: String
}

/// AI 草稿的原样内容：人没改过就照原文保存，后端才认得出是 AI 草稿
struct AIDraftOrigin: Hashable {
    let hash: String
    let write: API.RecipeWrite
    /// 刚从草稿转出来时的内容（分类除外——草稿的分类可能要人选）
    let content: RecipeContent
}

// MARK: - Cookware

struct Cookware: Identifiable, Hashable {
    var id = UUID()
    var name: String
    var quantity: Int?
    var note = ""
    var addedBy: UUID
}

// MARK: - Shopping

enum ShoppingSource: Hashable {
    case manual
    case recipeGap(String)
    case restock

    var label: String {
        switch self {
        case .manual: return L("手动")
        case .recipeGap(let n): return L("缺口 · \(n)")
        case .restock: return L("补货建议")
        }
    }
    var symbol: String {
        switch self {
        case .manual: return "pencil"
        case .recipeGap: return "fork.knife"
        case .restock: return "chart.line.downtrend.xyaxis"
        }
    }
    var tone: Color {
        switch self {
        case .manual: return Tone.inkSoft
        case .recipeGap: return Tone.urgent
        case .restock: return Tone.restock
        }
    }
}

/// 购物清单的分类：用户自建（像提醒事项的列表），可以按品类，也可以按店
struct ShoppingCategory: Identifiable, Hashable {
    var id = UUID()
    var name: String

    /// 预置的常用分类，用户可改可删
    static func presets() -> [ShoppingCategory] {
        [L("蔬菜水果"), L("肉蛋水产"), L("粮油调味"), L("日用品")].map { ShoppingCategory(name: $0) }
    }
}

struct RestockQuantityExpectation: Hashable {
    let quantity: Double?
    let unit: String?

    var quantityField: Clearable<Double> { quantity.map { .value($0) } ?? .null }
    var unitField: Clearable<String> { unit.map { .value($0) } ?? .null }
}

struct ShoppingItem: Identifiable, Hashable {
    var id = UUID()
    var name: String
    var quantity: Double?
    var unit: String
    var source: ShoppingSource = .manual
    var boughtQty: Double = 0
    var stockedQty: Double = 0
    var isDone = false
    var addedBy: UUID
    var addedAt: Date = .now
    var note = ""
    var linkedItemID: UUID?
    var doneBy: UUID?
    /// 「现在就要买」：为今天要做的菜临时加购（菜谱缺料、备菜缺口），加入时就打上
    var forToday = false
    /// 备注图：本地文件相对路径（PhotoStore），只在点开备注时看到
    var notePhotos: [String] = []
    /// 连服务器时：服务器上这样东西有几张备注图（图本身点开才取）
    var notePhotoCount = 0
    /// 已买区里对过账：差额已经决定（放回待买或不要了）
    var reconciled = false
    // 同名购物行可能属于不同批次，入库与差额只按行关联。
    var stockedItemID: UUID?
    var remainderID: UUID?
    var stockInExpectation: RestockQuantityExpectation?
    var stockInRemainingAction: String?
    // 兼容服务器旧数据中的空字符串单位，保留它与 null 的区别。
    var hasExplicitEmptyUnit = false

    var restockExpectation: RestockQuantityExpectation {
        .init(quantity: quantity.map { max(0, $0 - stockedQty) },
              unit: unit.isEmpty && !hasExplicitEmptyUnit ? nil : unit)
    }
    var stockCategoryID: UUID?
    /// 用户自建的购物分类（nil = 未分类）
    var categoryID: UUID?
    /// 清单外补登：买的时候顺手买的，直接记在已买里
    var offList = false
    /// Recipe gaps display the translated name while matching the original ingredient.
    var sourceName: String?
    /// The origin of the unit's display spelling, independent of the ingredient name.
    var unitSource: UnitSource = .stored

    mutating func setUnit(_ unit: String) {
        guard self.unit != unit else { return }
        self.unit = unit
        hasExplicitEmptyUnit = false
        unitSource = .stored
    }

    var matchName: String { sourceName ?? name }

    /// 打上「现在就要买」（为今天这顿饭临时加购的入口用）
    func forTodayMeal() -> ShoppingItem { var c = self; c.forToday = true; return c }

    var remaining: Double? { quantity.map { max(0, $0 - boughtQty) } }
    /// 已买但还没入库的数量（防重复入库）。已买的数量以 boughtQty 为准（已买区可调）
    var unstockedQty: Double { max(0, boughtQty - stockedQty) }
    var fullyStocked: Bool { isDone && unstockedQty <= 0.0001 && stockedQty > 0 }
}

// MARK: - Meal plan（今日菜单是餐计划里今天的那几顿，#115）

/// 一道菜在这顿饭里的状态。做好了：谁做的不一定知道（服务器只记这顿饭做完了）
enum MenuStatus: Hashable {
    case proposed
    case cooked(by: UUID?, at: Date)
}

enum MenuOrigin: String, Hashable {
    /// 显示用：原值是中文数据，按当前语言显示
    var title: String { LD(rawValue) }
    case recommendation = "来自推荐"
    case library = "来自菜谱库"
    case explore = "来自探索"
    case plan = "来自餐计划"
}

/// 餐次：早餐、午餐、晚餐每天都有一页；下午茶、夜宵有安排时才出现
enum MealSlot: String, CaseIterable, Hashable, Identifiable, Comparable, Codable {
    /// 显示用：原值是中文数据，按当前语言显示
    var title: String { LD(rawValue) }
    case breakfast = "早餐", lunch = "午餐", afternoonTea = "下午茶", dinner = "晚餐", lateNight = "夜宵"
    var id: String { rawValue }
    var order: Int {
        switch self {
        case .breakfast: 0
        case .lunch: 1
        case .afternoonTea: 2
        case .dinner: 3
        case .lateNight: 4
        }
    }
    static func < (a: MealSlot, b: MealSlot) -> Bool { a.order < b.order }
    /// 每天固定的三餐
    static let main: [MealSlot] = [.breakfast, .lunch, .dinner]
    var isMain: Bool { Self.main.contains(self) }
    var symbol: String {
        switch self {
        case .breakfast: return "sunrise"
        case .lunch: return "sun.max"
        case .afternoonTea: return "cup.and.saucer"
        case .dinner: return "moon.stars"
        case .lateNight: return "moon.zzz"
        }
    }
    /// 服务器上的写法（#111）
    var serverValue: String {
        switch self {
        case .breakfast: "breakfast"
        case .lunch: "lunch"
        case .afternoonTea: "afternoon_tea"
        case .dinner: "dinner"
        case .lateNight: "late_night"
        }
    }
    init?(serverValue: String) {
        guard let s = Self.allCases.first(where: { $0.serverValue == serverValue }) else { return nil }
        self = s
    }
    /// 按当前时间给一个默认餐次（只在三餐里选）：
    ///   00:00–10:29 早餐（凌晨也算早餐：今日菜单按自然日走，这时最近的一顿就是早餐）
    ///   10:30–15:59 午餐
    ///   16:00–23:59 晚餐
    static func suggested(at date: Date = .now) -> MealSlot {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        if m < 10 * 60 + 30 { return .breakfast }
        if m < 16 * 60 { return .lunch }
        return .dinner
    }
}

/// 家人对一道菜的投票：想吃 / 无所谓 / 不想吃（#112）。只是意见，不影响能不能做
enum MenuReaction: String, CaseIterable, Hashable, Identifiable {
    case want, fine, pass
    var id: String { rawValue }
    /// 只用于无障碍朗读和明细标题；界面上的标记本身是表情图形
    var label: String {
        switch self {
        case .want: return L("想吃")
        case .fine: return L("无所谓")
        case .pass: return L("不想吃")
        }
    }
    var serverValue: String {
        switch self {
        case .want: "want"
        case .fine: "neutral"
        case .pass: "not_want"
        }
    }
    init?(serverValue: String) {
        guard let r = Self.allCases.first(where: { $0.serverValue == serverValue }) else { return nil }
        self = r
    }
}

/// 一道菜的红绿灯（#115）：有人不想吃 = 红；没人不想吃、有人想吃 = 绿；其余（只有无所谓、还没人投）= 黄
enum VoteLight: Hashable {
    case red, yellow, green

    init(_ reactions: [UUID: MenuReaction]) {
        let votes = Set(reactions.values)
        if votes.contains(.pass) { self = .red }
        else if votes.contains(.want) { self = .green }
        else { self = .yellow }
    }

    var label: String {
        switch self {
        case .red: return L("有人不想吃")
        case .yellow: return L("还没人想吃")
        case .green: return L("有人想吃，没人反对")
        }
    }
}

/// 一顿饭里的一道菜：菜谱，或者一句话（比如「想出去吃」）
struct MenuEntry: Identifiable, Hashable {
    var id = UUID()
    /// 自由文本没有菜谱
    var recipeID: UUID?
    /// 自由文本的内容；菜谱的这里放服务器给的名字，菜谱找不到时拿来显示
    var text: String? = nil
    var meal: MealSlot = .dinner
    /// 谁加的：服务器不记每道菜是谁加的，那时用这顿饭的创建人
    var proposedBy: UUID?
    var proposedAt: Date = .now
    var origin: MenuOrigin = .plan
    var status: MenuStatus = .proposed
    /// 成员 → 投票。每人最多一个，可改可撤
    var reactions: [UUID: MenuReaction] = [:]
    /// 菜谱上次做是家里的哪一天（"yyyy-MM-dd"，服务器给的 last_cooked_on）
    var lastCookedOn: String?
    /// 上次做的日期是服务器说的：这时 lastCookedOn 为空才是「还没做过」。刚在这台设备上加的还不知道
    var lastCookedKnown = false

    init(id: UUID = UUID(), recipeID: UUID?, text: String? = nil, meal: MealSlot = .dinner, proposedBy: UUID?,
         proposedAt: Date = .now, origin: MenuOrigin = .plan, status: MenuStatus = .proposed,
         reactions: [UUID: MenuReaction] = [:], lastCookedOn: String? = nil, lastCookedKnown: Bool = false) {
        self.id = id; self.recipeID = recipeID; self.text = text; self.meal = meal; self.proposedBy = proposedBy
        self.proposedAt = proposedAt; self.origin = origin; self.status = status; self.reactions = reactions
        self.lastCookedOn = lastCookedOn; self.lastCookedKnown = lastCookedKnown
    }

    func members(_ r: MenuReaction) -> [UUID] { reactions.filter { $0.value == r }.map(\.key) }

    var isCooked: Bool { if case .cooked = status { return true } else { return false } }
    var isFreeText: Bool { recipeID == nil }
    var light: VoteLight { VoteLight(reactions) }
}

/// 餐计划里的一顿饭：哪天、哪一餐、几道菜（#111、#115）
struct PlannedMeal: Identifiable, Hashable {
    enum Status: String, Hashable {
        case planned, done, skipped
    }

    var id = UUID()
    /// 当天 0 点（手机本地时间）
    var day: Date
    var slot: MealSlot
    var status: Status = .planned
    var note: String = ""
    var createdBy: UUID?
    var dishes: [MenuEntry] = []

    init(id: UUID = UUID(), day: Date, slot: MealSlot, status: Status = .planned, note: String = "",
         createdBy: UUID? = nil, dishes: [MenuEntry] = []) {
        self.id = id
        self.day = Calendar.current.startOfDay(for: day)
        self.slot = slot; self.status = status; self.note = note; self.createdBy = createdBy
        self.dishes = dishes.map { var d = $0; d.meal = slot; return d }
    }

    var isPlanned: Bool { status == .planned }
    /// 做饭模式只做菜谱，一句话的跳过
    var cookableDishes: [MenuEntry] { dishes.filter { !$0.isFreeText && !$0.isCooked } }
}

/// 想吃清单里的一条（#116）：一道菜谱或一句话（「想出去吃」），可以写想哪天哪顿吃。
/// 家人投票；做饭的人排进餐计划（投票跟着过去）或不采纳。清单里只有还没处理的
struct MealWish: Identifiable, Hashable {
    var id = UUID()
    var recipeID: UUID?
    /// 自由文本的内容；菜谱的这里放服务器给的名字，菜谱找不到时拿来显示
    var text: String?
    /// 想在哪天、哪一顿吃：都可以不写
    var day: Date?
    var slot: MealSlot?
    var proposedBy: UUID?
    var createdAt: Date = .now
    var reactions: [UUID: MenuReaction] = [:]
    /// 菜谱上次做是哪天（服务器给的）
    var lastCookedOn: String?
    /// 见 MenuEntry.lastCookedKnown
    var lastCookedKnown = false

    init(id: UUID = UUID(), recipeID: UUID?, text: String? = nil, day: Date? = nil, slot: MealSlot? = nil,
         proposedBy: UUID?, createdAt: Date = .now, reactions: [UUID: MenuReaction] = [:],
         lastCookedOn: String? = nil, lastCookedKnown: Bool = false) {
        self.id = id; self.recipeID = recipeID; self.text = text
        self.day = day.map { Calendar.current.startOfDay(for: $0) }
        self.slot = slot; self.proposedBy = proposedBy; self.createdAt = createdAt
        self.reactions = reactions; self.lastCookedOn = lastCookedOn; self.lastCookedKnown = lastCookedKnown
    }

    var isFreeText: Bool { recipeID == nil }
    var light: VoteLight { VoteLight(reactions) }
    /// 写了想哪天吃，那天已经过了
    func isPastTarget(today: Date = Calendar.current.startOfDay(for: .now)) -> Bool { day.map { $0 < today } ?? false }
    /// 投票明细、投票条按一道菜来画
    var asEntry: MenuEntry {
        MenuEntry(id: id, recipeID: recipeID, text: text, meal: slot ?? .dinner, proposedBy: proposedBy,
                  proposedAt: createdAt, origin: .plan, reactions: reactions,
                  lastCookedOn: lastCookedOn, lastCookedKnown: lastCookedKnown)
    }
}

// MARK: - Activity (who did what)

struct Activity: Identifiable, Hashable {
    var id = UUID()
    var memberID: UUID
    var text: String
    var symbol: String
    var date: Date
}

// MARK: - Recommendation reasons (human words, no scores)

struct Reason: Hashable {
    enum Kind: Hashable { case priority, ready, missing, tool, substitute, recent, favorite }
    let text: String
    let kind: Kind
}

extension Reason.Kind {
    var tone: Color {
        switch self {
        case .priority: return Tone.urgent
        case .ready: return Tone.fresh
        case .missing: return Tone.restock
        case .tool: return Tone.expired
        case .substitute: return Tone.soon
        case .recent: return Tone.inkSoft
        case .favorite: return Tone.expired
        }
    }
    var symbol: String? {
        switch self {
        case .priority: return "hourglass"
        case .ready: return "checkmark"
        case .missing: return "cart"
        case .tool: return "frying.pan"
        case .substitute: return "arrow.triangle.swap"
        case .recent: return "clock.arrow.circlepath"
        case .favorite: return "heart.fill"
        }
    }
}

// MARK: - Date helpers

extension Date {
    static func day(_ offset: Int, hour: Int = 9) -> Date {
        let cal = Calendar.current
        let start = cal.startOfDay(for: .now)
        let d = cal.date(byAdding: .day, value: offset, to: start) ?? start
        return cal.date(byAdding: .hour, value: hour, to: d) ?? d
    }

    static func ago(minutes: Int) -> Date { Date().addingTimeInterval(TimeInterval(-minutes * 60)) }

    var monthDay: String {
        let f = DateFormatter(); f.locale = AppLanguage.current.locale; f.setLocalizedDateFormatFromTemplate("MMMd")
        return f.string(from: self)
    }

    var monthDayWeek: String {
        let f = DateFormatter(); f.locale = AppLanguage.current.locale; f.setLocalizedDateFormatFromTemplate("MMMdEEE")
        return f.string(from: self)
    }

    /// “刚刚 / 12分钟前 / 3小时前 / 昨天 / 3天前”
    var humanAgo: String {
        let s = Date().timeIntervalSince(self)
        if s < 60 { return L("刚刚") }
        if s < 3600 { return L("\(Int(s / 60))分钟前") }
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: self), to: Calendar.current.startOfDay(for: .now)).day ?? 0
        if days == 0 { return L("\(Int(s / 3600))小时前") }
        if days == 1 { return L("昨天") }
        if days < 30 { return L("\(days)天前") }
        return monthDay
    }

    /// 相对今天的天数（按自然日）
    var daysFromToday: Int {
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: .now), to: cal.startOfDay(for: self)).day ?? 0
    }

    var relativeDayName: String {
        switch daysFromToday {
        case 0: return L("今天")
        case 1: return L("明天")
        case 2: return L("后天")
        case -1: return L("昨天")
        default: return monthDay
        }
    }
}

func expiryText(days: Int) -> String {
    if days < 0 { return L("已逾期\(-days)天") }
    if days == 0 { return L("今天到期") }
    if days == 1 { return L("明天到期") }
    return L("剩\(days)天")
}


// MARK: - 推荐的类别（#214）

/// 和后端 `GET /api/recipes/recommendations?scene=` 一样的分法：早餐、正餐、甜品饮品；
/// 酱料不属于任何一类，只在「全部」里出现
enum RecipeScene: String, CaseIterable, Identifiable, Hashable {
    case breakfast, meal, dessertDrink = "dessert_drink", all
    var id: String { rawValue }

    var title: String {
        switch self {
        case .breakfast: return L("早餐")
        case .meal: return L("正餐")
        case .dessertDrink: return L("甜品饮品")
        case .all: return L("全部")
        }
    }

    /// 这一餐该推荐哪类：早餐推早餐，午餐晚餐都推正餐
    static func `for`(_ meal: MealSlot) -> RecipeScene {
        switch meal {
        case .breakfast: .breakfast
        case .afternoonTea: .dessertDrink
        default: .meal
        }
    }

    /// 首页「今天能做什么」：看现在几点（MealSlot.suggested）
    static func current(at date: Date = .now) -> RecipeScene { .for(MealSlot.suggested(at: date)) }
}

extension Recipe {
    var displayCategory: String { LD(category) }

    var displaySourceTitle: String {
        source == .howToCook && sampleScene != nil ? L("内置示例菜谱") : source.title
    }

    /// 这道菜属于哪类推荐；酱料为 nil（只在「全部」里）。
    /// 后端的 10 个分类编码按 SCENE_DISH_CATEGORIES 分；自建菜谱的老分类（家常菜、川菜…）和没分类的算正餐，
    /// 和后端对老数据的处理一致：早餐 / 甜品 / 饮品按名字归类
    var scene: RecipeScene? {
        if let sampleScene { return sampleScene }
        switch RecipeCategoryCode.code(category) {
        case "breakfast": return .breakfast
        case "dessert", "drink": return .dessertDrink
        case "condiment": return nil
        default: return .meal
        }
    }
}
