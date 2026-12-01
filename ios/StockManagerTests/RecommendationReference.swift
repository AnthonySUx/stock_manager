import Foundation
@testable import StockManager

// Original full-scan evaluator retained as an independent cache oracle.
extension AppStore {
    func referenceRecommendations() -> [RecipeEval] {
        recipes.map(referenceEvaluate).sorted { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            return a.score > b.score
        }
    }

    private func referenceDaysUntil(_ date: Date) -> Int {
        let calendar = recommendationCalendar()
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: recommendationNow()),
                                       to: calendar.startOfDay(for: date)).day ?? 0
    }

    private func referenceRelativeName(_ date: Date) -> String {
        switch referenceDaysUntil(date) {
        case 0: return L("今天")
        case 1: return L("明天")
        case 2: return L("后天")
        case -1: return L("昨天")
        default: return date.monthDay
        }
    }

    private func referenceDaysLeft(_ item: InventoryItem) -> Int? {
        effectiveExpiry(item, calendar: recommendationCalendar()).map(referenceDaysUntil)
    }

    private func referenceExpired(_ item: InventoryItem) -> Bool {
        (referenceDaysLeft(item) ?? 1) < 0
    }

    private func referenceExpiring(_ item: InventoryItem) -> Bool {
        guard let days = referenceDaysLeft(item) else { return false }
        return days >= 0 && days <= expiringDays
    }

    private func referenceMatches(_ ing: RecipeIngredient) -> [IngredientMatch] {
        let want = Matcher.uncachedCanonical(ing.name)
        var res: [IngredientMatch] = []
        for item in items.filter({ entersRecipes($0) && $0.quantity > 0 }) {
            let have = Matcher.uncachedCanonical(item.name, spec: item.spec)
            if have.base == want.base {
                let (fit, note) = Matcher.formFit(base: want.base, want: want.form, have: have.form, haveName: item.name)
                res.append(IngredientMatch(item: item, fit: fit, note: note))
            } else if let (fit, note) = Matcher.substitute(want: want.base, have: have.base) {
                res.append(IngredientMatch(item: item, fit: fit, note: L("用\(item.name)：\(note)")))
            }
        }
        return res.sorted { a, b in
            let ea = referenceExpired(a.item), eb = referenceExpired(b.item)
            if ea != eb { return !ea }
            if a.fit != b.fit { return a.fit > b.fit }
            return (referenceDaysLeft(a.item) ?? 999) < (referenceDaysLeft(b.item) ?? 999)   // 先用快过期的
        }
    }

    private func referenceCheck(_ ing: RecipeIngredient) -> IngredientCheck {
        let all = referenceMatches(ing)
        let valid = all.filter { !referenceExpired($0.item) && $0.fit >= .ok }
        let alternatives = all.filter { !referenceExpired($0.item) }
        guard let best = valid.first else {
            if let e = all.first(where: { referenceExpired($0.item) }) {
                return IngredientCheck(ingredient: ing, best: nil, alternatives: alternatives, state: .expiredOnly(e.item), usesExpiring: false)
            }
            return IngredientCheck(ingredient: ing, best: alternatives.first, alternatives: alternatives, state: .missing, usesExpiring: false)
        }
        let expiring = valid.contains { referenceExpiring($0.item) }
        if let need = ing.amount, !Matcher.isVague(ing.unit) {
            let same = valid.filter { Matcher.sameUnit($0.item.unit, ing.unit) }
            if same.isEmpty {
                return IngredientCheck(ingredient: ing, best: best, alternatives: valid, state: .unitMismatch, usesExpiring: expiring)
            }
            let have = same.reduce(0) { $0 + $1.item.quantity }
            let state: IngredientCheck.State = have + 0.0001 >= need ? .enough : .partial(missing: need - have)
            return IngredientCheck(ingredient: ing, best: same.first ?? best, alternatives: valid, state: state, usesExpiring: expiring)
        }
        return IngredientCheck(ingredient: ing, best: best, alternatives: valid, state: .enough, usesExpiring: expiring)
    }

    // MARK: Evaluation (rule-based, scores stay internal)

    func referenceEvaluate(_ r: Recipe) -> RecipeEval {
        let checks = r.ingredients.map(referenceCheck)
        let tools = r.tools.map { ToolCheck(tool: $0, have: cookwareConfigured ? hasTool($0.name) : nil) }
        let expiringNames = checks.compactMap { c -> String? in
            guard c.usesExpiring, let b = c.alternatives.first(where: { referenceExpiring($0.item) }) else { return nil }
            return b.item.name
        }
        let missing = checks.filter(\.countsAsMissing)
        let missingTools = tools.filter { $0.tool.isKey && $0.have == false }
        let substituted = checks.contains { c in
            guard c.satisfied, let b = c.best else { return false }
            return b.fit < .good || (b.fit == .good && Matcher.uncachedCanonical(c.ingredient.name).form != nil)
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
        if let last = cookHistory[r.id], referenceDaysUntil(last) >= -3 {
            score -= 15
            reasons.append(Reason(text: L("\(referenceRelativeName(last))刚做过"), kind: .recent))
        }
        return RecipeEval(recipe: r, checks: checks, tools: tools, reasons: reasons, score: score, expiringNames: expiringNames)
    }
}
