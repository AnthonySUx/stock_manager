import SwiftUI

// MARK: - 一顿饭：备菜清单 → 确认用量 → 逐道做，做好一道扣一道

struct MealCookView: View {
    enum Stage { case prep, deduct, cooking }

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let mealID: UUID

    @State private var stage: Stage = .prep
    @State private var entries: [MenuEntry] = []
    @State private var prep: [PrepLine] = []
    @State private var lines: [DeductLine] = []
    @State private var taken: Set<String> = []
    @State private var carted: Set<String> = []
    @State private var built = false
    /// 连服务器时的核对：进行中 / 失败原因 / 服务器不核对的那几样
    @State private var checking = false
    @State private var checkError: String?
    @State private var unchecked: [String] = []
    @State private var confirmFinish = false

    private var recipes: [Recipe] { entries.compactMap { $0.recipeID.flatMap { store.recipe($0) } } }
    private var key: String { CookSession.key(meal: mealID) }
    private var planned: PlannedMeal? { store.plannedMeal(mealID) }
    private var meal: MealSlot { planned?.slot ?? store.cookSession(key)?.meal ?? .dinner }
    /// 「午餐」；不是今天的饭带上日子：「明天晚餐」
    private var mealTitle: String {
        guard let planned, !Calendar.current.isDateInToday(planned.day) else { return meal.title }
        return store.mealLabel(planned.day, meal)
    }

    var body: some View {
        NavigationStack {
            Group {
                switch stage {
                case .prep: prepStage
                case .deduct: deductStage
                case .cooking: CookStepsView(recipes: recipes, sessionKey: key) { confirmFinish = true }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if stage == .cooking {
                    // 中断和完成分开：左边「先停下」= 暂停；右边「完成这顿饭」= 收尾
                    ToolbarItem(placement: .topBarLeading) {
                        Button { pause() } label: { Text("先停下") }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成这顿饭") { confirmFinish = true }.fontWeight(.semibold)
                    }
                } else {
                    ToolbarItem(placement: .topBarTrailing) { Button("取消") { dismiss() } }
                }
                if stage == .deduct {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { withAnimation(Motion.smooth) { stage = .prep } } label: { Image(systemName: "chevron.left") }
                            .accessibilityLabel("回到备菜清单")
                    }
                }
            }
        }
        .interactiveDismissDisabled(stage == .cooking)
        .onAppear(perform: build)
        .confirmationDialog(finishTitle, isPresented: $confirmFinish, titleVisibility: .visible) {
            Button("完成这顿饭") {
                store.commit("完成这顿饭", toast: L("\(mealTitle)做完了")) { store.finishCook(key) }
                dismiss()
            }
            Button("还没，接着做", role: .cancel) {}
        } message: { Text(finishMessage) }
    }

    private var finishTitle: String { L("\(mealTitle)做完了？") }
    private var finishMessage: String {
        let s = store.cookSession(key)
        let left = s.map { $0.portions.count - $0.doneCount } ?? 0
        let toDeduct = s?.portions.contains { !$0.pendingAmounts.isEmpty } ?? false
        let timers = store.cookTimers(in: key).count
        let timerNote = timers > 0 ? L("还在跑的 \(timers) 个计时会一起取消。") : ""
        return (left > 0 ? (toDeduct ? L("还有 \(left) 道没标做好，确认后也一起算做好、扣掉用的食材，这一餐结束。") : L("还有 \(left) 道没标做好，确认后也一起算做好，这一餐结束。")) : L("确认后这一餐结束，首页不再显示它。")) + timerNote
    }

    /// 暂停：保留进度，首页「接着做」里可以回来
    private func pause() {
        dismiss()
        store.showToast(L("已暂停，首页「接着做」里可以继续"), symbol: "pause.circle")
    }

    private func build() {
        guard !built else { return }
        built = true
        // 做到一半回来：直接回到烹饪，用当时那几道菜
        if let s = store.cookSession(key) {
            entries = s.entryIDs.compactMap { id in id.flatMap { store.dish($0) } }
            stage = .cooking
            return
        }
        entries = planned?.cookableDishes ?? []
        if store.isServerMode {
            Task { await check() }
            return
        }
        prep = CookPlanner.prep(recipes, store: store)
        lines = CookPlanner.leavingReserved(CookPlanner.deductions(prep, store: store), store: store)
        if store.demoMealStage == 1 { stage = .deduct; store.demoMealStage = 0 }
        if store.demoMealStage == 2 {
            store.startCookSession(key: key, title: meal.rawValue, meal: meal, mealID: mealID, recipeIDs: entries.compactMap(\.recipeID), entryIDs: entries.map(\.id))
            stage = .cooking; store.demoMealStage = 0
        }
    }

