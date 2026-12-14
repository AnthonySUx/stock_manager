import Foundation

// 做饭前的两件事：
//   1. 备菜清单——这一餐（一道或几道菜）要从家里拿什么、在哪、缺什么。同一样食材合并。
//   2. 扣减方案——每样库存扣多少。能算的全部算好；算不了的给候选量点选，不给空白输入框。

/// 某道菜对某样食材的用量
struct PrepUse: Identifiable, Hashable {
    let id = UUID()
    let recipeName: String
    let ingredient: RecipeIngredient
    var recipeID: UUID? = nil

    var amount: Double? { ingredient.amount }
    var unit: String { ingredient.unit }
    var optional: Bool { ingredient.optional }
    var isVague: Bool { amount == nil || Matcher.isVague(unit) }
    var text: String {
        let quantity = ingredient.quantityText()
        return quantity.isEmpty ? L("适量") : quantity
    }
}

/// 备菜清单的一行：一样家里的库存（或一样家里没有的食材）
struct PrepLine: Identifiable {
    let id: String
    let name: String
    let item: InventoryItem?
    let options: [IngredientMatch]
    var uses: [PrepUse]
    /// 服务器合起来核对过（#113）：缺口只看 checkedShortage，不再在本机算
    var checked = false
    var checkedShortage: Double?

    var matchName: String { uses.first?.ingredient.matchName ?? name }
    var sourceName: String? { uses.first?.ingredient.sourceName }
    var isMissing: Bool { item == nil }
    var optionalOnly: Bool { uses.allSatisfy(\.optional) }
    var location: String { item?.location ?? "" }

    /// 合并后的总量：同单位相加，不同单位并列（“3个 + 适量”）
    var totalText: String {
        var parts: [(key: String, unit: String, source: UnitSource, sum: Double)] = []
        if uses.count == 1, let use = uses.first { return use.text }
        var vague: [String] = []
        for u in uses {
            guard !u.isVague, let a = u.amount else {
                if !vague.contains(u.text) { vague.append(u.text) }
                continue
            }
            let k = Matcher.unitKey(u.unit)
            if let i = parts.firstIndex(where: { $0.key == k }) { parts[i].sum += a } else { parts.append((k, u.unit, u.ingredient.unitSource, a)) }
        }
        let totals = parts.map { qtyText($0.sum, $0.unit, source: $0.source) }
        return (totals.isEmpty ? vague : totals).joined(separator: " + ")
    }

    /// 同单位能算出来的缺口（库存单位）
    var shortage: Double? {
        if checked { return item == nil ? nil : checkedShortage }
        guard let item else { return nil }
        let need = uses.filter { !$0.isVague && !$0.optional }.compactMap { u in Matcher.convert(u.amount ?? 0, from: u.unit, to: item.unit) }.reduce(0, +)
        return need > item.quantity + 0.0001 ? need - item.quantity : nil
    }

    /// 家里没有时，要买多少
    var buyQty: (qty: Double?, unit: String, unitSource: UnitSource) {
        let real = uses.filter { !$0.isVague }
        guard let first = real.first else { return (nil, "", .stored) }
        let same = real.filter { Matcher.sameUnit($0.unit, first.unit) }
        return (same.compactMap(\.amount).reduce(0, +), first.unit, first.ingredient.unitSource)
    }
}

struct DeductCandidate: Hashable, Identifiable {
    var id: String { "\(label)-\(amount)" }
    let label: String
    let amount: Double
}

/// 扣减方案的一行
struct DeductLine: Identifiable {
    let id: String
    let name: String
    var itemID: UUID
    let options: [IngredientMatch]
    let uses: [PrepUse]
    /// 自动算出的量（库存单位）；nil = 算不了
    var auto: Double?
    /// 怎么算出来的，一句话
    var basis: String
    var approximate: Bool
    var candidates: [DeductCandidate]
    var amount: Double?
    var include: Bool
    var vagueOnly: Bool

