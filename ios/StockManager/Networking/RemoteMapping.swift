import Foundation

// 后端结构 ↔ App 模型。只做纯转换，不读写 AppStore，方便以后单独测。
//
// 几个口径（详见 docs/后端对接准备.md）：
//   · id：后端是 Int，App 是 UUID。用 RemoteID 做确定性转换（同一个后端 id 永远得到同一个 UUID），
//     不需要额外存映射表，也能从 UUID 反查回 Int。
//   · 成员：后端没有成员表，库存的 owner 是自由文本。按成员名字对上；"全家"/"家庭"/空 → 全家共用。
//   · 日期：后端 "YYYY-MM-DD" / "infinite"（不过期 → expiry = nil）。
//   · 厨具：后端只认 13 个固定编码（oven、air_fryer…），基础锅具（炒锅、汤锅…）不记录。

// MARK: - ID

enum RemoteID {
    enum Kind: UInt16 { case item = 1, restock, recipe, category, ingredient, step, tool, member, meal, mealEntry, wish }

    /// 5A0B1E00-KKKK-SSSS-0000-IIIIIIIIIIII：K=类型，S=子序号（食材/步骤的下标），I=后端 id
    static func uuid(_ kind: Kind, _ id: Int, sub: Int = 0) -> UUID {
        let s = String(format: "5A0B1E00-%04X-%04X-0000-%012llX", kind.rawValue, UInt16(truncatingIfNeeded: sub), UInt64(id))
        return UUID(uuidString: s)!
    }

    /// App UUID → 后端 id；本地新建（还没上传）的返回 nil
    static func backendID(_ uuid: UUID, as kind: Kind) -> Int? {
        let parts = uuid.uuidString.split(separator: "-")
        guard parts.count == 5, parts[0] == "5A0B1E00", UInt16(parts[1], radix: 16) == kind.rawValue else { return nil }
        return Int(parts[4], radix: 16)
    }
}

// MARK: - 日期

enum APIDate {
    static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    static func date(_ s: String?) -> Date? {
        guard let s, s != "infinite" else { return nil }
        return formatter.date(from: s)
    }
    static func string(_ d: Date?) -> String { d.map(formatter.string) ?? "infinite" }
    static func timestamp(_ s: String?) -> Date? {
        guard let s else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: s) { return d }
        // 后端时间戳不带时区（"2026-11-29T03:47:36"），存的是 UTC（models.utcnow）：
        // 按手机本地时间读会差一个时区，例如在日本刚加的显示成「9小时前」
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.date(from: String(s.prefix(19)))
    }
}

// MARK: - 菜谱分类：后端 10 个固定编码 ↔ 中文

enum RecipeCategoryCode {
    static let titles: [(code: String, title: String)] = [
        ("breakfast", "早餐"), ("meat_dish", "荤菜"), ("vegetable_dish", "素菜"), ("aquatic", "水产"),
        ("soup", "汤"), ("staple", "主食"), ("semi-finished", "半成品"), ("dessert", "甜品"),
        ("drink", "饮品"), ("condiment", "酱料"),
    ]
    static func title(_ code: String?) -> String {
        guard let code else { return "未分类" }
        return titles.first { $0.code == code }?.title ?? code
    }
    /// 中文 → 编码。App 原有的「家常菜 / 川菜 / 烤箱菜」后端没有，返回 nil，保存前要让人选
    static func code(_ title: String) -> String? {
        titles.first { $0.title == title || $0.code == title }?.code
    }
}

// MARK: - 厨具：后端编码 ↔ 中文名（与 stock_manager/api/equipment.py 的 EQUIPMENT_TERMS 一致）

