import SwiftUI

struct IngredientCheck: Identifiable, Equatable {
    enum State: Equatable {
        case enough
        case partial(missing: Double)
        case missing
        case unitMismatch
        case expiredOnly(InventoryItem)
    }
    var id: UUID { ingredient.id }
    let ingredient: RecipeIngredient
    let best: IngredientMatch?
    let alternatives: [IngredientMatch]
    let state: State
    let usesExpiring: Bool

    var satisfied: Bool {
        switch state {
        case .enough, .unitMismatch: return true
        case .partial, .missing, .expiredOnly: return ingredient.optional
        }
    }
    var countsAsMissing: Bool { !satisfied }

    /// 给人看的状态：“有 · 鸡蛋 4枚” / “缺 200g” / “单位不同，做时确认”
    var statusText: String {
        switch state {
        case .enough:
            if let b = best { return L("有 · \(b.item.name) \(qtyText(b.item.quantity, b.item.unit))") }
            return L("有")
        case .partial(let m): return L("差 \(qtyText(m, ingredient.unit, source: ingredient.unitSource))")
        case .missing: return ingredient.optional ? L("可选 · 家里没有") : (ingredient.amount.map { L("缺 \(qtyText($0, ingredient.unit, source: ingredient.unitSource))") } ?? L("缺"))
        case .unitMismatch:
            if let b = best { return L("有 \(qtyText(b.item.quantity, b.item.unit)) · 单位不同，做时确认") }
            return L("单位不同")
        case .expiredOnly(let item): return L("\(item.name) 已过期，不算在内")
        }
    }

    var missingQty: Double? {
        switch state {
        case .partial(let m): return m
        case .missing, .expiredOnly: return ingredient.amount
        default: return nil
        }
    }
}

struct ToolCheck: Identifiable, Equatable {
    var id: UUID { tool.id }
    let tool: RecipeTool
    /// nil = 用户还没设置厨具，不判断
    let have: Bool?
}

struct RecipeEval: Identifiable, Equatable {
    var id: UUID { recipe.id }
    let recipe: Recipe
    let checks: [IngredientCheck]
    let tools: [ToolCheck]
    let reasons: [Reason]
    let score: Int
    let expiringNames: [String]

    var missing: [IngredientCheck] { checks.filter(\.countsAsMissing) }
    var missingKeyTools: [String] { tools.filter { $0.tool.isKey && $0.have == false }.map(\.tool.name) }
    var canMake: Bool { missing.isEmpty && missingKeyTools.isEmpty }
    var readyCount: Int { checks.filter { $0.satisfied && !$0.ingredient.optional }.count }
    var requiredCount: Int { checks.filter { !$0.ingredient.optional }.count }

    var tier: Int {
        if canMake { return 0 }
        if missingKeyTools.isEmpty && missing.count <= 2 { return 1 }
        return 2
    }

    var headline: String {
        if !missingKeyTools.isEmpty { return L("缺\(missingKeyTools.joined(separator: listSep))") }
        if missing.isEmpty { return L("库存齐全") }
        return L("缺\(missing.count)样")
    }
}

extension AppStore {

    /// 厨具设置过了才按厨具判断能不能做。连服务器时以服务器的 kitchen_equipment_configured 为准
    var cookwareConfigured: Bool { isServerMode ? serverEquipmentConfigured : !cookware.isEmpty }

    var foodItems: [InventoryItem] { items.filter { entersRecipes($0) && $0.quantity > 0 } }

    /// 有没有这件厨具。「高压锅或蒸锅」这样的替代组，有其中一件就算有；同一编码的不同叫法（高压锅 / 电压力锅）算同一件
    func hasTool(_ name: String) -> Bool {
        EquipmentCatalog.alternatives(name).contains { alt in
            let code = EquipmentCatalog.code(forName: alt)
            return cookware.contains { c in
                Matcher.sameTool(c.name, alt) || (code != nil && EquipmentCatalog.code(forName: c.name) == code)
            }
        }
    }

    // MARK: Ingredient matching

    /// Stock matches depend on the requested concept and form within one scoring pass.
    /// Quantities requested by individual recipes are checked separately.
    private struct IngredientScoring {
        let matcher: Matcher.Ingredients
        let inventory: [String: [ScoringItem]]
        private var cached: [Canon: [ScoringMatch]] = [:]

        init(matcher: Matcher.Ingredients, inventory: [String: [ScoringItem]]) {
            self.matcher = matcher
            self.inventory = inventory
        }