    var needsChoice: Bool { include && amount == nil }
}

enum CookPlanner {

    static func prep(_ recipes: [Recipe], store: AppStore) -> [PrepLine] {
        var lines: [PrepLine] = []
        for r in recipes {
            for ing in r.ingredients {
                let opts = store.ingredientMatches(ing).filter { !store.isExpired($0.item) && $0.fit >= .ok }
                let use = PrepUse(recipeName: r.name, ingredient: ing, recipeID: r.id)
                let key = opts.first.map { $0.item.id.uuidString } ?? "missing:" + store.ingredientMatcher.canonical(ing).base
                if let i = lines.firstIndex(where: { $0.id == key }) {
                    lines[i].uses.append(use)
                } else {
                    let item = opts.first?.item
                    let name = ing.sourceName == nil ? (item?.name ?? ing.name) : ing.name
                    lines.append(PrepLine(id: key, name: name, item: item, options: opts, uses: [use]))
                }
            }
        }
        return lines
    }

    /// 服务器核对的结果（#113）。家里有没有、够不够、差多少都照服务器说的，本机不再判断。
    /// 服务器不核对调料、可选和常备的食材（盐、水），这些放进 unchecked，只列名字。
    struct Checked {
        var lines: [PrepLine]
        var unchecked: [String]
    }

    enum PreviewError: LocalizedError {
        case missingInventory

        var errorDescription: String? { APIError.invalidResponse.localizedDescription }
    }

    static func prep(_ recipes: [Recipe], preview: API.CookPreview, store: AppStore) throws -> Checked {
        var lines: [PrepLine] = []
        var unchecked: [String] = []
        let matcher = store.ingredientMatcher
        func same(_ ing: RecipeIngredient, _ name: String, _ source: String?) -> Bool {
            ing.name == name || (source != nil && ing.sourceName == source) || ing.sourceName == name
        }
        // 同一道菜每出现一次就加一份用量。缺口仍只采用服务器的结果。
        for r in recipes {
            guard let rid = store.backendID(r.id, .recipe),
                  let p = preview.recipes.first(where: { $0.recipeId == rid }) else { continue }
            var covered = Set<UUID>()
            func ingredient(_ name: String, _ source: String?) -> RecipeIngredient {
                let ing = r.ingredients.first { !covered.contains($0.id) && same($0, name, source) }
                    ?? RecipeIngredient(name: name, amount: nil, unit: "", sourceName: source)
                covered.insert(ing.id)
                return ing
            }
            for s in p.suggestions {
                let use = PrepUse(recipeName: r.name, ingredient: ingredient(s.ingredientName, s.sourceName), recipeID: r.id)
                guard let item = store.items.first(where: { store.backendID($0.id, .item) == s.itemId }) else {
                    throw PreviewError.missingInventory
                }
                let key = item.id.uuidString
                if let i = lines.firstIndex(where: { $0.id == key }) { lines[i].uses.append(use); continue }
                // 换一份库存用的候选（两盒鸡蛋选另一盒），服务器分的那份排第一
                let usable = store.ingredientMatches(use.ingredient).filter { !store.isExpired($0.item) && $0.fit >= .ok }
                let opts = usable.filter { $0.item.id == item.id } + usable.filter { $0.item.id != item.id }
                lines.append(PrepLine(id: key, name: s.ingredientName, item: item, options: opts, uses: [use], checked: true))
            }
            for name in p.unmatchedIngredients {
                let use = PrepUse(recipeName: r.name, ingredient: ingredient(name, nil), recipeID: r.id)
                // 前面一道菜把这样用完了：服务器对这道说「没有」，缺口在 shortages 里合起来算。归到那样库存下
                if let i = lines.firstIndex(where: { $0.item != nil && $0.uses.contains { matcher.sameIngredient($0.ingredient.matchName, use.ingredient.matchName) } }) {
                    lines[i].uses.append(use)
                    continue
                }
                let key = "missing:" + matcher.canonical(use.ingredient.matchName).base
                if let i = lines.firstIndex(where: { $0.id == key }) { lines[i].uses.append(use); continue }
                lines.append(PrepLine(id: key, name: name, item: nil, options: [], uses: [use], checked: true))
            }
            for ing in r.ingredients where !covered.contains(ing.id) && !unchecked.contains(ing.name) {
                unchecked.append(ing.name)
            }
        }
        for short in preview.shortages {
            guard let missing = short.totalMissing else { continue }
            let rids = Set(short.recipeIds)
            let i = lines.firstIndex { line in
                line.item != nil && line.uses.contains { u in
                    u.recipeID.flatMap { store.backendID($0, .recipe) }.map(rids.contains) == true
                        && (same(u.ingredient, short.name, short.sourceName) || matcher.sameIngredient(u.ingredient.matchName, short.sourceName ?? short.name))
                }
            }
            if let i { lines[i].checkedShortage = (lines[i].checkedShortage ?? 0) + missing }
        }
        return Checked(lines: lines, unchecked: unchecked)
    }