    /// 服务器合起来核对（#113）。失败就停在错误页，不用本机算的结果
    private func check() async {
        checking = true
        checkError = nil
        defer { checking = false }
        do {
            let result = try await store.checkMeal(recipes)
            prep = result.lines
            unchecked = result.unchecked
            // 扣多少照服务器给每道菜分好的量（allocations），提交时按道菜分开发
            lines = CookPlanner.leavingReserved(CookPlanner.deductions(result, store: store), store: store)
        } catch is CancellationError {
            // 空间或账号已切换，丢弃这次核对。
        } catch {
            checkError = error.localizedDescription
        }
    }

    // MARK: 备菜清单

    @ViewBuilder private var prepStage: some View {
        if let checkError {
            EmptyStateView(art: .offline, title: L("没能核对食材"), message: checkError, actionTitle: L("重试")) {
                Task { await check() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Tone.paper)
            .navigationTitle("")
        } else if checking {
            VStack(spacing: Space.s) {
                ProgressView()
                Text("正在核对家里的食材").font(.subheadline).foregroundStyle(Tone.inkSoft)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Tone.paper)
            .navigationTitle("")
        } else {
            prepList
        }
    }

    /// 这道菜缺的（家里没有的、不够的），还没进购物清单
    private func missingLines(for r: Recipe) -> [PrepLine] {
        prep.filter { p in
            p.uses.contains { $0.recipeID == r.id && !$0.optional }
                && ((p.isMissing && !p.optionalOnly) || p.shortage != nil)
                && !carted.contains(p.id) && store.pendingShopping(named: p.matchName) == nil
        }
    }

    private var prepList: some View {
        let have = prep.filter { !$0.isMissing }
        let missing = prep.filter { $0.isMissing && !$0.optionalOnly }
        let optionalMissing = prep.filter { $0.isMissing && $0.optionalOnly }
        let short = have.filter { $0.shortage != nil }
        let groups = Dictionary(grouping: have) { $0.location.isEmpty ? L("未填位置") : $0.location }
        let order = (store.locations + [L("未填位置")]).filter { groups[$0] != nil }
        let toBuy = missing.filter { !carted.contains($0.id) && store.pendingShopping(named: $0.matchName) == nil }
            + short.filter { !carted.contains($0.id) && store.pendingShopping(named: $0.matchName) == nil }

        return ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                MealHeader(mealTitle: mealTitle, recipes: recipes, title: L("备菜清单"),
                           missing: { missingLines(for: $0).count }, addMissing: { addAll(missingLines(for: $0)) })

                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(taken.count)").font(.data(.title2)).foregroundStyle(Tone.ink)
                            .contentTransition(.numericText(value: Double(taken.count)))
                        Text("/ \(have.count) 样拿齐").font(.subheadline.weight(.medium)).foregroundStyle(Tone.inkSoft)
                        Spacer()
                    }
                    SegmentBar(total: max(have.count, 1), filled: taken.count, tone: Tone.accent2, height: 6, spacing: 3)
                }

                ForEach(order, id: \.self) { loc in
                    VStack(alignment: .leading, spacing: Space.s) {
                        HStack(spacing: 6) {
                            Image(systemName: "mappin").font(.caption.weight(.bold)).foregroundStyle(Tone.accent)
                            Text(loc).font(.title(.headline)).foregroundStyle(Tone.ink)
                        }
                        Card(padding: 0) {
                            VStack(spacing: 0) {
                                let rows = groups[loc] ?? []
                                ForEach(Array(rows.enumerated()), id: \.element.id) { idx, p in
                                    PrepRow(line: p, taken: taken.contains(p.id)) {
                                        withAnimation(Motion.snappy) {
                                            if taken.contains(p.id) { taken.remove(p.id) } else { taken.insert(p.id) }
                                        }
                                        UISelectionFeedbackGenerator().selectionChanged()
                                    }
                                    if idx < rows.count - 1 { RowDivider(inset: 56) }
                                }
                            }
                        }
                    }
                }

