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
    /// 同一道菜在这顿饭里第几次出现（从 0 开始）
    var occurrence = 0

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
    /// 服务器也从别的几份同样的库存里分了量（第一份不够，从第二份补）。只用来显示家里一共有的
    var otherBatches: [InventoryItem] = []
    /// 正在做的菜用着、所以没分给这几道菜的量（#282）：「2 个」。
    /// 算作家里没有时是家里全部的；有 item 时只是缺口那部分，在没列出来的另外几份上
    var inUseText: String?

    /// 「家里 2个」；分在几份库存上时每份都列出来：「家里 2个 + 6个」
    var homeText: String? {
        guard let item else { return nil }
        let all = ([item] + otherBatches).map { qtyText($0.quantity, $0.unit) }.joined(separator: " + ")
        return L("家里 \(all)")
    }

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
    var uses: [PrepUse]
    /// 自动算出的量（库存单位）；nil = 算不了
    var auto: Double?
    /// 怎么算出来的，一句话
    var basis: String
    var approximate: Bool
    var candidates: [DeductCandidate]
    var amount: Double?
    var include: Bool
    var vagueOnly: Bool
    /// 每道菜分到的量（库存单位）：服务器核对过的照服务器分的（#113），否则按菜谱用量分。做好哪道扣哪道的
    var shares: [Share] = []
    /// 一样食材分在几份库存上时，这一行只管其中一份。换一份库存时只换这一份，不按整道菜的用量重算
    var part: Part?

    struct Part: Hashable {
        /// 每道菜的量，单位是 unit
        var shares: [Share]
        var unit: String
    }

    var needsChoice: Bool { include && amount == nil }

    /// 一道菜分到的量。同一道菜在这顿饭里出现两次时，occurrence 区分第几次
    struct Share: Hashable {
        let recipeID: UUID
        let occurrence: Int
        let recipeName: String
        var amount: Double
    }

    /// 这一行要扣的，按道菜拆开：按顺序先满足每道菜分到的量，多扣的算在最后一道，少扣的从后面的菜里减。
    /// 不知道归哪道菜时只有一条，不带菜。
    var deductions: [AppStore.Deduction] {
        guard include, let total = amount, total > 0 else { return [] }
        guard !shares.isEmpty else { return [.init(itemID: itemID, amount: total)] }
        return Self.split(total, over: shares).map {
            .init(itemID: itemID, amount: $0.amount, recipeID: $0.recipeID, occurrence: $0.occurrence)
        }
    }

    /// 把一个总量按顺序分给各道菜，剩下的都算在最后一道
    static func split(_ total: Double, over shares: [Share]) -> [Share] {
        var left = total
        var out: [Share] = []
        for (i, s) in shares.enumerated() {
            let take = i == shares.count - 1 ? left : min(left, s.amount)
            left -= take
            if take > 0.0001 { var s = s; s.amount = take; out.append(s) }
        }
        return out
    }
}

enum CookPlanner {