enum EquipmentCatalog {
    static let terms: [(code: String, names: [String])] = [
        ("oven", ["烤箱"]), ("air_fryer", ["空气炸锅"]), ("microwave", ["微波炉"]),
        ("pressure_cooker", ["电压力锅", "压力锅", "高压锅"]), ("rice_cooker", ["电饭煲", "电饭锅", "电锅"]),
        ("steamer", ["蒸锅", "蒸笼", "蒸箱", "电蒸炉"]), ("blender", ["料理机", "破壁机", "搅拌机"]),
        ("electric_mixer", ["电动打蛋器", "厨师机"]), ("bread_machine", ["面包机"]),
        ("clay_pot", ["砂锅", "瓦煲", "瓦罐"]), ("grill", ["烧烤炉"]), ("thermometer", ["温度计"]),
        ("kitchen_scale", ["电子秤", "厨房秤"]),
    ]
    static func name(_ code: String) -> String { terms.first { $0.code == code }?.names.first ?? code }
    /// App 厨具名 → 后端编码；炒锅、平底锅这类基础锅具后端不记录，返回 nil
    static func code(forName name: String) -> String? {
        terms.first { $0.names.contains { name.contains($0) } }?.code
    }
    /// 替代组在 App 里写成一个名字：「高压锅或蒸锅」→ ["高压锅", "蒸锅"]
    static func alternatives(_ name: String) -> [String] {
        name.components(separatedBy: "或").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    /// 一个替代组的编码（去重，保留顺序）；全是基础锅具时为空
    static func codes(forName name: String) -> [String] {
        var seen = Set<String>()
        return alternatives(name).compactMap(code(forName:)).filter { seen.insert($0).inserted }
    }
    /// 编辑菜谱时能选的厨具：每个编码一个名字
    static var names: [String] { terms.map { $0.names[0] } }
}

// MARK: - 时区：设置页的城市 ↔ IANA 时区名（后端 settings.default_timezone）

enum TimezoneCity {
    static let iana: [String: String] = [
        "北京": "Asia/Shanghai", "上海": "Asia/Shanghai", "广州": "Asia/Shanghai", "深圳": "Asia/Shanghai",
        "成都": "Asia/Shanghai", "重庆": "Asia/Chongqing", "杭州": "Asia/Shanghai", "武汉": "Asia/Shanghai",
        "西安": "Asia/Shanghai", "乌鲁木齐": "Asia/Urumqi", "拉萨": "Asia/Shanghai", "香港": "Asia/Hong_Kong",
        "澳门": "Asia/Macau", "台北": "Asia/Taipei", "新加坡": "Asia/Singapore", "吉隆坡": "Asia/Kuala_Lumpur",
        "东京": "Asia/Tokyo", "首尔": "Asia/Seoul", "曼谷": "Asia/Bangkok", "迪拜": "Asia/Dubai",
        "莫斯科": "Europe/Moscow", "伦敦": "Europe/London", "巴黎": "Europe/Paris", "柏林": "Europe/Berlin",
        "纽约": "America/New_York", "多伦多": "America/Toronto", "芝加哥": "America/Chicago",
        "洛杉矶": "America/Los_Angeles", "温哥华": "America/Vancouver", "悉尼": "Australia/Sydney",
        "墨尔本": "Australia/Melbourne", "奥克兰": "Pacific/Auckland",
    ]
    /// 服务器的时区 → 城市名；同一个时区有几个城市时，优先「上海」这类常用的
    static func city(for zone: String) -> String? {
        if zone == "Asia/Shanghai" { return "上海" }
        return iana.first { $0.value == zone }?.key
    }
}

// MARK: - 后端 → App

struct RemoteMapper {
    /// 用于把 owner 文本对上成员
    let members: [Member]
    /// 当前操作人：后端没有「谁加的」，暂记在当前成员名下
    let actingMemberID: UUID

    static let sharedOwnerNames: Set<String> = ["", "全家", "家庭", "共用", "family", "shared"]

    func memberID(forOwner owner: String) -> UUID? {
        let o = owner.trimmingCharacters(in: .whitespaces)
        if Self.sharedOwnerNames.contains(o.lowercased()) { return nil }
        return members.first { $0.name == o }?.id
    }

    func ownerText(for memberID: UUID?) -> String {
        memberID.flatMap { id in members.first { $0.id == id }?.name } ?? L("全家")
    }