        mutating func matches(_ want: Canon) -> [ScoringMatch] {
            if let matches = cached[want] { return matches }
            let matches = (inventory[want.base] ?? []).compactMap { entry -> ScoringMatch? in
                let name = entry.item.name
                let have = entry.canonical
                if have.base == want.base {
                    let (fit, note) = matcher.formFit(want: want, have: have, haveName: name)
                    return ScoringMatch(entry: entry, fit: fit, note: note)
                }
                guard let (fit, note) = matcher.substitute(want: want, have: have, haveName: name) else { return nil }
                return ScoringMatch(entry: entry, fit: fit, note: L("用\(name)：\(note)"))
            }.sorted { a, b in
                let ea = a.entry.expired, eb = b.entry.expired
                if ea != eb { return !ea }
                if a.fit != b.fit { return a.fit > b.fit }
                return (a.entry.daysLeft ?? 999) < (b.entry.daysLeft ?? 999)
            }
            cached[want] = matches
            return matches
        }
    }

    private func ingredientScoring(for day: RecommendationDay) -> IngredientScoring {
        IngredientScoring(matcher: ingredientMatcher, inventory: recommendationInventory(for: day))
    }

    func ingredientMatches(_ ing: RecipeIngredient) -> [IngredientMatch] {
        var scoring = ingredientScoring(for: currentRecommendationDay)
        let want = scoring.matcher.canonical(ing)
        return scoring.matches(want).map(\.match)
    }

    func check(_ ing: RecipeIngredient) -> IngredientCheck {
        var scoring = ingredientScoring(for: currentRecommendationDay)
        let want = scoring.matcher.canonical(ing)
        return check(ing, matches: scoring.matches(want)).check
    }

    private func check(_ ing: RecipeIngredient, matches all: [ScoringMatch]) -> (check: IngredientCheck, expiringName: String?) {
        let valid = all.filter { !$0.entry.expired && $0.fit >= .ok }
        guard let best = valid.first else {
            let alternatives = all.filter { !$0.entry.expired }.map(\.match)
            if let e = all.first(where: { $0.entry.expired }) {
                return (IngredientCheck(ingredient: ing, best: nil, alternatives: alternatives, state: .expiredOnly(e.entry.item), usesExpiring: false), nil)
            }
            return (IngredientCheck(ingredient: ing, best: alternatives.first, alternatives: alternatives, state: .missing, usesExpiring: false), nil)
        }
        let expiringName = valid.first { $0.entry.daysLeft.map { $0 <= expiringDays } ?? false }?.entry.item.name
        let expiring = expiringName != nil
        let alternatives = valid.map(\.match)
        if let need = ing.amount, !Matcher.isVague(ing.unit) {
            let unit = Matcher.unitKey(ing.unit)
            let same = valid.filter { $0.entry.unit == unit }
            if same.isEmpty {
                return (IngredientCheck(ingredient: ing, best: best.match, alternatives: alternatives, state: .unitMismatch, usesExpiring: expiring), expiringName)
            }
            let have = same.reduce(0) { $0 + $1.entry.item.quantity }
            let state: IngredientCheck.State = have + 0.0001 >= need ? .enough : .partial(missing: need - have)
            return (IngredientCheck(ingredient: ing, best: (same.first ?? best).match, alternatives: alternatives, state: state, usesExpiring: expiring), expiringName)
        }
        return (IngredientCheck(ingredient: ing, best: best.match, alternatives: alternatives, state: .enough, usesExpiring: expiring), expiringName)
    }

    // MARK: Evaluation (rule-based, scores stay internal)

    func evaluate(_ r: Recipe) -> RecipeEval {
        if let cached = recipeEvaluations().byID[r.id], cached.recipe == r { return cached }
        let day = currentRecommendationDay
        var scoring = ingredientScoring(for: day)
        return score(r, scoring: &scoring, day: day)
    }

    private func score(_ r: Recipe, scoring: inout IngredientScoring, day: RecommendationDay) -> RecipeEval {
        recommendationCache.evaluationCount += 1
        let wants = r.ingredients.map(scoring.matcher.canonical)
        let results = zip(r.ingredients, wants).map { ingredient, want in
            check(ingredient, matches: scoring.matches(want))
        }
        let checks = results.map(\.check)
        let tools = r.tools.map { ToolCheck(tool: $0, have: cookwareConfigured ? hasTool($0.name) : nil) }
        let expiringNames = results.compactMap(\.expiringName)
        let missing = checks.filter(\.countsAsMissing)
        let missingTools = tools.filter { $0.tool.isKey && $0.have == false }
        let substituted = zip(checks, wants).contains { check, want in
            guard check.satisfied, let best = check.best else { return false }
            return best.fit < .good || (best.fit == .good && want.form != nil)
        }

        var score = 0
        var reasons: [Reason] = []
        if !expiringNames.isEmpty {
            score += 35 * min(2, expiringNames.count)
            reasons.append(Reason(text: L("优先消耗"), kind: .priority))
        }
        if missing.isEmpty {
            score += 40
            reasons.append(Reason(text: L("库存齐全"), kind: .ready))
        } else {
            score -= 18 * missing.count
            reasons.append(Reason(text: L("缺\(missing.count)样"), kind: .missing))
        }
        for t in missingTools {
            score -= 60
            reasons.append(Reason(text: L("缺\(t.tool.name)"), kind: .tool))
        }
        if substituted { reasons.append(Reason(text: L("形态可替代"), kind: .substitute)) }
        if r.favorite { score += 6 }
        if !Set(r.tastes).isDisjoint(with: tastePrefs) { score += 5 }
        if let last = cookHistory[r.id], day.daysUntil(last) >= -3 {
            score -= 15
            reasons.append(Reason(text: L("\(day.relativeName(last))刚做过"), kind: .recent))
        }
        return RecipeEval(recipe: r, checks: checks, tools: tools, reasons: reasons, score: score, expiringNames: expiringNames)
    }

