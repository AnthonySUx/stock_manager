import Foundation

// 后端（stock_manager FastAPI）的请求 / 响应结构，逐字段对应 stock_manager/api/schemas.py、
// recipe_schemas.py、photo_schemas.py。全部放在 `API` 命名空间里，避免和App 自己的
// Recipe、RecipeStep、Category 等模型重名。JSON 用 snake_case，编解码器统一转换。
//
// 注意：后端 id 是 Int，App 模型 id 是 UUID —— 转换在 RemoteMapping.swift 里做。

enum API {

    // MARK: - 通用

    struct Health: Decodable, Hashable { let status: String; let version: String }
    struct Message: Decodable, Hashable { let message: String }
    /// 204 No Content
    struct NoContent: Decodable, Hashable {}

    /// 错误统一格式：{"code": "...", "params": {...}, "detail": ...}
    struct ErrorBody: Decodable {
        let code: String?
        let params: [String: JSONValue]?
        let detail: JSONValue?
    }

    struct Capabilities: Decodable, Hashable {
        struct AI: Decodable, Hashable { let text: Bool; var vision = false; var asr = false }
        let ai: AI
    }

    // MARK: - 设置 /api/settings

    struct Settings: Decodable, Hashable {
        let expirationReminderDays: String
        var defaultLocale: String?
        var defaultTimezone: String?
        var kitchenEquipment: [String] = []
        var kitchenEquipmentConfigured = false
    }

    struct SettingsUpdate: Encodable {
        var expirationReminderDays: String?
        var defaultLocale: String?
        var defaultTimezone: String?
        /// 厨具：后端只认固定的编码（oven、air_fryer …），见 EquipmentCatalog
        var kitchenEquipment: [String]?
    }

    // MARK: - 家庭成员 /api/members（#109）

    /// 成员只是家庭账号里的档案，不是单独的登录。PIN 只防选错人，不是鉴权
    struct Member: Decodable, Hashable, Identifiable {
        let id: Int
        let name: String
        /// "#RRGGBB"
        let color: String
        let archived: Bool
        let position: Int
        let hasPin: Bool
    }

    struct MemberCreate: Encodable { let name: String; let color: String }
    struct MemberUpdate: Encodable { var name: String?; var color: String? }

    // MARK: - 分类 /api/categories（两级树）

    struct Category: Decodable, Hashable, Identifiable {
        let id: Int
        let name: String
        let slug: String
        let parentId: Int?
        /// always / conditional / never：是否参与菜谱匹配
        let recipeUsage: String
        var defaultShelfLifeDays: Int?
        let isSystem: Bool
        let sortOrder: Int
        var children: [Category]?
    }

    struct CategoryUpdate: Encodable {
        var name: String?
        var recipeUsage: String?
        /// .null = 清掉默认保质期
        var defaultShelfLifeDays: Clearable<Int>?
    }

    struct CategoryCreate: Encodable {
        let name: String
        var parentId: Int?
        var recipeUsage: String?
        var defaultShelfLifeDays: Int?
        var sortOrder = 0
    }

    // MARK: - 库存 /api/items

    /// "active" | "expiring soon" | "expired" | "consumed" | "moved"（后端按日期算，只读）
    /// moved：整件移到了另一个空间，只剩一条购买记录（#208）
    enum ItemStatus: String, Codable, Hashable {
        case active, expired, consumed, moved
        case expiringSoon = "expiring soon"

        /// 用完或移走了：不再算库存
        var isGone: Bool { self == .consumed || self == .moved }
    }

    // MARK: - 最近删除 /api/trash（#208）

    /// item | restock | recipe | meal | dining_note；不认识的类型照样列出来
    struct TrashEntry: Decodable, Hashable, Identifiable {
        let type: String
        let id: Int
        let title: String
        /// UTC，不带时区
        let deletedAt: String
        let deletedByMemberId: Int?
        let deletedByMemberName: String?

        var key: String { "\(type)-\(id)" }
    }

    // MARK: - 餐计划 /api/meals（#111、#112、#115）

    /// breakfast | lunch | afternoon_tea | dinner | late_night；planned | done | skipped
    struct Meal: Decodable, Hashable, Identifiable {
        let id: Int
        let date: String
        let slot: String
        let status: String
        let note: String?
        let createdByMemberId: Int?
        let entries: [MealEntry]
    }