                if !missing.isEmpty || !optionalMissing.isEmpty {
                    VStack(alignment: .leading, spacing: Space.s) {
                        HStack {
                            Text("家里没有").font(.title(.headline)).foregroundStyle(Tone.restock)
                            Spacer()
                            if !toBuy.isEmpty {
                                Button { addAll(toBuy) } label: {
                                    HStack(spacing: 4) { Image(systemName: "cart.badge.plus"); Text("缺的都加入清单") }.fixedSize()
                                }
                                .buttonStyle(SmallPillButtonStyle(tone: Tone.restock))
                            }
                        }
                        Card(padding: 0) {
                            VStack(spacing: 0) {
                                let rows = missing + optionalMissing
                                ForEach(Array(rows.enumerated()), id: \.element.id) { idx, p in
                                    MissingRow(line: p, added: carted.contains(p.id) || store.pendingShopping(named: p.matchName) != nil) { addAll([p]) }
                                    if idx < rows.count - 1 { RowDivider(inset: Space.m) }
                                }
                            }
                        }
                    }
                }

                if !unchecked.isEmpty {
                    Text("调料、可选和常备的不核对：\(unchecked.joined(separator: listSep))")
                        .font(.caption).foregroundStyle(Tone.inkFaint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Space.page)
            .padding(.bottom, 96)
            .readableWidth()
        }
        .background(Tone.paper)
        .safeAreaInset(edge: .bottom) {
            BottomBar {
                Button {
                    withAnimation(Motion.smooth) { stage = .deduct }
                } label: { Text(taken.count == have.count ? L("材料拿齐了，确认扣减") : L("下一步：确认扣减")) }
                    .buttonStyle(PrimaryButtonStyle())
            }
        }
        // 餐次和道数已经在页内眉题里，导航栏不再重复
        .navigationTitle("")
    }

    private func addAll(_ list: [PrepLine]) {
        var new: [ShoppingItem] = []
        for p in list where store.pendingShopping(named: p.matchName) == nil {
            guard !new.contains(where: { store.ingredientMatcher.sameIngredient($0.matchName, p.matchName) }) else { continue }
            let dish = p.uses.first?.recipeName ?? ""
            if let item = p.item, let s = p.shortage {
                new.append(ShoppingItem(name: p.name, quantity: Matcher.roundFor(unit: item.unit, s), unit: item.unit,
                                        source: .recipeGap(dish), addedBy: store.meID, linkedItemID: item.id, sourceName: p.sourceName, unitSource: .stored).forTodayMeal())
            } else {
                let q = p.buyQty
                new.append(ShoppingItem(name: p.name, quantity: q.qty, unit: q.unit, source: .recipeGap(dish),
                                        addedBy: store.meID, sourceName: p.sourceName, unitSource: q.unitSource).forTodayMeal())
            }
        }
        guard !new.isEmpty else { return }
        if store.commit("加入购物清单", toast: L("\(new.count) 样进了购物清单"), {
            for s in new { store.shopping.insert(s, at: 0) }
            store.log(L("把 \(new.map(\.name).joined(separator: listSep)) 加入了购物清单"), symbol: "cart.badge.plus")
        }) {
            withAnimation(Motion.snappy) { for p in list { carted.insert(p.id) } }
        }
    }

    // MARK: 确认用量

    private var deductStage: some View {
        DeductionPage(eyebrow: L("\(mealTitle) · \(recipes.count) 道菜"), lines: $lines,
                      confirmTitle: L("确认用量，开始做")) { deductions in
            let ok = store.commit("开始做饭", toast: deductions.isEmpty ? nil : L("用量记下了，做好一道扣一道")) {
                store.cookMeal(mealID, entryIDs: entries.map(\.id), deductions: deductions, addToShopping: [])
            }
            if ok { withAnimation(Motion.smooth) { stage = .cooking } }
        } skip: {
            store.cookMeal(mealID, entryIDs: entries.map(\.id), deductions: [], addToShopping: [])
            withAnimation(Motion.smooth) { stage = .cooking }
        }
        .navigationTitle("扣减确认")
    }
}

// MARK: - 顶部：餐次 + 几道菜

struct MealHeader: View {
    let mealTitle: String
    let recipes: [Recipe]
    let title: String
    /// 每道菜缺几样还没进清单；点一下把这道菜缺的加入购物清单（#113）
    var missing: ((Recipe) -> Int)? = nil
    var addMissing: ((Recipe) -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(mealTitle) · \(recipes.count) 道菜").eyebrow()
                Text(title).font(.display(.largeTitle)).foregroundStyle(Tone.ink)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Space.s) {
                    ForEach(recipes) { r in
                        VStack(alignment: .leading, spacing: 6) {
                            DishThumb(recipe: r, width: 92)
                            Text(r.name).font(.caption.weight(.semibold)).foregroundStyle(Tone.ink).lineLimit(1).frame(width: 92, alignment: .leading)
                            if let n = missing?(r), n > 0, let addMissing {
                                Button { addMissing(r) } label: {
                                    HStack(spacing: 3) { Image(systemName: "cart.badge.plus"); Text("缺 \(n) 样") }.fixedSize()
                                }
                                .buttonStyle(SmallPillButtonStyle(tone: Tone.restock))
                                .accessibilityLabel(L("把「\(r.name)」缺的 \(n) 样加入购物清单"))
                            }
                        }
                    }
                }
            }
            .scrollClipDisabled()
        }
    }
}