    /// 后端两级分类树 → App CategoryGroup / Subcategory。
    /// 后端允许库存直接挂在大类上（如「食品」），App 库存只挂小类：所以每个大类都多带一个「未细分」小类，
    /// 它的 id 就是大类自己的 id，挂在大类上的库存会落到这里。
    func categories(_ tree: [API.Category]) -> [CategoryGroup] {
        tree.sorted { $0.sortOrder < $1.sortOrder }.map { top in
            let kids = (top.children ?? []).sorted { $0.sortOrder < $1.sortOrder }
            var subs = kids.map { Subcategory(id: RemoteID.uuid(.category, $0.id), name: $0.name, emoji: "",
                                              entersRecipes: $0.recipeUsage != "never", shelfDays: $0.defaultShelfLifeDays) }
            subs.append(Subcategory(id: RemoteID.uuid(.category, top.id), name: kids.isEmpty ? top.name : "未细分",
                                    emoji: "", entersRecipes: top.recipeUsage != "never", shelfDays: top.defaultShelfLifeDays))
            return CategoryGroup(id: RemoteID.uuid(.category, top.id, sub: 0xFFFF), name: top.name, emoji: "", subs: subs)
        }
    }

    func item(_ i: API.Item, previous: InventoryItem? = nil) -> InventoryItem {
        let opened = APIDate.date(i.openedDate)
        // App 用「开封后 N 天」：由开封日和开封后到期日反推
        let daysAfterOpen: Int? = {
            guard let o = opened, let e = APIDate.date(i.openedExpirationDate) else { return nil }
            return Calendar.current.dateComponents([.day], from: o, to: e).day
        }()
        return InventoryItem(
            id: RemoteID.uuid(.item, i.id),
            name: i.name,
            spec: i.label.resolved(or: previous?.spec) ?? "",
            quantity: i.quantityValue,
            unit: i.quantityUnit,
            subcategoryID: RemoteID.uuid(.category, i.categoryId),
            expiry: APIDate.date(i.unopenedExpirationDate),
            openedAt: opened,
            daysAfterOpen: daysAfterOpen,
            location: i.location,
            // #140：先看成员 id，再按名字对；都对不上 = 全家共用
            ownerID: i.ownerMemberId.map { RemoteID.uuid(.member, $0) } ?? memberID(forOwner: i.owner),
            createdAt: APIDate.timestamp(i.createdAt) ?? APIDate.date(i.purchaseDate) ?? .now,
            createdBy: actingMemberID,
            updatedAt: APIDate.timestamp(i.updatedAt),
            note: i.notes ?? "",
            dailyUsage: i.dailyUsage.resolved(or: previous?.dailyUsage),
            thresholdDays: i.lowStockDays.resolved(or: previous?.thresholdDays),
            restockQty: i.restockQuantity.resolved(or: previous?.restockQty),
            planPriority: i.planPriority.resolved(or: previous?.planPriority ?? false)
        )
    }

    /// 补货项 → 购物清单。后端 pending = 待买；shopping_checked = 在店里勾掉了（已买未入库）；done = 已入库
    func shopping(_ r: API.RestockItem) -> ShoppingItem {
        let bought = r.shoppingChecked || r.status == "done"
        var s = ShoppingItem(
            id: RemoteID.uuid(.restock, r.id),
            name: r.name,
            quantity: r.quantityValue,
            unit: r.quantityUnit ?? "",
            source: r.sourceItemId != nil ? .restock : .manual,
            boughtQty: bought ? (r.quantityValue ?? 1) : 0,
            stockedQty: r.status == "done" ? (r.quantityValue ?? 1) : 0,
            isDone: bought,
            addedBy: actingMemberID,
            addedAt: APIDate.timestamp(r.createdAt) ?? .now,
            note: r.notes ?? "",
            unitSource: r.unitSource ?? .stored
        )
        s.hasExplicitEmptyUnit = r.quantityUnit == ""
        s.linkedItemID = r.sourceItemId.map { RemoteID.uuid(.item, $0) }
        s.stockCategoryID = r.categoryId.map { RemoteID.uuid(.category, $0) }
        s.notePhotoCount = r.notePhotoCount ?? 0
        return s
    }