    static func deductions(_ prep: [PrepLine], store: AppStore) -> [DeductLine] {
        prep.compactMap { p in
            guard let item = p.item else { return nil }
            return line(for: item, prep: p, store: store)
        }
    }

    /// 换一份库存（比如两盒鸡蛋选另一盒）时重新算
    static func line(for item: InventoryItem, prep p: PrepLine, store: AppStore) -> DeductLine {
        let base = store.ingredientMatcher.canonical(item.name, spec: item.spec).base
        let real = p.uses.filter { !$0.isVague }
        let vagueOnly = real.isEmpty
        var sum = 0.0
        var exact = true
        var unknown = false
        for u in real {
            if let v = Matcher.convert(u.amount ?? 0, from: u.unit, to: item.unit) { sum += v }
            else if let v = Matcher.viaPack(u.amount ?? 0, from: u.unit, spec: item.spec) { sum += v; exact = false }
            else if let v = Matcher.estimate(base: base, amount: u.amount ?? 0, from: u.unit, to: item.unit) { sum += v; exact = false }
            else { unknown = true }
        }
        var auto: Double? = nil
        var basis: String
        let useText = real.map { p.uses.count > 1 ? "\($0.recipeName) \($0.text)" : L("菜谱 \($0.text)") }.joined(separator: " + ")
        if vagueOnly {
            basis = L("适量，默认不扣")
        } else if unknown {
            basis = L("\(useText)，和库存单位「\(QuantityDisplay.unitLabel(item.unit))」对不上")
        } else {
            let v = Matcher.roundFor(unit: item.unit, sum)
            if v > item.quantity + 0.0001 {
                auto = item.quantity
                basis = L("\(useText)，不够，先用掉全部")
            } else {
                auto = v
                basis = exact ? useText : L("\(useText)，约合 \(qtyText(v, item.unit))")
            }
        }

        var cands: [DeductCandidate] = []
        func add(_ label: String, _ v: Double) {
            let v = min(v, item.quantity)
            guard v > 0, !cands.contains(where: { abs($0.amount - v) < 0.0001 }) else { return }
            cands.append(DeductCandidate(label: label, amount: v))
        }
        let q = item.quantity
        if let auto { add(L("按菜谱 \(qtyText(auto, item.unit))"), auto) }
        if auto == nil, q > 0 { add(L("一小份 \(qtyText(Matcher.roundFor(unit: "份", q * 0.2), item.unit))"), Matcher.roundFor(unit: "份", q * 0.2)) }
        if q > 0 {
            let half = q >= 2 ? Matcher.roundFor(unit: item.unit, q / 2) : Matcher.roundFor(unit: "份", q / 2)
            add(L("一半 \(qtyText(half, item.unit))"), half)
        }
        add(q <= 1 ? L("用完这包 \(qtyText(q, item.unit))") : L("用完 \(qtyText(q, item.unit))"), q)
        if q > 1 { add(qtyText(1, item.unit), 1) }

        return DeductLine(id: p.id, name: item.name, itemID: item.id, options: p.options, uses: p.uses,
                          auto: auto, basis: basis, approximate: !exact, candidates: cands,
                          amount: auto, include: !vagueOnly, vagueOnly: vagueOnly)
    }
}