    struct MealEntry: Decodable, Hashable, Identifiable {
        let id: Int
        let position: Int
        let recipeId: Int?
        let text: String?
        /// 菜谱的当前名字；自由文本就是那句话
        let title: String
        let lastCookedOn: String?
        /// 在这顿饭里做过（做饭时带了这顿的 meal_id）。旧服务器没有
        let cooked: Bool?
        let votes: [MealVote]
    }

    /// want | neutral | not_want
    struct MealVote: Decodable, Hashable {
        let memberId: Int
        let value: String
        let memberArchived: Bool
    }

    struct MealEntryInput: Encodable, Hashable {
        var recipeId: Int?
        var text: String?
    }

    struct MealCreate: Encodable {
        let date: String
        let slot: String
        var status: String = "planned"
        var note: String?
        var entries: [MealEntryInput] = []
    }

    /// PATCH：不传的字段不变。备注传空字符串 = 清空
    struct MealUpdate: Encodable {
        var date: String?
        var slot: String?
        var note: String?
    }

    struct MealStatusUpdate: Encodable { let status: String }
    struct MealEntryOrder: Encodable { let entryIds: [Int] }
    struct VoteInput: Encodable { let value: String }

    // MARK: - 家庭日历 /api/calendar（#152、#189）

    struct CalendarResponse: Decodable {
        let days: [CalendarDay]
        let totals: CalendarSummary
        let topRecipes: [CalendarTopRecipe]
    }

    /// date 是家里的日子（服务器已按家里的时区算好），原样显示，不在手机上换时区
    struct CalendarDay: Decodable, Hashable {
        let date: String
        let events: [CalendarEvent]
        let summary: CalendarSummary
    }

    struct CalendarSummary: Decodable, Hashable {
        var cooked = 0, purchased = 0, expiring = 0, mealsPlanned = 0, dining = 0

        init(cooked: Int = 0, purchased: Int = 0, expiring: Int = 0, mealsPlanned: Int = 0, dining: Int = 0) {
            self.cooked = cooked; self.purchased = purchased; self.expiring = expiring
            self.mealsPlanned = mealsPlanned; self.dining = dining
        }