private struct PrepRow: View {
    @Environment(AppStore.self) private var store
    let line: PrepLine
    let taken: Bool
    let toggle: () -> Void
    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .top, spacing: Space.s) {
                Image(systemName: taken ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(taken ? AnyShapeStyle(Tone.accent2) : AnyShapeStyle(Tone.inkFaint))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(line.name).font(.body.weight(.semibold)).foregroundStyle(taken ? Tone.inkSoft : Tone.ink)
                            .strikethrough(taken, color: Tone.inkFaint)
                        Spacer(minLength: 4)
                        Text(line.totalText).font(.data(.headline)).foregroundStyle(taken ? Tone.inkFaint : Tone.ink)
                    }
                    if line.uses.count > 1 {
                        Text(line.uses.map { "\($0.recipeName) \($0.text)" }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(Tone.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let u = line.uses.first {
                        Text(u.recipeName).font(.caption).foregroundStyle(Tone.inkSoft)
                    }
                    ForEach([line.item].compactMap { $0 } + line.otherBatches) { item in
                        if let using = store.usingText(item) {
                            InUseLabel(text: using).font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(Tone.inkSoft)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let used = line.inUseText {
                        InUseLabel(text: L("另有 \(used)，正在做的菜用着")).font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(Tone.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 6) {
                        if let home = line.homeText {
                            Text(home).font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(Tone.inkFaint)
                        }
                        if let s = line.shortage, let item = line.item {
                            StatusBadge(text: L("差 \(qtyText(Matcher.roundFor(unit: item.unit, s), item.unit))"), tone: Tone.restock)
                        }
                        if let item = line.item, store.isExpiringSoon(item), let l = store.expiryLabel(item) {
                            StatusBadge(text: l, tone: store.expiryTone(item))
                        }
                    }
                }
            }
            .padding(.horizontal, Space.m).padding(.vertical, Space.s)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(taken ? .isSelected : [])
    }
}

private struct MissingRow: View {
    let line: PrepLine
    let added: Bool
    let add: () -> Void
    var body: some View {
        HStack(spacing: Space.s) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(line.name).font(.body.weight(.semibold)).foregroundStyle(Tone.ink)
                    if line.optionalOnly { Text("可选").font(.caption2.weight(.semibold)).foregroundStyle(Tone.inkFaint) }
                }
                Text(line.uses.map { "\($0.recipeName) \($0.text)" }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(Tone.inkSoft)
                if let used = line.inUseText {
                    InUseLabel(text: L("家里有 \(used)，正在做的菜用着"))
                        .font(.caption.weight(.medium)).foregroundStyle(Tone.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            Button(action: add) {
                Image(systemName: added ? "checkmark" : "cart.badge.plus")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(SmallPillButtonStyle(tone: added ? Tone.inkFaint : Tone.restock))
            .disabled(added)
            .accessibilityLabel(added ? L("已在购物清单") : L("把\(line.name)加入购物清单"))
        }
        .padding(.horizontal, Space.m).padding(.vertical, Space.s)
    }
}

// MARK: - 扣减确认页（单道菜 / 一顿饭共用）

struct DeductionPage<Extra: View>: View {
    @Environment(AppStore.self) private var store
    let eyebrow: String
    @Binding var lines: [DeductLine]
    var confirmTitle: String = L("确认扣库存")
    var skipTitle: String = L("不扣库存，只看步骤")
    /// 能不能写做饭笔记：没做成、只扣库存时没有做饭记录可放
    var takesNote = true
    /// 正在收尾的那次做饭：它自己留的量不算别人在用
    var cookKey: String? = nil
    let confirm: ([AppStore.Deduction]) -> Void
    let skip: () -> Void
    @ViewBuilder var extra: Extra
    /// 连服务器时：这次做饭的笔记，随做饭记录一起存到服务器
    @State private var note = ""

    init(eyebrow: String, lines: Binding<[DeductLine]>, confirmTitle: String = L("确认扣库存"),
         skipTitle: String = L("不扣库存，只看步骤"), takesNote: Bool = true, cookKey: String? = nil,
         confirm: @escaping ([AppStore.Deduction]) -> Void, skip: @escaping () -> Void,
         @ViewBuilder extra: () -> Extra = { EmptyView() }) {
        self.eyebrow = eyebrow; self._lines = lines; self.confirmTitle = confirmTitle
        self.skipTitle = skipTitle; self.takesNote = takesNote; self.cookKey = cookKey
        self.confirm = confirm; self.skip = skip; self.extra = extra()
    }

    var body: some View {
        let pending = lines.filter(\.needsChoice).count
        // 标题数字 = 页面上列出的行数；待选量由底部按钮提醒
        let counted = lines.count
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(eyebrow).eyebrow()
                    let countText = Text("\(counted)")
                        .font(.data(.largeTitle, weight: .heavy)).foregroundColor(Tone.accent)
                    Text("核对 \(countText) 样库存")
                        .font(.display(.largeTitle))
                        .foregroundStyle(Tone.ink)
                        .contentTransition(.numericText(value: Double(counted)))
                }
                Card(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.element.id) { idx, _ in
                            DeductRow(line: $lines[idx], choices: CookPlanner.choices(for: lines[idx], in: lines), cookKey: cookKey)
                            if idx < lines.count - 1 { RowDivider(inset: 56) }
                        }
                    }
                }
                extra
                if store.isServerMode && takesNote {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text("做饭笔记（可选）").font(.headline).foregroundStyle(Tone.ink)
                        TextField("比如：少放了糖，下次火再小一点", text: $note, axis: .vertical)
                            .lineLimit(2...4)
                            .padding(12)
                            .background(Tone.wash, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        Text("会记在这次做饭里，全家都能看到。不扣库存时不存笔记。")
                            .font(.caption).foregroundStyle(Tone.inkFaint)
                    }
                }
            }
            .padding(Space.page)
            .padding(.bottom, 120)
            .readableWidth()
            .animation(Motion.snappy, value: lines.map { "\($0.include)\($0.amount ?? -1)\($0.itemID)" })
        }
        .background(Tone.paper)
        .safeAreaInset(edge: .bottom) {
            BottomBar {
                VStack(spacing: Space.xs) {
                    Button {
                        let ds = CookPlanner.deductions(from: lines, store: store)
                        if takesNote { store.cookNote = note.trimmingCharacters(in: .whitespacesAndNewlines) }
                        confirm(ds)
                    } label: { Text(pending > 0 ? L("还有 \(pending) 样要选量") : confirmTitle) }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(pending > 0)
                    Button(skipTitle, action: skip)
                        .font(.footnote.weight(.medium)).foregroundStyle(Tone.inkSoft)
                }
            }
        }
    }
}