// MARK: - 单位：同量纲换算 + 少量常识估算（仅用于给出建议值）

extension Matcher {
    private static let mass: [String: Double] = ["g": 1, "kg": 1000, "斤": 500, "两": 50]
    private static let volume: [String: Double] = ["ml": 1, "l": 1000]
    private static let pieceUnits: Set<String> = ["个", "根"]

    /// 同量纲精确换算（个=枚、g=克 也在这里：别名单位直接 1:1）
    static func convert(_ v: Double, from: String, to: String) -> Double? {
        let a = unitKey(from), b = unitKey(to)
        if a == b { return v }
        if let x = mass[a], let y = mass[b] { return v * x / y }
        if let x = volume[a], let y = volume[b] { return v * x / y }
        return nil
    }

    /// 规格里写了每份多少（“1L/盒”“500g/袋”）：菜谱 100ml → 0.1 盒
    static func viaPack(_ v: Double, from: String, spec: String) -> Double? {
        guard let m = spec.firstMatch(of: /([0-9]+(?:\.[0-9]+)?)\s*(ml|mL|L|l|g|kg|毫升|升|克|千克)/),
              let size = Double(m.1), size > 0,
              let inPack = convert(v, from: from, to: String(m.2)) else { return nil }
        return inPack / size
    }

    /// 一个大概多重（克）
    private static let gramsPerPiece: [String: Double] = [
        "tomato": 150, "potato": 200, "egg": 50, "eggplant": 250, "green_pepper": 100, "carrot": 150, "broccoli": 300,
        "apple": 200, "onion": 200, "ginger": 50, "cucumber": 200,
    ]
    /// 小单位 → 大单位的大概比例
    private static let ratios: [String: [String: (String, Double)]] = [
        "garlic": ["瓣": ("头", 1.0 / 10)],
        "scallion": ["根": ("把", 1.0 / 8)],
    ]

    /// 跨量纲的大概估算（菜谱写 g、库存是“个”这种）
    static func estimate(base: String, amount: Double, from: String, to: String) -> Double? {
        let a = unitKey(from), b = unitKey(to)
        if let (target, f) = ratios[base]?[a], target == unitKey(b) { return amount * f }
        if let (target, f) = ratios[base]?[b], target == a { return amount / f }
        if let w = gramsPerPiece[base] {
            if let x = mass[a], pieceUnits.contains(b) || b == "块" || b == "颗" { return amount * x / w }
            if let y = mass[b], pieceUnits.contains(a) || a == "块" || a == "颗" { return amount * w / y }
        }
        return nil
    }

    private static let localizedCountUnits: Set<String> = [
        "個", "本", "パック", "缶", "株",
        "pcs", "pc", "bottle", "bottles", "box", "boxes", "pack", "packs", "can", "cans",
        "slice", "slices", "tube", "tubes", "roll", "rolls", "head", "heads", "bag", "bags",
    ]
    private static let chineseCountUnits: Set<String> = [
        "个", "根", "瓶", "盒", "包", "罐", "片", "支", "节", "卷", "提", "颗",
    ]
    private static let imperialMeasurementUnits: Set<String> = ["oz", "lb", "fl oz"]