    /// 某一类菜的推荐（#214）：首页按时间段只给早餐或正餐，酱料类不出现
    func recommendations(for scene: RecipeScene) -> [RecipeEval] {
        scene == .all ? recommendations : recommendations.filter { $0.recipe.scene == scene }
    }

    /// 某一餐还没菜时给的几道（#215）：适合这一餐的、还不在今日菜单里的，按推荐排序取前几个
    func mealPicks(for meal: MealSlot, limit: Int = 3) -> [RecipeEval] {
        Array(recommendations(for: .for(meal)).filter { !isOnMenu($0.recipe.id) }.prefix(limit))
    }

    /// 全部菜谱按库存打分排好（不分类别）：加入菜单、加一道菜这类选菜列表用
    var recommendations: [RecipeEval] { recipeEvaluations().sorted }

    private var currentRecommendationDay: RecommendationDay {
        RecommendationDay(now: recommendationNow(), calendar: recommendationCalendar())
    }

    func refreshRecommendationDay() {
        precondition(Thread.isMainThread)
        if let previous = recommendationCache.day, previous != currentRecommendationDay {
            invalidateRecommendations(.day)
        }
    }

    private func recommendationInventory(for day: RecommendationDay) -> [String: [ScoringItem]] {
        precondition(Thread.isMainThread)
        _ = recommendationRevision
        recommendationCache.advance(to: day)
        if let inventory = recommendationCache.inventory { return inventory }
        var inventory: [String: [ScoringItem]] = [:]
        let matcher = ingredientMatcher
        for item in foodItems {
            let canonical = matcher.canonical(item.name, spec: item.spec)
            let entry = ScoringItem(item: item, canonical: canonical, unit: Matcher.unitKey(item.unit),
                                    daysLeft: effectiveExpiry(item, calendar: day.calendar).map(day.daysUntil))
            inventory[canonical.base, default: []].append(entry)
            // Build every bucket in inventory order to preserve stable match ties.
            for target in matcher.lexicon.substitutionTargets(for: canonical.base) where target != canonical.base {
                inventory[target, default: []].append(entry)
            }
        }
        recommendationCache.inventory = inventory
        return inventory
    }

    private func recipeEvaluations() -> RecommendationCache.Evaluations {
        let day = currentRecommendationDay
        var scoring = ingredientScoring(for: day)
        if let current = recommendationCache.evaluations { return current }
        let previous = recommendationCache.previousByID
        var byID: [UUID: RecipeEval] = [:]
        var sorted = recipes.map { recipe in
            let result: RecipeEval
            if let cached = previous[recipe.id], cached.recipe == recipe {
                result = cached
            } else {
                result = score(recipe, scoring: &scoring, day: day)
            }
            if byID[recipe.id] == nil { byID[recipe.id] = result }
            return result
        }
        // Swift's stable sort preserves source order for ties, including after an insertion.
        sorted.sort { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            return a.score > b.score
        }
        let current = RecommendationCache.Evaluations(sorted: sorted, byID: byID)
        recommendationCache.store(current)
        return current
    }

    func recipe(_ id: UUID) -> Recipe? { recipes.first { $0.id == id } }

    var recipeCategories: [String] {
        var seen: [String] = []
        for r in recipes where !seen.contains(r.category) { seen.append(r.category) }
        return seen
    }

    // MARK: CRUD

    func recipeNeedsServerDetails(_ id: UUID) -> Bool {
        isServerMode && backendID(id, .recipe) != nil && !recipeDetailsLoaded.contains(id)
    }

    func recipeWriteProblem(_ recipe: Recipe) -> String? {
        if recipeNeedsServerDetails(recipe.id) ||
            recipe.forkOf.map(recipeNeedsServerDetails) == true {
            return L("菜谱详情还没加载，暂时无法保存。")
        }
        return nil
    }