        private enum CodingKeys: String, CodingKey { case cooked, purchased, expiring, mealsPlanned, dining }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            cooked = try c.decodeIfPresent(Int.self, forKey: .cooked) ?? 0
            purchased = try c.decodeIfPresent(Int.self, forKey: .purchased) ?? 0
            expiring = try c.decodeIfPresent(Int.self, forKey: .expiring) ?? 0
            mealsPlanned = try c.decodeIfPresent(Int.self, forKey: .mealsPlanned) ?? 0
            dining = try c.decodeIfPresent(Int.self, forKey: .dining) ?? 0
        }
    }

    struct CalendarTopRecipe: Decodable, Hashable {
        let recipeId: Int
        let title: String
        let count: Int
    }

    struct CalendarItem: Decodable, Hashable {
        let id: Int
        let name: String
        let label: String?
    }

    struct CalendarMealEntry: Decodable, Hashable {
        let recipeId: Int?
        let title: String
    }

    /// 一天里的一件事，按 kind 区分。顺序照服务器给的，不在手机上重排
    enum CalendarEvent: Decodable, Hashable {
        case meal(mealId: Int, slot: String, status: String, entries: [CalendarMealEntry])
        case cooked(recipeId: Int, title: String, mealId: Int?)
        case dining(noteId: Int, title: String, place: String?, rating: Int?)
        /// purchased | needed_now | expiring
        case inventory(kind: String, count: Int, items: [CalendarItem])
        /// 以后的服务器多出来的种类：不显示，也不让整个日历读不出来
        case unknown

        private enum CodingKeys: String, CodingKey {
            case kind, mealId, slot, status, entries, recipeId, title, noteId, place, rating, count, items
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            switch try c.decode(String.self, forKey: .kind) {
            case "meal":
                self = .meal(mealId: try c.decode(Int.self, forKey: .mealId), slot: try c.decode(String.self, forKey: .slot),
                             status: try c.decode(String.self, forKey: .status),
                             entries: try c.decodeIfPresent([CalendarMealEntry].self, forKey: .entries) ?? [])
            case "cooked":
                self = .cooked(recipeId: try c.decode(Int.self, forKey: .recipeId), title: try c.decode(String.self, forKey: .title),
                               mealId: try c.decodeIfPresent(Int.self, forKey: .mealId))
            case "dining":
                self = .dining(noteId: try c.decode(Int.self, forKey: .noteId), title: try c.decode(String.self, forKey: .title),
                               place: try c.decodeIfPresent(String.self, forKey: .place),
                               rating: try c.decodeIfPresent(Int.self, forKey: .rating))
            case let kind where ["purchased", "needed_now", "expiring"].contains(kind):
                self = .inventory(kind: kind, count: try c.decodeIfPresent(Int.self, forKey: .count) ?? 0,
                                  items: try c.decodeIfPresent([CalendarItem].self, forKey: .items) ?? [])
            default:
                self = .unknown
            }
        }
    }

    // MARK: - 想吃清单 /api/wishes（#116）

    /// open | planned | dismissed。菜谱的 title 是菜谱当前的名字，一句话的就是那句话
    struct Wish: Decodable, Hashable, Identifiable {
        let id: Int
        let recipeId: Int?
        let text: String?
        let title: String
        let lastCookedOn: String?
        let targetDate: String?
        let targetSlot: String?
        let proposedByMemberId: Int
        let status: String
        let mealId: Int?
        let createdAt: String
        let votes: [MealVote]
    }

    struct WishCreate: Encodable {
        var recipeId: Int?
        var text: String?
        var targetDate: String?
        var targetSlot: String?
    }

    /// 排进已有的一顿（mealId），或者新建一顿（date + slot）
    struct WishPlan: Encodable {
        var mealId: Int?
        var date: String?
        var slot: String?
    }

    /// POST /api/meals/{id}/copy：复制到当前账号的另一个空间
    struct MealCopy: Encodable {
        let targetSpaceId: Int
        let status: String
    }

    /// POST /api/recipes/{id}/copy
    struct CopyTarget: Encodable { let targetSpaceId: Int }

    /// POST /api/items/{id}/move：数量不传 = 全部；分类不传 = 服务器按同名分类匹配；主人不传 = 共用
    struct MoveItem: Encodable {
        let targetSpaceId: Int
        var quantityValue: Double?
        let location: String
        var categoryId: Int?
        var ownerMemberId: Int?
    }

    struct Item: Decodable, Hashable, Identifiable {
        let id: Int
        let name: String
        let categoryId: Int
        let category: Category
        /// 自由文本：后端没有成员表，存的是名字
        let owner: String
        let purchaseDate: String
        let quantityValue: Double
        let quantityUnit: String
        let location: String
        /// "YYYY-MM-DD" 或 "infinite"
        let unopenedExpirationDate: String
        let openedExpirationDate: String?
        let openedDate: String?
        let currentExpirationDate: String
        let status: ItemStatus
        let notes: String?
        let createdAt: String?
        let updatedAt: String?
        /// #140：主人可以是家庭成员（优先），也可以是一段文字；都没有 = 全家共用
        var ownerMemberId: Int?
        let label: StockField<String?>
        let dailyUsage: StockField<Double?>
        let lowStockDays: StockField<Int?>
        let restockQuantity: StockField<Double?>
        let planPriority: StockField<Bool>
        /// #282：谁正在做饭用这份库存。旧服务器没有
        var inUse: [ItemInUse]?
    }

    /// 某次做饭正在用这份库存的多少，只是提示
    struct ItemInUse: Decodable, Hashable {
        struct Holder: Decodable, Hashable { let id: Int; let name: String }
        let cookId: String
        let memberId: Int?
        let member: Holder?
        let quantity: Double
        /// UTC，不带时区
        let expiresAt: String
    }

    // MARK: - 正在用 /api/stock-holds（#282）

    /// PUT：一次做饭里还没做好的菜的全部用量，替换之前交的
    struct StockHoldUpdate: Encodable {
        var mealId: Int?
        var lines: [StockHoldLine]
    }

    struct StockHoldLine: Encodable {
        /// 这次做饭里的第几道，从 0 开始
        let dishIndex: Int
        var recipeId: Int?
        let itemId: Int
        var quantity: Double
    }

    struct ItemCreate: Encodable {
        let name: String
        let categoryId: Int
        /// #140 起选填：都不传 = 全家共用
        var owner: String?
        var ownerMemberId: Int?
        var purchaseDate: String?
        let quantityValue: Double
        let quantityUnit: String
        let location: String
        let unopenedExpirationDate: String
        var openedExpirationDate: String?
        var openedDate: String?
        var notes: String?
        var label: String?
        var dailyUsage: Double?
        var lowStockDays: Int?
        var restockQuantity: Double?
        var planPriority = false
    }

    /// PATCH：不传 = 不改。opened_* 与 notes 需要能显式传 null 来清空
    struct ItemUpdate: Encodable {
        var expectedQuantityValue: Double?
        var expectedQuantityUnit: String?
        var name: String?
        var categoryId: Int?
        var owner: String?
        var purchaseDate: String?
        var quantityValue: Double?
        var quantityUnit: String?
        var location: String?
        var unopenedExpirationDate: String?
        var openedExpirationDate: Clearable<String>?
        var openedDate: Clearable<String>?
        var notes: Clearable<String>?
        /// #140：传成员 id；.null = 不再属于某个成员
        var ownerMemberId: Clearable<Int>?
        var label: Clearable<String>?
        var dailyUsage: Clearable<Double>?
        var lowStockDays: Clearable<Int>?
        var restockQuantity: Clearable<Double>?
        var planPriority: Bool?
    }

    struct ConsumeRequest: Encodable {
        let quantity: Double
        var addToRestock = false
        var expectedQuantityValue: Double?
        var expectedQuantityUnit: String?
    }
    struct ConsumeResponse: Decodable { let id: Int; let quantityValue: Double; let status: ItemStatus; let restockItem: RestockItem? }

    // MARK: - 补货 / 购物 /api/restock

    struct RestockItem: Decodable, Hashable, Identifiable {
        let id: Int
        let name: String
        let categoryId: Int?
        let category: Category?
        let quantityValue: Double?
        let quantityUnit: String?
        var unitSource: UnitSource?
        let sourceItemId: Int?
        /// pending | done
        let status: String
        let notes: String?
        let createdAt: String?
        let doneAt: String?
        let shoppingCheckedAt: String?
        var shoppingChecked = false
        /// 这样东西在服务器上有几张备注图（含来源库存物品的，#146）；旧服务器没有这个字段
        var notePhotoCount: Int? = nil
    }

    struct RestockCreate: Encodable {
        let name: String
        var categoryId: Int?
        var quantityValue: Double?
        var quantityUnit: String?
        var unitSource: UnitSource = .stored
        var sourceItemId: Int?
        var notes: String?
    }

    struct RestockUpdate: Encodable {
        var expectedQuantityValue: Clearable<Double>?
        var expectedQuantityUnit: Clearable<String>?
        var name: String?
        var categoryId: Int?
        var quantityValue: Clearable<Double>?
        var quantityUnit: Clearable<String>?
        var unitSource: UnitSource?
        var notes: Clearable<String>?
    }

    /// 买到了 → 入库：后端在一个事务里把补货项标完成并建库存
    struct RestockDone: Encodable {
        let purchasedQuantity: Double
        var expectedQuantityValue: Clearable<Double>?
        var expectedQuantityUnit: Clearable<String>?
        var categoryId: Int?
        var owner: String?
        var purchaseDate: String?
        var location: String?
        var unopenedExpirationDate: String?
        var openedExpirationDate: String?
        var openedDate: String?
        /// #142：买得比清单少时，差额 keep（留在清单）或 drop（不要了）。后端合并 #161 前会被忽略、差额默认留下
        var remainingAction: String?
    }

    struct RestockDuplicates: Decodable {
        let query: String
        let normalizedName: String
        let candidates: [RestockItem]
    }

    // MARK: - 菜谱 /api/recipes

    struct Ingredient: Codable, Hashable {
        var ingredientName: String
        var normalizedName: String?
        /// 原文数量（字符串，如 "500"、"适量"）
        var quantity: String?
        var unit: String?
        var isOptional = false
        var isSeasoning = false
        var sortOrder = 0
        var sourceName: String?
        var conceptId: String?
        var formId: String?

        private enum CodingKeys: String, CodingKey {
            case ingredientName, normalizedName, quantity, unit, isOptional, isSeasoning, sortOrder, sourceName, conceptId, formId
        }

        // source_name describes a translated response and is never part of RecipeWrite.
        func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(ingredientName, forKey: .ingredientName)
            try fields.encodeIfPresent(normalizedName, forKey: .normalizedName)
            try fields.encodeIfPresent(quantity, forKey: .quantity)
            try fields.encodeIfPresent(unit, forKey: .unit)
            try fields.encode(isOptional, forKey: .isOptional)
            try fields.encode(isSeasoning, forKey: .isSeasoning)
            try fields.encode(sortOrder, forKey: .sortOrder)
        }
    }

    struct Translation: Decodable, Hashable {
        let locale: String
        let machine: Bool
        let reviewed: Bool
    }

    struct Step: Codable, Hashable {
        var stepNumber: Int
        var instruction: String
        /// 只读：服务器从步骤文字算出的建议计时（#150）。写菜谱时为 nil，不发送
        var timers: [StepTimer]? = nil
    }

    struct Photo: Decodable, Hashable, Identifiable {
        let id: Int
        let recipeId: Int
        let origin: String
        let group: String
        let width: Int
        let height: Int
        /// 相对路径 "/api/photos/{id}/image"，取图要带令牌
        let imageUrl: String
        let thumbUrl: String
    }

    struct RecipeSummary: Decodable, Hashable, Identifiable {
        let id: Int
        let sourceType: String
        let sourceName: String
        let title: String
        let titleOriginal: String?
        let translation: Translation?
        let category: String?
        let difficulty: String?
        let cookTimeMinutes: Int?
        let isUserCreated: Bool
        let baseRecipeId: Int?
        let isFavorite: Bool
        let hasBeenCooked: Bool
        let ingredients: [Ingredient]?
        var equipment: [[String]] = []
        var missingEquipment: [[String]] = []
        var coverMode: String?
        var cover: Photo?
        let createdAt: String?
        let updatedAt: String?
    }

    struct Recipe: Decodable, Hashable, Identifiable {
        let id: Int
        /// howtocook | user | ai_saved
        let sourceType: String
        let sourceName: String
        let sourceUrl: String?
        var sourcePath: String?
        let licenseName: String?
        let title: String
        let titleOriginal: String?
        let translation: Translation?
        let category: String?
        let description: String?
        let difficulty: String?
        let servings: String?
        let cookTimeMinutes: Int?
        let isUserCreated: Bool
        let baseRecipeId: Int?
        let isFavorite: Bool
        let hasBeenCooked: Bool
        var ingredients: [Ingredient] = []
        var steps: [Step] = []
        /// 外层是「都需要」，内层是「任选其一」
        var equipment: [[String]] = []
        var missingEquipment: [[String]] = []
        var coverMode: String?
        var cover: Photo?
        let createdAt: String?
        let updatedAt: String?
    }

    struct RecipeWrite: Encodable, Hashable {
        var title: String
        /// breakfast / meat_dish / vegetable_dish / aquatic / soup / staple / semi-finished / dessert / drink / condiment
        var category: String
        var description: String?
        var difficulty: String?
        var servings: String?
        var cookTimeMinutes: Int?
        var rawMarkdown: String?
        var ingredients: [Ingredient] = []
        var steps: [Step] = []
        var equipment: [[String]] = []
        /// 原样保存 AI 草稿时带上 /explore/expand 给的 draft_hash，后端据此记成 ai_saved
        var aiDraftHash: String?
    }

    // MARK: - AI 探索 /api/recipes/explore/stream、/explore/expand

    /// AI 草稿：和新建菜谱字段一样，只是分类可能为空（保存前要人选）
    struct RecipeDraft: Decodable, Hashable {
        let title: String
        var category: String?
        var description: String?
        var difficulty: String?
        var servings: String?
        var cookTimeMinutes: Int?
        var rawMarkdown: String?
        var ingredients: [Ingredient] = []
        var steps: [Step] = []
        var equipment: [[String]] = []
    }

    struct ExpandResponse: Decodable {
        let recipeDraft: RecipeDraft
        let draftHash: String
    }

    struct Recommendation: Decodable, Hashable, Identifiable {
        let recipeId: Int
        let title: String
        let score: Double
        let reason: String?
        let matchedInventoryItems: [String]
        let expiringInventoryItems: [String]
        let missingIngredients: [String]
        let isFavorite: Bool
        let isNewSuggestion: Bool
        let sourceType: String
        var cover: Photo?
        var id: Int { recipeId }
    }

    struct Recommendations: Decodable { let sourceNotice: String; let recommendations: [Recommendation] }

    // MARK: - 做饭扣库存

    struct ConsumeAllocation: Decodable, Hashable { let itemId: Int; let quantity: Double }

    struct ConsumePreviewItem: Decodable, Hashable {
        let ingredientName: String
        /// 菜谱是别的语言时的原名（显示名是译名）
        var sourceName: String?
        let itemId: Int
        let itemName: String
        let availableQuantity: Double
        let availableUnit: String
        let recipeQuantity: String?
        let suggestedQuantity: Double?
        let unit: String
        var allocations: [ConsumeAllocation] = []
        let needsUserInput: Bool
        let status: ItemStatus
        let currentExpirationDate: String?
        let confidence: String
    }

    struct ConsumePreview: Decodable {
        let recipeId: Int
        let title: String
        let suggestions: [ConsumePreviewItem]
        let unmatchedIngredients: [String]
    }

    /// 几道菜合起来核对（#113）：同一份库存依次分给每道菜
    struct CookPreviewRequest: Encodable { let recipeIds: [Int] }

    struct CookPreviewShortage: Decodable, Hashable {
        let name: String
        var sourceName: String?
        let unit: String?
        let totalNeeded: Double?
        let totalAvailable: Double
        /// nil = 用量没写数（「适量」），家里也没有
        let totalMissing: Double?
        /// 家里有、但正在做的菜用着的量（#282）
        var totalInUse: Double?
        let recipeIds: [Int]
    }

    struct CookPreview: Decodable {
        let recipes: [ConsumePreview]
        let shortages: [CookPreviewShortage]
    }

    struct CookConsumeItem: Encodable { let itemId: Int; let quantity: Double; var ingredientName = "" }

    struct CookRequest: Encodable {
        var consumeItems: [CookConsumeItem] = []
        var addDepletedToRestock = false
        var notes: String?
        /// 从餐计划里的一顿饭开始做：服务器检查这道菜在这顿饭里，全部做过后把这顿饭记成 done（#111）
        var mealId: Int?
        /// 哪次做饭的第几道：服务器扣库存时一并去掉这道菜的「正在用」（#282）
        var cookId: String?
        var dishIndex: Int?
    }

    struct CookLine: Decodable, Hashable {
        let itemId: Int
        let ingredientName: String
        /// consumed | skipped | insufficient
        let result: String
        let consumedQuantity: Double?
        let requested: Double?
        let available: Double?
        let reason: String?
    }

    struct CookResponse: Decodable {
        let usageHistoryId: Int
        let message: String
        let recipeId: Int
        let title: String
        // 接口用 response_model_exclude_unset，字段可能缺省
        var lines: [CookLine]?
    }

    struct MissingToRestock: Decodable {
        struct Skipped: Decodable { let name: String; let reason: String }
        let created: [RestockItem]
        let skipped: [Skipped]
    }

    struct EquipmentCatalogResponse: Decodable { let codes: [String] }
}