struct DeductRow: View {
    @Environment(AppStore.self) private var store
    @Binding var line: DeductLine
    let choices: [IngredientMatch]
    var cookKey: String? = nil
    @State private var switching = false

    /// 行内步进：0 = 不扣这一项
    private var amount: Binding<Double?> {
        Binding(get: { line.include ? line.amount : 0 },
                set: { v in
                    if let v, v > 0.0001 { line.amount = v; line.include = true }
                    else { line.include = false }
                })
    }

    var body: some View {
        let item = store.item(line.itemID)
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .top, spacing: Space.s) {
                Button {
                    line.include.toggle()
                    if line.include && line.amount == nil { line.amount = line.auto }
                } label: {
                    Image(systemName: line.include ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(line.include ? AnyShapeStyle(.tint) : AnyShapeStyle(Tone.inkFaint))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(line.include ? L("扣这一项") : L("不扣这一项"))

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: Space.xs) {
                        Text(line.name).font(.body.weight(.semibold)).foregroundStyle(line.include ? Tone.ink : Tone.inkSoft)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if line.needsChoice {
                            Text("选量").font(.subheadline.weight(.semibold)).foregroundStyle(Tone.soon)
                        } else if let item {
                            QtyStepper(value: amount, unit: item.unit, context: .use, min: 0, max: item.quantity,
                                       zeroLabel: L("不扣"), title: L("扣多少\(line.name)"))
                        }
                    }
                    Text(line.basis).font(.caption)
                        .foregroundStyle(line.needsChoice ? Tone.soon : Tone.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                    if let item { InUseNote(item: item, amount: line.include ? line.amount ?? 0 : 0, cookKey: cookKey) }
                    HStack(spacing: 6) {
                        if let item {
                            Text(line.include && line.amount != nil ? L("扣完剩 \(qtyText(max(0, item.quantity - (line.amount ?? 0)), item.unit))") : L("现有 \(qtyText(item.quantity, item.unit))"))
                                .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(Tone.inkFaint)
                                .contentTransition(.numericText())
                        }
                        Spacer(minLength: 0)
                        if choices.count > 1 {
                            Button(switching ? L("收起") : L("换一份")) { withAnimation(Motion.snappy) { switching.toggle() } }
                                .font(.caption.weight(.semibold)).foregroundStyle(Tone.inkSoft).buttonStyle(.plain)
                        }
                    }
                    if line.needsChoice { candidates.transition(.opacity) }
                    if switching { itemChoices.transition(.opacity.combined(with: .move(edge: .top))) }
                }
            }
        }
        .padding(.horizontal, Space.m).padding(.vertical, Space.s)
    }

    /// 单位对不上时：先点一个候选量，之后同样用加减号微调
    private var candidates: some View {
        FlowLayout(spacing: Space.xs) {
            ForEach(line.candidates) { c in
                SelectChip(text: c.label, selected: false) {
                    withAnimation(Motion.snappy) { line.include = true; line.amount = c.amount }
                }
            }
        }
    }

    private var itemChoices: some View {
        FlowLayout(spacing: Space.xs) {
            ForEach(choices, id: \.item.id) { m in
                SelectChip(text: "\(m.item.name) \(qtyText(m.item.quantity, m.item.unit))", selected: m.item.id == line.itemID) {
                    line = CookPlanner.switched(line, to: m.item, store: store, excluding: cookKey)
                }
            }
        }
    }
}