    func recipe(_ r: API.Recipe) -> Recipe {
        Recipe(
            id: RemoteID.uuid(.recipe, r.id),
            name: Self.displayTitle(r.title),
            emoji: "",
            category: RecipeCategoryCode.title(r.category),
            source: r.sourceType == "howtocook" ? .howToCook : .user,
            minutes: r.cookTimeMinutes ?? 0,
            servings: Self.leadingInt(r.servings) ?? 2,
            difficulty: Self.difficulty(r.difficulty),
            ingredients: Self.recipeIngredients(r.ingredients, recipeID: r.id, recipePath: r.sourcePath),
            // 外层「都需要」→ 关键厨具；内层多选一时取第一个名字并注明
            tools: r.equipment.enumerated().map { idx, group in
                RecipeTool(id: RemoteID.uuid(.tool, r.id, sub: idx),
                           name: group.map(EquipmentCatalog.name).joined(separator: "或"), isKey: true)
            },
            steps: r.steps.sorted { $0.stepNumber < $1.stepNumber }.enumerated().map { idx, s in
                RecipeStep(id: RemoteID.uuid(.step, r.id, sub: idx), text: s.instruction, timers: s.timers ?? [])
            },
            favorite: r.isFavorite,
            createdAt: APIDate.timestamp(r.createdAt) ?? .now,
            note: r.description ?? "",
            forkedFrom: r.baseRecipeId.map { "#\($0)" },
            origin: r.isUserCreated ? nil : RecipeOrigin(name: r.sourceName, url: r.sourceUrl, license: r.licenseName),
            fromAIDraft: r.sourceType == "ai_saved",
            serverCover: Self.cover(r.coverMode, r.cover)?.imageUrl,
            serverCoverThumb: Self.cover(r.coverMode, r.cover)?.thumbUrl,
            originalName: r.titleOriginal.map(Self.displayTitle),
            translation: r.translation.map(Self.recipeTranslation)
        )
    }

    /// 封面：cover_mode 为 none 时不显示（即使菜谱有照片）
    static func cover(_ mode: String?, _ photo: API.Photo?) -> API.Photo? {
        mode == "none" ? nil : photo
    }

    /// AI 草稿 → 菜谱（还没保存）。分类为空时留「未分类」，保存前要人选
    func recipe(draft d: API.RecipeDraft, hash: String, createdBy: UUID) -> Recipe {
        let id = UUID()
        let ingredients = d.ingredients.sorted { $0.sortOrder < $1.sortOrder }.map { g in
            RecipeIngredient(name: g.ingredientName, amount: g.quantity.flatMap(Self.number),
                             unit: g.unit ?? (g.quantity.flatMap(Self.number) == nil ? (g.quantity ?? "适量") : ""),
                             optional: g.isOptional || g.isSeasoning)
        }
        let tools = d.equipment.map { group in RecipeTool(name: group.map(EquipmentCatalog.name).joined(separator: "或"), isKey: true) }
        let steps = d.steps.sorted { $0.stepNumber < $1.stepNumber }.map { RecipeStep(text: $0.instruction) }
        var r = Recipe(id: id, name: d.title, emoji: "", category: RecipeCategoryCode.title(d.category), source: .user,
                       minutes: d.cookTimeMinutes ?? 0, servings: Self.leadingInt(d.servings) ?? 2,
                       difficulty: Self.difficulty(d.difficulty), ingredients: ingredients, tools: tools, steps: steps,
                       createdBy: createdBy, createdAt: .now, note: d.description ?? "", fromAIDraft: true)
        let write = API.RecipeWrite(title: d.title, category: d.category ?? "", description: d.description, difficulty: d.difficulty,
                                    servings: d.servings, cookTimeMinutes: d.cookTimeMinutes, rawMarkdown: d.rawMarkdown,
                                    ingredients: d.ingredients, steps: d.steps, equipment: d.equipment, aiDraftHash: hash)
        r.aiDraft = AIDraftOrigin(hash: hash, write: write, content: r.content)
        return r
    }