/// PATCH 里「显式清空」和「不传」要分开：.value(x) 传值，.null 传 JSON null；整个字段为 nil 时不编码
enum Clearable<T: Encodable>: Encodable {
    case value(T)
    case null
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .value(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
}

/// 后端错误里的 params / detail、AI 入库草稿里的候选项：任意 JSON
enum JSONValue: Codable, Hashable {
    case string(String), number(Double), bool(Bool), array([JSONValue]), object([String: JSONValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    var string: String? { if case .string(let s) = self { return s } else { return nil } }
    var number: Double? { if case .number(let n) = self { return n } else { return nil } }
    var int: Int? { number.map { Int($0) } }
    var isNull: Bool { self == .null }

    var text: String? {
        switch self {
        case .string(let s): return s
        case .number(let n): return n.formatted()
        case .bool(let b): return b ? "true" : "false"
        default: return nil
        }
    }
}

/// 旧版服务器缺字段时沿用本机值，显式 null 才代表清空。
enum StockField<Value: Decodable & Hashable>: Decodable, Hashable {
    case absent
    case present(Value)

    init(from decoder: Decoder) throws {
        self = .present(try Value(from: decoder))
    }

    func resolved(or fallback: Value) -> Value {
        switch self {
        case .absent: return fallback
        case .present(let value): return value
        }
    }
}

extension KeyedDecodingContainer {
    func decode<T>(_ type: StockField<T>.Type, forKey key: Key) throws -> StockField<T> {
        guard contains(key) else { return .absent }
        return .present(try decode(T.self, forKey: key))
    }
}