/// 图标 + 一句话。不用 Label：放在列表里时系统会拉开图标和文字，分隔线也跟着缩进
struct InUseLabel: View {
    let text: String
    var symbol = "flame"
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: symbol).imageScale(.small).accessibilityHidden(true)
            Text(text)
        }
    }
}

/// 谁正在用这份库存（#282）。要用的量动到了别人那份时，多提醒一句，不拦
struct InUseNote: View {
    @Environment(AppStore.self) private var store
    let item: InventoryItem
    let amount: Double
    var cookKey: String? = nil
    var body: some View {
        let using = store.othersUsingText(item)
        let warning = store.useWarning(item, amount: amount, excluding: cookKey)
        if using != nil || warning != nil {
            VStack(alignment: .leading, spacing: 2) {
                if let using { InUseLabel(text: using).foregroundStyle(Tone.inkSoft) }
                if let warning { InUseLabel(text: warning, symbol: "exclamationmark.circle").foregroundStyle(Tone.soon) }
            }
            .font(.caption.weight(.medium)).monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 底部固定操作区：材质底 + 一条细线
struct BottomBar<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(.horizontal, Space.page)
            .padding(.top, Space.s)
            .padding(.bottom, Space.xs)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .background(.bar)
    }
}

// MARK: - 跟着步骤做（一道或几道）

struct CookStepsView: View {
    @Environment(AppStore.self) private var store
    /// 开始时的菜；有进度后以进度里的为准（做着做着可以再加一道）
    let recipes: [Recipe]
    /// 对应 store.cookSessions 里的进度；进度随翻页存下来，退出再进回到原处
    let sessionKey: String
    /// 「完成这顿饭 / 完成」：明确收尾
    let finish: () -> Void
    @State private var dish = 0
    @State private var step = 0
    @State private var loaded = false
    @State private var showIngredients = false
    @State private var addingDish = false

    private var session: CookSession? { store.cookSession(sessionKey) }
    private var dishes: [SessionDish] {
        let fromSession = store.sessionDishes(sessionKey)
        return fromSession.isEmpty ? recipes.map { SessionDish(id: $0.id, recipe: $0) } : fromSession
    }
    private func portion(_ d: SessionDish) -> CookPortion? { session?.portions.first { $0.id == d.id } }
    private func isDone(_ d: SessionDish) -> Bool { portion(d)?.done == true }

    var body: some View {
        let dishes = dishes
        if dishes.isEmpty {
            ContentUnavailableView("这次做饭的菜找不到了", systemImage: "fork.knife", description: Text("可能已经被删掉了。点「完成」结束这次做饭。"))
        } else {
            steps(dishes)
        }
    }