    @MainActor
    func prepareRecipeEditor(_ mode: RecipeEditorMode) async -> Recipe? {
        switch mode {
        case .new:
            var recipe = RecipeEditorMode.blankRecipe
            recipe.createdBy = meID
            return recipe
        case .draft(let recipe):
            return recipe
        case .edit(let id):
            guard await loadRecipeDetail(id) else { return nil }
            return recipe(id)
        case .fork(let id):
            guard await loadRecipeDetail(id) else { return nil }
            return forkDraft(id)
        }
    }

    @discardableResult
    func commitRecipe(_ recipe: Recipe, toast: String?) -> Bool {
        if let problem = recipeWriteProblem(recipe) {
            banner = NetworkBanner(message: problem, retry: nil)
            return false
        }
        return commit("菜谱", toast: toast) { self.saveRecipe(recipe) }
    }

    @discardableResult
    func saveRecipe(_ r: Recipe) -> Bool {
        if let problem = recipeWriteProblem(r) {
            banner = NetworkBanner(message: problem, retry: nil)
            return false
        }
        if let i = recipes.firstIndex(where: { $0.id == r.id }) {
            recipes[i] = r
            log(L("修改了菜谱「\(r.name)」"), symbol: "pencil")
        } else {
            recipes.insert(r, at: 0)
            log(L("新建了菜谱「\(r.name)」"), symbol: "book")
        }
        return true
    }

    func deleteRecipe(_ id: UUID) {
        guard let i = recipes.firstIndex(where: { $0.id == id }) else { return }
        let r = recipes.remove(at: i)
        log(L("删除了菜谱「\(r.name)」"), symbol: "trash")
        showToast(L("已删除「\(r.name)」"), symbol: "trash", action: ToastAction(label: L("撤销")) { [weak self] in
            guard let self else { return }
            // 账号模式：从最近删除恢复（#208）；演示数据只在本机放回去
            if self.undoDeleteFromTrash(.recipe, r.id, name: r.name) { return }
            self.recipes.insert(r, at: min(i, self.recipes.count))
        })
    }

    func toggleFavorite(_ id: UUID) {
        if isServerMode { Task { @MainActor in toggleFavoriteOnServer(id) }; return }
        guard let i = recipes.firstIndex(where: { $0.id == id }) else { return }
        recipes[i].favorite.toggle()
    }

    func forkDraft(_ id: UUID) -> Recipe? {
        guard !recipeNeedsServerDetails(id), var r = recipe(id) else { return nil }
        let original = r.name
        let imported = r.source == .howToCook
        r.id = UUID()
        r.name = L("\(original)（我的版本）")
        r.source = .user
        r.forkedFrom = original
        // 只有导入的菜谱走服务器复刻：后端对家里自建的菜谱复刻会直接返回原菜谱，不会新建
        r.forkOf = imported ? id : nil
        r.createdBy = meID
        r.createdAt = .now
        r.favorite = false
        r.ingredients = r.ingredients.map { var x = $0; x.id = UUID(); return x }
        r.steps = r.steps.map { RecipeStep(text: $0.text) }
        r.tools = r.tools.map { RecipeTool(name: $0.name, isKey: $0.isKey) }
        return r
    }

    // MARK: Cooking → deduct

    struct Deduction {
        let itemID: UUID
        let amount: Double
        /// 这份归哪道菜（服务器核对过的一顿饭才知道，#113）；同一道菜出现两次时 occurrence 区分。nil = 不知道
        var recipeID: UUID? = nil
        var occurrence = 0
    }

    /// 扣了几样库存：同一样按道菜拆成几条时只算一样
    static func itemCount(_ deductions: [Deduction]) -> Int { Set(deductions.map(\.itemID)).count }

    /// 单做一道：扣库存 + 开烹饪进度；做完由用户点「完成」收尾
    func cook(_ recipeID: UUID, deductions: [Deduction], addToShopping: [ShoppingItem], menuEntryID: UUID?) {
        guard let r = recipe(recipeID) else { return }
        if isServerMode {
            // 从今日菜单或餐计划里单做一道：这道菜在一顿打算做的饭里，就带上那顿的 meal_id
            let meal = menuEntryID.flatMap(mealContaining).flatMap { $0.isPlanned ? $0.id : nil }
            MainActor.assumeIsolated { pushCook(recipeIDs: [recipeID], deductions: deductions, mealID: meal) }
        }
        applyDeductions(deductions)
        for s in addToShopping { shopping.insert(s, at: 0) }
        startCookSession(key: CookSession.key(recipeID), title: r.name, meal: nil, recipeIDs: [recipeID], entryIDs: [menuEntryID], deducted: !deductions.isEmpty)
        log(L("开始做「\(r.name)」，扣减 \(deductions.count) 项家庭库存"), symbol: "flame")
    }
}