    /// 列表食材用于库存评分，步骤在打开详情时加载
    func recipe(summary r: API.RecipeSummary) -> Recipe {
        Recipe(id: RemoteID.uuid(.recipe, r.id), name: Self.displayTitle(r.title), emoji: "", category: RecipeCategoryCode.title(r.category),
               source: r.sourceType == "howtocook" ? .howToCook : .user, minutes: r.cookTimeMinutes ?? 0, servings: 2,
               difficulty: Self.difficulty(r.difficulty), ingredients: Self.recipeIngredients(r.ingredients ?? [], recipeID: r.id, recipePath: nil),
               tools: r.equipment.enumerated().map { RecipeTool(id: RemoteID.uuid(.tool, r.id, sub: $0.offset), name: $0.element.map(EquipmentCatalog.name).joined(separator: "或")) },
               steps: [], favorite: r.isFavorite, createdAt: APIDate.timestamp(r.createdAt) ?? .now, fromAIDraft: r.sourceType == "ai_saved",
               serverCover: Self.cover(r.coverMode, r.cover)?.imageUrl, serverCoverThumb: Self.cover(r.coverMode, r.cover)?.thumbUrl,
               originalName: r.titleOriginal.map(Self.displayTitle), translation: r.translation.map(Self.recipeTranslation))
    }

    private static func recipeTranslation(_ translation: API.Translation) -> RecipeTranslation {
        RecipeTranslation(locale: translation.locale, machine: translation.machine, reviewed: translation.reviewed)
    }

    private static func recipeIngredients(_ ingredients: [API.Ingredient], recipeID: Int, recipePath: String?) -> [RecipeIngredient] {
        ingredients.sorted { $0.sortOrder < $1.sortOrder }.enumerated().map { index, ingredient in
            let quantity = ingredient.quantity?.trimmingCharacters(in: .whitespacesAndNewlines)
            let amount = quantity.flatMap(Self.number)
            let rawQuantity = quantity.flatMap { text in
                text.isEmpty || Double(text) != nil ? nil : text
            }
            // Older Chinese recipes store vague quantities without a unit.
            let legacyVagueUnit = ingredient.unit == nil ? rawQuantity.flatMap { Matcher.vagueUnits.contains($0) ? $0 : nil } : nil
            return RecipeIngredient(id: RemoteID.uuid(.ingredient, recipeID, sub: index),
                                    name: ingredient.ingredientName, amount: amount,
                                    unit: ingredient.unit ?? legacyVagueUnit ?? (amount == nil && rawQuantity == nil ? "适量" : ""),
                                    optional: ingredient.isOptional || ingredient.isSeasoning,
                                    sourceName: ingredient.sourceName, rawQuantity: legacyVagueUnit == nil ? rawQuantity : nil,
                                    conceptID: ingredient.conceptId, formID: ingredient.formId, recipePath: recipePath)
        }
    }

    /// 后端成员 → App 成员。PIN 本身从不下发，只知道有没有设；校验走服务器
    static func member(_ m: API.Member) -> Member {
        Member(id: RemoteID.uuid(.member, m.id), name: m.name, emoji: "", colorHex: colorHex(m.color) ?? 0x7A7067,
               email: "")
    }

    static func colorHex(_ s: String) -> UInt32? {
        let hex = s.hasPrefix("#") ? String(s.dropFirst()) : s
        guard hex.count == 6 else { return nil }
        return UInt32(hex, radix: 16)
    }

    static func colorString(_ hex: UInt32) -> String { String(format: "#%06X", hex) }

    /// 后端厨具编码 → App 的厨具
    func cookware(_ codes: [String]) -> [Cookware] {
        codes.enumerated().map { Cookware(id: RemoteID.uuid(.tool, 0, sub: $0.offset), name: EquipmentCatalog.name($0.element), addedBy: actingMemberID) }
    }

    // MARK: helpers

    /// HowToCook 导入的菜名带「的做法」后缀（"西红柿炒鸡蛋的做法"），显示时去掉
    static func displayTitle(_ t: String) -> String {
        t.hasSuffix("的做法") && t.count > 3 ? String(t.dropLast(3)) : t
    }