    private func steps(_ dishes: [SessionDish]) -> some View {
        let d = dishes[min(dish, dishes.count - 1)]
        let r = d.recipe
        return VStack(spacing: 0) {
            if dishes.count > 1 {
                CapsuleSegment(selection: Binding(get: { min(dish, dishes.count - 1) }, set: { dish = $0; step = 0 }),
                               options: Array(dishes.indices)) { (isDone(dishes[$0]) ? "✓ " : "") + dishes[$0].recipe.name }
                    .padding(.horizontal, Space.page).padding(.vertical, Space.xs)
            }
            CookTimerBar(sessionKey: sessionKey) { t in jump(to: t) }
            // 步骤进度：和备菜「拿齐」同一种分段格，翻页时一格一格亮起来
            SegmentBar(total: max(r.steps.count, 1), filled: isDone(d) ? r.steps.count : min(step + 1, r.steps.count), tone: isDone(d) ? Tone.fresh : Tone.accent, height: 5, spacing: 4)
                .id("bar\(d.id)")
                .padding(.horizontal, Space.page).padding(.top, Space.s)
            toolsRow(d)
            if r.steps.isEmpty {
                VStack(spacing: Space.s) {
                    Spacer()
                    ProgressView()
                    Text("正在取这道菜的步骤…").font(.subheadline).foregroundStyle(Tone.inkSoft)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                TabView(selection: $step) {
                    ForEach(Array(r.steps.enumerated()), id: \.element.id) { idx, s in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 18) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(String(format: "%02d", idx + 1)).font(.data(.largeTitle, weight: .heavy)).foregroundStyle(Tone.accent)
                                    Text("/ \(r.steps.count)").font(.data(.headline)).foregroundStyle(Tone.inkFaint)
                                    Spacer()
                                    if isDone(d) { StatusBadge(text: L("这道做好了"), tone: Tone.fresh, symbol: "checkmark") }
                                }
                                Text(s.text).font(.system(.title, weight: .medium)).foregroundStyle(Tone.ink)
                                    .lineSpacing(6)
                                    .fixedSize(horizontal: false, vertical: true)
                                StepTimerButtons(sessionKey: sessionKey, recipe: r, stepIndex: idx)
                                // 接下来做什么：弱化预告，让人心里有数
                                if idx + 1 < r.steps.count {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Rectangle().fill(Tone.hairline).frame(width: 40, height: 1.5)
                                        Text("接下来").eyebrow(Tone.inkFaint)
                                        Text(r.steps[idx + 1].text).font(.body).foregroundStyle(Tone.inkFaint)
                                            .lineLimit(3)
                                    }
                                    .padding(.top, Space.l)
                                }
                            }
                            .padding(24)
                            .frame(maxWidth: 640, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .tag(idx)
                    }
                }
                .id(d.id)
                .tabViewStyle(.page(indexDisplayMode: .never))
                .transition(.opacity)
            }
            bottomBar(d, dishes: dishes)
        }
        .background(Tone.paper)
        .navigationTitle(dishes.count > 1 ? L("开始做") : r.name)
        .onAppear {
            // 做饭时屏幕不灭
            UIApplication.shared.isIdleTimerDisabled = true
            guard !loaded else { return }
            loaded = true
            if let s = session {
                // 进度里记的是第几份；菜谱找不到的那几份这里没有，按份对上
                let id = s.portions.indices.contains(s.dish) ? s.portions[s.dish].id : nil
                if let i = dishes.firstIndex(where: { $0.id == id }) { dish = i; step = s.step }
            }
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        // 重开 App 接回来的进度：菜谱详情可能还没取，先补齐步骤
        .task(id: dishes.map(\.id)) {
            for d in dishes where d.recipe.steps.isEmpty { await store.loadRecipeDetail(d.recipe.id) }
        }
        .onChange(of: dish) { _, i in saveProgress(i, step) }
        .onChange(of: step) { _, st in saveProgress(dish, st) }
        .sheet(isPresented: $showIngredients) { CookIngredientsSheet(sessionKey: sessionKey, dish: d) }
        .sheet(isPresented: $addingDish) {
            AddDishToCookSheet(sessionKey: sessionKey) { id in
                if let i = store.sessionDishes(sessionKey).firstIndex(where: { $0.recipe.id == id }) {
                    withAnimation(Motion.smooth) { dish = i; step = 0 }
                }
            }
        }
    }

    private func saveProgress(_ dish: Int, _ step: Int) {
        let shown = dishes
        guard shown.indices.contains(dish), let i = session?.portions.firstIndex(where: { $0.id == shown[dish].id }) else { return }
        store.saveCookProgress(sessionKey, dish: i, step: step)
    }