    static func prep(_ recipes: [Recipe], store: AppStore) -> [PrepLine] {
        var lines: [PrepLine] = []
        var seen: [UUID: Int] = [:]
        for r in recipes {
            let occurrence = seen[r.id, default: 0]
            seen[r.id] = occurrence + 1
            for ing in r.ingredients {
                let opts = store.ingredientMatches(ing).filter { !store.isExpired($0.item) && $0.fit >= .ok }
                let use = PrepUse(recipeName: r.name, ingredient: ing, recipeID: r.id, occurrence: occurrence)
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
        /// 服务器给每道菜分好的库存（allocations）：扣库存页的默认量照这个，提交时按道菜分开发
        var allocations: [Allocation] = []
    }

    struct Allocation: Hashable {
        let recipeID: UUID
        /// 同一道菜在这顿饭里第几次出现（从 0 开始）
        let occurrence: Int
        let recipeName: String
        /// 这一样归在备菜清单的哪一行（第一批库存那行）；分到的可能是另一批
        let lineID: String
        let itemID: UUID
        var quantity: Double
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
        var allocations: [Allocation] = []
        var seen: [UUID: Int] = [:]
        for r in recipes {
            guard let rid = store.backendID(r.id, .recipe),
                  let p = preview.recipes.first(where: { $0.recipeId == rid }) else { continue }
            let occurrence = seen[r.id, default: 0]
            seen[r.id] = occurrence + 1
            var covered = Set<UUID>()
            func ingredient(_ name: String, _ source: String?) -> RecipeIngredient {
                let ing = r.ingredients.first { !covered.contains($0.id) && same($0, name, source) }
                    ?? RecipeIngredient(name: name, amount: nil, unit: "", sourceName: source)
                covered.insert(ing.id)
                return ing
            }
            for s in p.suggestions {
                let use = PrepUse(recipeName: r.name, ingredient: ingredient(s.ingredientName, s.sourceName), recipeID: r.id, occurrence: occurrence)
                guard let item = store.items.first(where: { store.backendID($0.id, .item) == s.itemId }) else {
                    throw PreviewError.missingInventory
                }
                let key = item.id.uuidString
                for a in s.allocations where a.quantity > 0 {
                    guard let batch = store.items.first(where: { store.backendID($0.id, .item) == a.itemId }) else {
                        throw PreviewError.missingInventory
                    }
                    allocations.append(Allocation(recipeID: r.id, occurrence: occurrence, recipeName: r.name,
                                                  lineID: key, itemID: batch.id, quantity: a.quantity))
                }
                let others = s.allocations.filter { $0.quantity > 0 }.compactMap { a in
                    store.items.first { store.backendID($0.id, .item) == a.itemId }
                }.filter { $0.id != item.id }
                if let i = lines.firstIndex(where: { $0.id == key }) {
                    lines[i].uses.append(use)
                    for b in others where !lines[i].otherBatches.contains(where: { $0.id == b.id }) { lines[i].otherBatches.append(b) }
                    continue
                }
                // 换一份库存用的候选（两盒鸡蛋选另一盒），服务器分的那份排第一
                let usable = store.ingredientMatches(use.ingredient).filter { !store.isExpired($0.item) && $0.fit >= .ok }
                let opts = usable.filter { $0.item.id == item.id } + usable.filter { $0.item.id != item.id }
                var line = PrepLine(id: key, name: s.ingredientName, item: item, options: opts, uses: [use], checked: true)
                for b in others where !line.otherBatches.contains(where: { $0.id == b.id }) { line.otherBatches.append(b) }
                lines.append(line)
            }
            for name in p.unmatchedIngredients {
                let use = PrepUse(recipeName: r.name, ingredient: ingredient(name, nil), recipeID: r.id, occurrence: occurrence)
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
            let rids = Set(short.recipeIds)
            if let used = short.totalInUse, used > 0.0001,
               let i = lines.firstIndex(where: { line in line.item == nil && line.uses.contains { u in
                   same(u.ingredient, short.name, short.sourceName) || matcher.sameIngredient(u.ingredient.matchName, short.sourceName ?? short.name)
               } }) {
                lines[i].inUseText = qtyText(used, short.unit ?? "")
            }
            guard let missing = short.totalMissing else { continue }
            let i = lines.firstIndex { line in
                line.item != nil && line.uses.contains { u in
                    u.recipeID.flatMap { store.backendID($0, .recipe) }.map(rids.contains) == true
                        && (same(u.ingredient, short.name, short.sourceName) || matcher.sameIngredient(u.ingredient.matchName, short.sourceName ?? short.name))
                }
            }
            guard let i, let item = lines[i].item else { continue }
            lines[i].checkedShortage = (lines[i].checkedShortage ?? 0) + missing
            // 这一行列出来的库存各自会写谁在用；另外几份全被占着的，在这里补一句
            let listed = ([item] + lines[i].otherBatches).map { $0.quantity - store.unusedQuantity($0) }.reduce(0, +)
            if let used = short.totalInUse, used > listed + 0.0001 { lines[i].inUseText = qtyText(used - listed, short.unit ?? item.unit) }
        }
        return Checked(lines: lines, unchecked: unchecked, allocations: allocations)
    }

    static func deductions(_ prep: [PrepLine], store: AppStore) -> [DeductLine] {
        var taken = Set(prep.compactMap { $0.item?.id })
        return prep.compactMap { p in
            guard let item = p.item else { return nil }
            let l = line(for: item, prep: p, store: store)
            guard let other = lessUsed(than: item, need: l.auto, options: p.options, taken: taken, store: store) else { return l }
            taken.insert(other.id)
            return line(for: other, prep: p, store: store)
        }
    }

    /// 排第一的那份有人正在用、剩下的不够（#282）：换成没人用的部分更多的另一份，够用的优先。
    /// 只换成同样合适、单位换算得出来的；没有更好的 = nil
    private static func lessUsed(than item: InventoryItem, need: Double?, options: [IngredientMatch], taken: Set<UUID>,
                                 store: AppStore) -> InventoryItem? {
        let free = store.unusedQuantity(item)
        guard let need, free < item.quantity - 0.0001, need > free + 0.0001 else { return nil }
        let fit = options.first { $0.item.id == item.id }?.fit ?? .ok
        var best: (item: InventoryItem, free: Double)?
        for o in options where o.fit >= fit && !taken.contains(o.item.id) {
            guard let v = Matcher.convert(store.unusedQuantity(o.item), from: o.item.unit, to: item.unit) else { continue }
            if v >= need - 0.0001 { return o.item }
            if v > (best?.free ?? free) + 0.0001 { best = (o.item, v) }
        }
        return best?.item
    }

    /// 服务器核对过的一顿饭：有分配的库存照服务器分的量扣，并记下每道菜各分多少；
    /// 服务器没给量的（适量、单位对不上）照旧在本机给候选量。
    /// 一样食材分在两批库存上（第一盒不够、从第二盒补）时，第二批单独一行，排在第一批后面。
    static func deductions(_ checked: Checked, store: AppStore) -> [DeductLine] {
        var out: [DeductLine] = []
        var done = Set<UUID>()
        func shares(_ itemID: UUID) -> [DeductLine.Share] {
            var list: [DeductLine.Share] = []
            for a in checked.allocations where a.itemID == itemID {
                if let i = list.firstIndex(where: { $0.recipeID == a.recipeID && $0.occurrence == a.occurrence }) {
                    list[i].amount += a.quantity
                } else {
                    list.append(.init(recipeID: a.recipeID, occurrence: a.occurrence, recipeName: a.recipeName, amount: a.quantity))
                }
            }
            return list
        }
        func serverLine(_ item: InventoryItem, prep p: PrepLine, split: Bool) -> DeductLine {
            var l = line(for: item, prep: p, store: store)
            var s = shares(item.id)
            guard !s.isEmpty else { return l }
            // 同一道菜出现两次时每次都算一份，合起来不能超过现有的：从后面的菜里减
            var over = s.map(\.amount).reduce(0, +) - item.quantity
            var i = s.count - 1
            while over > 0.0001, i >= 0 {
                let cut = min(over, s[i].amount)
                s[i].amount -= cut
                over -= cut
                i -= 1
            }
            s.removeAll { $0.amount <= 0.0001 }
            let total = min(item.quantity, s.map(\.amount).reduce(0, +))
            guard total > 0 else { return l }
            l.shares = s
            if split { l.part = .init(shares: s, unit: item.unit) }
            l.auto = total
            l.amount = total
            l.include = true
            l.approximate = false
            // 分在两份库存上时，这一份只是菜谱用量的一部分：写清是哪道菜的，不写「菜谱 N」
            l.basis = s.count > 1 || p.uses.count > 1 || split
                ? s.map { "\($0.recipeName) \(qtyText($0.amount, item.unit))" }.joined(separator: " + ")
                : L("菜谱 \(qtyText(total, item.unit))")
            // 服务器没分到量的菜（单位对不上）：不算进默认量，说一声，自己加
            let shared = Set(s.map(\.recipeID))
            let left = p.uses.filter { u in !u.isVague && !u.optional && u.recipeID.map { !shared.contains($0) } == true }
            if !left.isEmpty, !p.id.contains("+") {
                l.basis += L("；\(left.map { "\($0.recipeName) \($0.text)" }.joined(separator: listSep)) 没算进去，要用就加上")
            }
            l.candidates.removeAll { abs($0.amount - total) < 0.0001 }
            l.candidates.insert(DeductCandidate(label: L("按菜谱 \(qtyText(total, item.unit))"), amount: total), at: 0)
            return l
        }
        for p in checked.lines {
            guard let item = p.item else { continue }
            let split = Set(checked.allocations.filter { $0.lineID == p.id }.map(\.itemID)).count > 1
            if !done.contains(item.id) {
                done.insert(item.id)
                out.append(serverLine(item, prep: p, split: split))
            }
            // 同一样食材分到的其他批次
            var extra: [UUID] = []
            for a in checked.allocations where a.lineID == p.id && !done.contains(a.itemID) && !extra.contains(a.itemID) {
                extra.append(a.itemID)
            }
            for id in extra {
                guard let batch = store.item(id) else { continue }
                done.insert(id)
                let other = PrepLine(id: p.id + "+" + id.uuidString, name: batch.name, item: batch, options: p.options, uses: p.uses, checked: true)
                out.append(serverLine(batch, prep: other, split: true))
            }
        }
        // 家里有、但全被正在做的菜用着的（#282）：只是提示，不拦。照样列出来，默认不扣，要用自己加
        for p in checked.lines where p.item == nil && p.inUseText != nil {
            guard let use = p.uses.first else { continue }
            let opts = store.ingredientMatches(use.ingredient).filter { !store.isExpired($0.item) && $0.fit >= .ok && $0.item.quantity > 0 }
            guard let item = opts.first(where: { !done.contains($0.item.id) })?.item else { continue }
            done.insert(item.id)
            var l = line(for: item, prep: PrepLine(id: p.id, name: p.name, item: item, options: opts, uses: p.uses), store: store)
            l.include = false
            out.append(l)
        }
        // 分到的不够，另外还有全被占着的一份：同样列出来，只管还差的量，默认不扣
        for p in checked.lines where p.inUseText != nil {
            guard let first = p.item, let after = out.lastIndex(where: { $0.id == p.id || $0.id.hasPrefix(p.id + "+") }),
                  let busy = p.options.first(where: { o in
                      !done.contains(o.item.id) && o.item.quantity > 0 && Matcher.sameUnit(o.item.unit, first.unit) && store.unusedQuantity(o.item) <= 0.0001
                  })?.item else { continue }
            var given = checked.allocations.filter { $0.lineID == p.id }
            let lacking = p.uses.compactMap { u -> PrepUse? in
                guard !u.isVague, var need = Matcher.convert(u.amount ?? 0, from: u.unit, to: first.unit) else { return nil }
                for i in given.indices where given[i].recipeID == u.recipeID && given[i].occurrence == u.occurrence {
                    let cut = min(need, given[i].quantity)
                    need -= cut
                    given[i].quantity -= cut
                }
                guard need > 0.0001 else { return nil }
                return PrepUse(recipeName: u.recipeName, ingredient: RecipeIngredient(name: busy.name, amount: need, unit: first.unit),
                               recipeID: u.recipeID, occurrence: u.occurrence)
            }
            guard !lacking.isEmpty else { continue }
            done.insert(busy.id)
            var l = line(for: busy, prep: PrepLine(id: p.id + "+" + busy.id.uuidString, name: busy.name, item: busy, options: p.options, uses: lacking),
                         store: store, named: true)
            l.include = false
            out.insert(l, at: after + 1)
        }
        return out
    }

    /// 扣减页上「换一份」：换成另一份库存，量在本机重新算。
    /// 同单位时每道菜分到的量照旧；单位不同时按菜谱用量换算着分，换算不了就算在用它的第一道菜上
    /// 换到的那份如果给别的正在做的菜留了量，也先留出来
    static func switched(_ old: DeductLine, to item: InventoryItem, store: AppStore, excluding key: String? = nil) -> DeductLine {
        leavingReserved([moved(old, to: item, store: store)], store: store, excluding: key)[0]
    }

    private static func moved(_ old: DeductLine, to item: InventoryItem, store: AppStore) -> DeductLine {
        if let part = old.part { return moved(old, part: part, to: item, store: store) }
        let prep = PrepLine(id: old.id, name: item.name, item: item, options: old.options, uses: old.uses)
        var l = line(for: item, prep: prep, store: store)
        l.include = old.include || l.auto != nil
        if let was = store.item(old.itemID), Matcher.sameUnit(was.unit, item.unit) { l.shares = old.shares }
        return l
    }

    /// 分在几份库存上的一行换一份：只换这一行管的那份量；手动改过量的，按改过的量换
    private static func moved(_ old: DeductLine, part: DeductLine.Part, to item: InventoryItem, store: AppStore) -> DeductLine {
        var part = part
        if let now = old.amount, let auto = old.auto, abs(now - auto) > 0.0001, !old.shares.isEmpty, let was = store.item(old.itemID) {
            part = .init(shares: DeductLine.split(now, over: old.shares), unit: was.unit)
        }
        let uses = part.shares.map { s in
            PrepUse(recipeName: s.recipeName, ingredient: RecipeIngredient(name: old.name, amount: s.amount, unit: part.unit),
                    recipeID: s.recipeID, occurrence: s.occurrence)
        }
        var l = line(for: item, prep: PrepLine(id: old.id, name: item.name, item: item, options: old.options, uses: uses),
                     store: store, named: true)
        let total = part.shares.map(\.amount).reduce(0, +)
        if Matcher.sameUnit(part.unit, item.unit) {
            l.auto = min(total, item.quantity)   // 同单位：原样搬过去，不取整
            l.amount = l.auto
            l.shares = DeductLine.split(min(total, item.quantity), over: part.shares)
        } else if let auto = l.auto, total > 0 {
            // 换算得出来：每道菜按比例分
            l.shares = part.shares.map { var s = $0; s.amount *= auto / total; return s }
        }
        l.include = old.include || l.auto != nil
        l.uses = old.uses
        l.part = part
        return l
    }

    /// 「换一份」能选的：别的行正要扣的库存不列，否则同一份库存会占两行。设成不扣的那行不占
    static func choices(for line: DeductLine, in lines: [DeductLine]) -> [IngredientMatch] {
        let taken = Set(lines.filter { $0.id != line.id && $0.include }.map(\.itemID))
        return line.options.filter { $0.item.id == line.itemID || !taken.contains($0.item.id) }
    }

    /// 整页要扣的：同一份库存、同一道菜只留一条（服务器不收重复的），每份库存合起来不超过现有的
    static func deductions(from lines: [DeductLine], store: AppStore) -> [AppStore.Deduction] {
        var left: [UUID: Double] = [:]
        var out: [AppStore.Deduction] = []
        for d in lines.flatMap(\.deductions) {
            let have = left[d.itemID] ?? store.item(d.itemID)?.quantity ?? d.amount
            let take = min(d.amount, have)
            left[d.itemID] = have - take
            guard take > 0.0001 else { continue }
            if let i = out.firstIndex(where: { $0.itemID == d.itemID && $0.recipeID == d.recipeID && $0.occurrence == d.occurrence }) {
                out[i].amount += take
            } else {
                out.append(.init(itemID: d.itemID, amount: take, recipeID: d.recipeID, occurrence: d.occurrence))
            }
        }
        return out
    }

    /// 换一份库存（比如两盒鸡蛋选另一盒）时重新算。named：只有一道菜也写菜名（这份只是它用量的一部分）
    static func line(for item: InventoryItem, prep p: PrepLine, store: AppStore, named: Bool = false) -> DeductLine {
        let base = store.ingredientMatcher.canonical(item.name, spec: item.spec).base
        let real = p.uses.filter { !$0.isVague }
        let vagueOnly = real.isEmpty
        var sum = 0.0
        var exact = true
        var unknown = false
        var shares: [DeductLine.Share] = []
        func add(_ u: PrepUse, _ v: Double) {
            sum += v
            guard let rid = u.recipeID else { return }
            if let i = shares.firstIndex(where: { $0.recipeID == rid && $0.occurrence == u.occurrence }) { shares[i].amount += v }
            else { shares.append(.init(recipeID: rid, occurrence: u.occurrence, recipeName: u.recipeName, amount: v)) }
        }
        for u in real {
            if let v = Matcher.convert(u.amount ?? 0, from: u.unit, to: item.unit) { add(u, v) }
            else if let v = Matcher.viaPack(u.amount ?? 0, from: u.unit, spec: item.spec) { add(u, v); exact = false }
            else if let v = Matcher.estimate(base: base, amount: u.amount ?? 0, from: u.unit, to: item.unit) { add(u, v); exact = false }
            else { unknown = true }
        }
        if unknown || vagueOnly {
            // 算不出各要多少（适量、单位对不上）：量由用户选，算在用它的第一道菜上
            shares = (real.first ?? p.uses.first).flatMap { u in
                u.recipeID.map { [.init(recipeID: $0, occurrence: u.occurrence, recipeName: u.recipeName, amount: 0)] }
            } ?? []
        }
        var auto: Double? = nil
        var basis: String
        let useText = real.map { p.uses.count > 1 || named ? "\($0.recipeName) \($0.text)" : L("菜谱 \($0.text)") }.joined(separator: " + ")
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
            shares = DeductLine.split(auto ?? 0, over: shares)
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
                          amount: auto, include: !vagueOnly, vagueOnly: vagueOnly, shares: shares)
    }

    /// 正在做的菜已经确认、还没扣的量先留出来：默认量不超过剩下的，并写清为什么少了。
    /// 家人正在用的也留出来（#282），是谁在用由扣减页那一行显示。用户仍然可以往上加
    static func leavingReserved(_ lines: [DeductLine], store: AppStore, excluding key: String? = nil) -> [DeductLine] {
        let reserved = store.reservedForCooking(excluding: key)
        return lines.map { l in
            guard let it = store.item(l.itemID) else { return l }
            let held = reserved[l.itemID] ?? 0
            guard held > 0.0001 || !store.othersUsing(it).isEmpty else { return l }
            var l = l
            if held > 0.0001 { l.basis += L("；正在做的菜留了 \(qtyText(held, it.unit))") }
            let free = store.unusedQuantity(it, excluding: key)
            if let auto = l.auto, auto > free + 0.0001 {
                l.auto = free
                l.amount = free
                if free <= 0.0001 { l.include = false }
            }
            return l
        }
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

    /// 开始做一顿饭：存下每道菜确认的用量、开一个烹饪进度。不扣库存，菜也不标「做好了」——
    /// 每道菜做好时单独扣、单独标，或者最后点「完成这顿饭」一起收尾。中途退出 = 暂停，不算完成。
    func cookMeal(_ mealID: UUID, entryIDs: [UUID], deductions: [Deduction], addToShopping: [ShoppingItem]) {
        guard let meal = plannedMeal(mealID) else { return }
        let dishes = entryIDs.compactMap { id in meal.dishes.first { $0.id == id && $0.recipeID != nil } }
        let rids = dishes.compactMap(\.recipeID)
        for s in addToShopping { shopping.insert(s, at: 0) }
        let names = rids.compactMap { recipe($0)?.name }
        startCookSession(key: CookSession.key(meal: mealID), title: meal.slot.rawValue, meal: meal.slot, mealID: mealID,
                         recipeIDs: rids, entryIDs: dishes.map(\.id), deductions: deductions)
        log(L("开始做\(meal.slot.title)：\(names.joined(separator: listSep))"), symbol: "flame")
    }

    func applyDeductions(_ deductions: [Deduction]) {
        for d in deductions {
            if let i = itemIndex(d.itemID) {
                items[i].quantity = max(0, items[i].quantity - d.amount)
                items[i].updatedBy = meID
                items[i].updatedAt = .now
            }
        }
    }
}