    static func roundFor(unit: String, _ v: Double) -> Double {
        let k = unitKey(unit)
        // 枚 and 袋 are already covered by the 个 and 包 aliases.
        // Count units round up from one; below one they fall through to tenths, as on main.
        if (chineseCountUnits.contains(k) || localizedCountUnits.contains(k)) && v >= 1 { return v.rounded(.up) }
        let rounded = roundToTenth(v)
        if mass[k] != nil || volume[k] != nil || imperialMeasurementUnits.contains(k) { return rounded }
        return max(0.1, rounded)
    }
}

extension AppStore {
    /// 连服务器时，一顿饭要用的食材由服务器合起来核对（POST /recipes/cook-preview，#113）。
    /// 读不到就抛错，由页面显示错误页——不退回本机核对。
    @MainActor
    func checkMeal(_ recipes: [Recipe]) async throws -> CookPlanner.Checked {
        guard let client = server else { throw SyncError.notSynced(UUID(), L("家里的服务器")) }
        var ids: [Int] = []
        for r in recipes {
            guard let id = backendID(r.id, .recipe) else { throw SyncError.notSynced(r.id, r.name) }
            if !ids.contains(id) { ids.append(id) }
        }
        guard !ids.isEmpty else { return CookPlanner.Checked(lines: [], unchecked: []) }
        var retried = false
        do {
            while true {
                try await refreshForCookPreview(client)
                guard usesServer(client) else { throw CancellationError() }
                try Task.checkCancellation()
                let preview = try await client.cookPreview(recipeIDs: ids)
                guard usesServer(client) else { throw CancellationError() }
                try Task.checkCancellation()
                do {
                    return try CookPlanner.prep(recipes, preview: preview, store: self)
                } catch CookPlanner.PreviewError.missingInventory where !retried {
                    // 库存在刷新和核对之间变了，重新刷新并核对一次。
                    retried = true
                }
            }
        } catch {
            guard usesServer(client), !Task.isCancelled else { throw CancellationError() }
            if case APIError.server(_, "space_not_found", _) = error {
                await spaceWentAway(from: client)
                guard usesServer(client) else { throw CancellationError() }
            }
            throw error
        }
    }

    /// 一顿饭做完：一次扣完全部库存，所有菜标成“做好了”
    /// 一顿饭扣完库存、开始做：只扣库存、开一个烹饪进度。菜不在这里标「做好了」——
    /// 每道菜做好时单独标，或者最后点「完成这顿饭」一起收尾。中途退出 = 暂停，不算完成。
    func cookMeal(_ mealID: UUID, entryIDs: [UUID], deductions: [Deduction], addToShopping: [ShoppingItem]) {
        guard let meal = plannedMeal(mealID) else { return }
        let dishes = entryIDs.compactMap { id in meal.dishes.first { $0.id == id } }
        let rids = dishes.compactMap(\.recipeID)
        if isServerMode {
            // 打算做的饭：带上 meal_id，服务器在这顿饭的菜都做过后把它记成做完
            MainActor.assumeIsolated { pushCook(recipeIDs: rids, deductions: deductions, mealID: meal.isPlanned ? mealID : nil) }
        }
        applyDeductions(deductions)
        for s in addToShopping { shopping.insert(s, at: 0) }
        let names = rids.compactMap { recipe($0)?.name }
        startCookSession(key: CookSession.key(meal: mealID), title: meal.slot.rawValue, meal: meal.slot, mealID: mealID,
                         recipeIDs: rids, entryIDs: dishes.map(\.id), deducted: !deductions.isEmpty)
        log(L("开始做\(meal.slot.title)：\(names.joined(separator: listSep))，一次扣减 \(deductions.count) 项家庭库存"), symbol: "flame")
    }

    func applyDeductions(_ deductions: [Deduction]) {
        for d in deductions {
            if let i = items.firstIndex(where: { $0.id == d.itemID }) {
                items[i].quantity = max(0, items[i].quantity - d.amount)
                items[i].updatedBy = meID
                items[i].updatedAt = .now
            }
        }
    }
}