    /// 食材清单 + 加一道菜
    private func toolsRow(_ d: SessionDish) -> some View {
        let r = d.recipe
        let checked = portion(d)?.checked.count ?? 0
        return HStack(spacing: Space.xs) {
            if !r.ingredients.isEmpty {
                Button { showIngredients = true } label: {
                    Label("食材 \(checked)/\(r.ingredients.count)", systemImage: "checklist")
                }
                .buttonStyle(SmallPillButtonStyle(tone: Tone.inkSoft))
            }
            Spacer()
            if session != nil {
                Button { addingDish = true } label: { Label("加一道菜", systemImage: "plus") }
                    .buttonStyle(SmallPillButtonStyle(tone: Tone.inkSoft))
            }
        }
        .padding(.horizontal, Space.page).padding(.top, Space.s)
    }

    /// 点计时条：回到那道菜的那一步
    private func jump(to t: CookTimer) {
        guard let i = dishes.firstIndex(where: { $0.recipe.id == t.recipeID }) else { return }
        withAnimation(Motion.smooth) {
            if dish != i { dish = i }
            step = t.step
        }
        // 换菜时分段控件会把步骤归零：下一轮再设一次
        DispatchQueue.main.async { step = t.step }
    }

    @ViewBuilder
    private func bottomBar(_ d: SessionDish, dishes: [SessionDish]) -> some View {
        let r = d.recipe
        let allDone = session?.allDone ?? false
        VStack(spacing: Space.xs) {
            HStack(spacing: 12) {
                if step > 0 && !(allDone) {
                    Button("上一步") { withAnimation(Motion.smooth) { step -= 1 } }.buttonStyle(SoftButtonStyle(fullWidth: true))
                }
                if allDone {
                    // 全部做好：唯一的主动作就是收尾
                    Button { finish() } label: { Label(dishes.count > 1 ? L("完成这顿饭") : L("完成"), systemImage: "checkmark.circle.fill") }
                        .buttonStyle(PrimaryButtonStyle())
                } else if step < r.steps.count - 1 && !isDone(d) {
                    Button("下一步") { withAnimation(Motion.smooth) { step += 1 } }.buttonStyle(PrimaryButtonStyle())
                } else if !isDone(d) {
                    Button { markDone(d) } label: { Label("这道做好了", systemImage: "checkmark") }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(r.steps.isEmpty)
                } else if let next = nextUndone(dishes) {
                    Button("做下一道：\(dishes[next].recipe.name)") { withAnimation(Motion.smooth) { dish = next; step = 0 } }
                        .buttonStyle(PrimaryButtonStyle())
                }
            }
        }
        .padding(16)
    }

    private func nextUndone(_ dishes: [SessionDish]) -> Int? {
        let cur = min(dish, dishes.count - 1)
        let order = Array(dishes.indices[(cur + 1)...]) + Array(dishes.indices[..<cur])
        return order.first { !isDone(dishes[$0]) }
    }

    private func markDone(_ d: SessionDish) {
        let dishes = dishes, name = d.recipe.name
        let used = portion(d)?.pendingAmounts.compactMap(store.inCurrentUnit).count ?? 0
        let toast = used > 0 ? L("「\(name)」做好了，已扣减 \(used) 项家庭库存") : dishes.count > 1 ? L("「\(name)」做好了") : nil
        store.commit("这道做好了", toast: toast) { store.markDishDone(sessionKey, portionID: d.id) }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        if let next = nextUndone(dishes) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { withAnimation(Motion.smooth) { dish = next; step = 0 } }
        }
    }
}

// MARK: - 放弃做饭、食材用掉了：核对扣多少

/// 预填确认过的用量，可以改。只扣库存，不算做过；取消就当没点放弃
struct CookLeftoversView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let sessionKey: String
    @State private var lines: [DeductLine] = []
    @State private var built = false

    var body: some View {
        NavigationStack {
            DeductionPage(eyebrow: L("没做完 · 用掉的食材"), lines: $lines, confirmTitle: L("确认扣库存"),
                          skipTitle: L("没用，不扣"), takesNote: false, cookKey: sessionKey) { ds in
                if store.abandonCook(sessionKey, using: ds) { dismiss() }
            } skip: {
                store.abandonCook(sessionKey)
                dismiss()
            }
            .navigationTitle("扣减确认")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .onAppear {
            guard !built else { return }
            built = true
            lines = store.abandonedLines(sessionKey)
        }
    }
}