    static func number(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if let d = Double(t) { return d }
        // "1/2"
        let p = t.split(separator: "/")
        if p.count == 2, let a = Double(p[0]), let b = Double(p[1]), b != 0 { return a / b }
        return nil
    }

    static func leadingInt(_ s: String?) -> Int? {
        guard let s else { return nil }
        return Int(s.prefix { $0.isNumber })
    }

    /// HowToCook 难度是 1–5 星（"★★"），也可能是 easy/medium/hard
    static func difficulty(_ s: String?) -> String {
        guard let s, !s.isEmpty else { return "简单" }
        switch s {
        case "easy": return "简单"
        case "medium": return "中等"
        case "hard": return "较难"
        default:
            let stars = s.filter { $0 == "★" }.count
            if stars > 0 { return stars <= 2 ? "简单" : (stars == 3 ? "中等" : "较难") }
            return s
        }
    }
}

// MARK: - App → 后端（写入用）

extension RemoteMapper {
    enum WriteError: LocalizedError {
        case missingCategory(String), missingRecipeCategory(String)
        var errorDescription: String? {
            switch self {
            case .missingCategory(let n): return L("「\(n)」还没选分类，后端要求每件库存都有分类")
            case .missingRecipeCategory(let n): return L("「\(n)」的分类后端不认识，要先选早餐/荤菜/素菜等其中一个")
            }
        }
    }

    func itemCreate(_ i: InventoryItem) throws -> API.ItemCreate {
        guard let sub = i.subcategoryID, let cat = RemoteID.backendID(sub, as: .category) else { throw WriteError.missingCategory(i.name) }
        let openedExpiry: String? = {
            guard let o = i.openedAt, let d = i.daysAfterOpen else { return nil }
            return APIDate.string(Calendar.current.date(byAdding: .day, value: d, to: o))
        }()
        return API.ItemCreate(name: i.name, categoryId: cat,
                              ownerMemberId: i.ownerID.flatMap { RemoteID.backendID($0, as: .member) },
                              purchaseDate: APIDate.formatter.string(from: i.createdAt),
                              quantityValue: i.quantity, quantityUnit: i.unit,
                              location: i.location.isEmpty ? "未指定" : i.location,
                              unopenedExpirationDate: APIDate.string(i.expiry),
                              openedExpirationDate: openedExpiry,
                              openedDate: i.openedAt.map { APIDate.formatter.string(from: $0) },
                              notes: i.note.isEmpty ? nil : i.note,
                              label: i.spec.isEmpty ? nil : i.spec,
                              dailyUsage: i.dailyUsage, lowStockDays: i.thresholdDays,
                              restockQuantity: i.restockQty, planPriority: i.planPriority)
    }

    func itemUpdate(_ i: InventoryItem, from old: InventoryItem, categoryID: Int?) -> API.ItemUpdate? {
        var patch = API.ItemUpdate()
        var changed = false
        if i.name != old.name { patch.name = i.name; changed = true }
        if i.subcategoryID != old.subcategoryID, let categoryID { patch.categoryId = categoryID; changed = true }
        if i.quantity != old.quantity, i.quantity > 0 {
            patch.expectedQuantityValue = old.quantity
            patch.quantityValue = i.quantity
            changed = true
        }
        if i.unit != old.unit { patch.quantityUnit = i.unit; changed = true }
        if patch.quantityValue != nil || patch.quantityUnit != nil { patch.expectedQuantityUnit = old.unit }
        if i.location != old.location, !i.location.isEmpty { patch.location = i.location; changed = true }
        if APIDate.string(i.expiry) != APIDate.string(old.expiry) {
            patch.unopenedExpirationDate = APIDate.string(i.expiry)
            changed = true
        }
        func openedExpiry(_ item: InventoryItem) -> String? {
            guard let o = item.openedAt, let d = item.daysAfterOpen else { return nil }
            return APIDate.string(Calendar.current.date(byAdding: .day, value: d, to: o))
        }
        if openedExpiry(i) != openedExpiry(old) {
            patch.openedExpirationDate = openedExpiry(i).map { .value($0) } ?? .null
            changed = true
        }
        if APIDate.string(i.openedAt) != APIDate.string(old.openedAt) {
            patch.openedDate = i.openedAt.map { .value(APIDate.formatter.string(from: $0)) } ?? .null
            changed = true
        }
        if i.note != old.note { patch.notes = i.note.isEmpty ? .null : .value(i.note); changed = true }
        if i.ownerID != old.ownerID {
            patch.ownerMemberId = i.ownerID.flatMap { RemoteID.backendID($0, as: .member) }.map { .value($0) } ?? .null
            changed = true
        }
        if i.spec != old.spec {
            patch.label = i.spec.isEmpty ? .null : .value(i.spec)
            changed = true
        }
        if i.dailyUsage != old.dailyUsage {
            patch.dailyUsage = i.dailyUsage.map { .value($0) } ?? .null
            changed = true
        }
        if i.thresholdDays != old.thresholdDays {
            patch.lowStockDays = i.thresholdDays.map { .value($0) } ?? .null
            changed = true
        }
        if i.restockQty != old.restockQty {
            patch.restockQuantity = i.restockQty.map { .value($0) } ?? .null
            changed = true
        }
        if i.planPriority != old.planPriority {
            patch.planPriority = i.planPriority
            changed = true
        }
        return changed ? patch : nil
    }

    func restockUpdate(_ s: ShoppingItem, from old: ShoppingItem) -> API.RestockUpdate {
        var patch = API.RestockUpdate()
        if s.name != old.name { patch.name = s.name }
        if s.quantity != old.quantity {
            patch.expectedQuantityValue = old.restockExpectation.quantityField
            patch.quantityValue = s.restockExpectation.quantityField
        }
        if s.unit != old.unit {
            patch.expectedQuantityUnit = old.restockExpectation.unitField
            patch.quantityUnit = s.unit.isEmpty ? .null : .value(s.unit)
        }
        if s.unitSource != old.unitSource { patch.unitSource = s.unitSource }
        if s.note != old.note { patch.notes = s.note.isEmpty ? .null : .value(s.note) }
        return patch
    }

    func restockCreate(_ s: ShoppingItem) -> API.RestockCreate {
        API.RestockCreate(name: s.name, quantityValue: s.quantity, quantityUnit: s.unit.isEmpty ? nil : s.unit,
                          unitSource: s.unitSource, sourceItemId: s.linkedItemID.flatMap { RemoteID.backendID($0, as: .item) },
                          notes: s.note.isEmpty ? nil : s.note)
    }

    func recipeWrite(_ r: Recipe) throws -> API.RecipeWrite {
        guard let code = RecipeCategoryCode.code(r.category) else { throw WriteError.missingRecipeCategory(r.name) }
        return API.RecipeWrite(
            title: r.name, category: code, description: r.note.isEmpty ? nil : r.note,
            difficulty: r.difficulty, servings: "\(r.servings)", cookTimeMinutes: r.minutes,
            ingredients: r.ingredients.enumerated().map { idx, g in
                let quantity = g.amount.map { $0.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never)) }
                return API.Ingredient(ingredientName: g.name, quantity: g.rawQuantity ?? quantity ?? g.unit,
                               unit: g.rawQuantity == nil && g.amount == nil ? nil : g.unit, isOptional: g.optional, sortOrder: idx)
            },
            steps: r.steps.enumerated().map { API.Step(stepNumber: $0.offset + 1, instruction: $0.element.text) },
            // 只有后端认识的厨具才能写进去；炒锅等基础锅具会被丢掉
            equipment: r.tools.filter(\.isKey).map { EquipmentCatalog.codes(forName: $0.name) }.filter { !$0.isEmpty }
        )
    }

    /// App 厨具 → 后端设置里的 kitchen_equipment 编码（去重、丢掉后端不记录的基础锅具）
    func equipmentCodes(_ cookware: [Cookware]) -> [String] {
        var seen = Set<String>()
        return cookware.compactMap { EquipmentCatalog.code(forName: $0.name) }.filter { seen.insert($0).inserted }
    }
}
