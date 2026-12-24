import SwiftUI

// MARK: - 计时条：做饭页顶上，列出所有在跑的计时

/// 每个做饭页都有。点一行回到那道菜的那一步（同一次做饭里的）
struct CookTimerBar: View {
    @Environment(AppStore.self) private var store
    let sessionKey: String
    let jump: (CookTimer) -> Void

    var body: some View {
        let timers = store.cookTimers.sorted { a, b in
            if a.finished != b.finished { return a.finished }
            return a.remaining() < b.remaining()
        }
        if !timers.isEmpty {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                VStack(spacing: 6) {
                    ForEach(timers) { t in row(t, now: ctx.date) }
                }
            }
            .padding(.horizontal, Space.page).padding(.vertical, Space.xs)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("计时")
        }
    }

    private func row(_ t: CookTimer, now: Date) -> some View {
        let left = t.remaining(at: now)
        let tone: Color = t.finished ? Tone.restock : (t.isPaused ? Tone.inkSoft : Tone.accent)
        let here = t.sessionKey == sessionKey
        return HStack(spacing: Space.s) {
            Button { if here { jump(t) } } label: {
                HStack(spacing: Space.xs) {
                    Image(systemName: t.finished ? "bell.and.waves.left.and.right.fill" : (t.isPaused ? "pause.circle" : "timer"))
                        .foregroundStyle(tone)
                        .symbolEffect(.pulse, isActive: t.finished)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.dishName).font(.caption.weight(.semibold)).foregroundStyle(Tone.ink).lineLimit(1)
                        Text(t.label).font(.caption2).foregroundStyle(Tone.inkSoft).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(t.finished ? L("时间到") : CookTimer.clock(left))
                        .font(.data(.headline)).monospacedDigit().foregroundStyle(tone)
                        .contentTransition(.numericText(countsDown: true))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(t.title)，\(t.finished ? "时间到" : (t.isPaused ? "已暂停，" : "还剩") + CookTimer.clock(left))")
            .accessibilityHint(here ? L("回到这一步") : "")

            if t.finished {
                Button("+1 分钟") { store.extendCookTimer(t.id) }
                    .buttonStyle(SmallPillButtonStyle(tone: Tone.inkSoft))
                Button("知道了") { withAnimation(Motion.snappy) { store.cancelCookTimer(t.id) } }
                    .buttonStyle(SmallPillButtonStyle(tone: Tone.restock))
            } else {
                Menu {
                    if t.isPaused {
                        Button { store.resumeCookTimer(t.id) } label: { Label("继续", systemImage: "play") }
                    } else {
                        Button { store.pauseCookTimer(t.id) } label: { Label("暂停", systemImage: "pause") }
                    }
                    Button { store.extendCookTimer(t.id) } label: { Label("加 1 分钟", systemImage: "plus") }
                    Button(role: .destructive) { withAnimation(Motion.snappy) { store.cancelCookTimer(t.id) } } label: {
                        Label("取消计时", systemImage: "xmark")
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.subheadline.weight(.bold)).frame(width: 32, height: 32)
                }
                .accessibilityLabel("\(t.dishName)计时的操作")
            }
        }
        .padding(.horizontal, Space.s).padding(.vertical, 8)
        .background(t.finished ? Tone.restock.opacity(0.12) : Tone.wash, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - 步骤里的计时按钮

/// 这一步文字里认出来的时长，一点就开始；再加一个「自定义」
struct StepTimerButtons: View {
    @Environment(AppStore.self) private var store
    let sessionKey: String
    let recipe: Recipe
    let stepIndex: Int
    @State private var custom = false

    var body: some View {
        let step = recipe.steps[stepIndex]
        FlowLayout(spacing: Space.xs) {
            ForEach(Array(step.suggestedTimers.enumerated()), id: \.offset) { _, s in
                Button {
                    start(seconds: TimeInterval(s.startSeconds), label: s.text)
                } label: {
                    Label(s.minSeconds == nil ? s.text : L("\(s.text)（先计 \(Self.duration(s.startSeconds))）"), systemImage: "timer")
                }
                .buttonStyle(SmallPillButtonStyle(tone: Tone.accent))
                .accessibilityLabel("开始计时 \(Self.duration(s.startSeconds))")
            }
            Button { custom = true } label: { Label("自定义计时", systemImage: "plus") }
                .buttonStyle(SmallPillButtonStyle(tone: Tone.inkSoft))
        }
        .sheet(isPresented: $custom) {
            CustomTimerSheet { seconds in start(seconds: seconds, label: Self.duration(Int(seconds))) }
                .presentationDetents([.height(340)])
        }
    }

    private func start(seconds: TimeInterval, label: String) {
        // 计时器由 Store 持有，动画闭包只负责更新界面，不向外返回计时器。
        withAnimation(Motion.snappy) { () -> Void in
            store.startCookTimer(sessionKey: sessionKey, recipe: recipe, step: stepIndex, seconds: seconds, label: label)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func duration(_ seconds: Int) -> String {
        let h = seconds / 3600, m = seconds / 60 % 60, s = seconds % 60
        var parts: [String] = []
        if h > 0 { parts.append(L("\(h) 小时")) }
        if m > 0 { parts.append(L("\(m) 分钟")) }
        if s > 0 && h == 0 { parts.append(L("\(s) 秒")) }
        return parts.isEmpty ? L("0 秒") : parts.joined(separator: " ")
    }
}

struct CustomTimerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let start: (TimeInterval) -> Void
    @State private var hours = 0
    @State private var minutes = 10

    var body: some View {
        NavigationStack {
            VStack(spacing: Space.m) {
                HStack(spacing: 0) {
                    Picker("小时", selection: $hours) { ForEach(0..<13) { Text("\($0) 小时").tag($0) } }
                        .pickerStyle(.wheel)
                    Picker("分钟", selection: $minutes) { ForEach(0..<60) { Text("\($0) 分钟").tag($0) } }
                        .pickerStyle(.wheel)
                }
                .frame(height: 160)
                Button("开始计时") {
                    start(TimeInterval(hours * 3600 + minutes * 60))
                    dismiss()
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(hours == 0 && minutes == 0)
            }
            .padding(Space.page)
            .navigationTitle("自定义计时")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

// MARK: - 这道菜的食材清单

struct CookIngredientsSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let sessionKey: String
    let dish: SessionDish
    private var recipe: Recipe { dish.recipe }

    var body: some View {
        let checked = store.cookSession(sessionKey)?.portions.first { $0.id == dish.id }?.checked ?? []
        NavigationStack {
            List {
                ForEach(recipe.ingredients) { g in
                    let on = checked.contains(g.id)
                    Button {
                        store.toggleCookIngredient(sessionKey, portionID: dish.id, ingredientID: g.id)
                        UISelectionFeedbackGenerator().selectionChanged()
                    } label: {
                        HStack(spacing: Space.s) {
                            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(on ? AnyShapeStyle(Tone.accent2) : AnyShapeStyle(Tone.inkFaint))
                                .contentTransition(.symbolEffect(.replace))
                            Text(g.name + (g.optional ? L("（可选）") : ""))
                                .font(.body.weight(.medium))
                                .foregroundStyle(on ? Tone.inkSoft : Tone.ink)
                                .strikethrough(on, color: Tone.inkFaint)
                            Spacer()
                            Text(Self.amount(g)).font(.data(.subheadline)).foregroundStyle(Tone.inkSoft)
                        }
                    }
                    .listRowBackground(Tone.card)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .paperBackground()
            .navigationTitle("\(recipe.name) · 食材 \(checked.count)/\(recipe.ingredients.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("好了") { dismiss() } } }
        }
    }

    static func amount(_ g: RecipeIngredient) -> String {
        g.quantityText()
    }
}

// MARK: - 做着做着加一道

/// 选一道菜 → 确认用量（和单做一道一样）→ 排到这次做饭的最后，做好时才扣
struct AddDishToCookSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let sessionKey: String
    let added: (UUID) -> Void
    @State private var search = ""
    @State private var picked: Recipe?
    @State private var lines: [DeductLine] = []

    var body: some View {
        let inSession = Set(store.cookSession(sessionKey)?.recipeIDs ?? [])
        NavigationStack {
            List {
                ForEach(store.recommendations.filter { !inSession.contains($0.recipe.id) && $0.recipe.matchesTitle(search) }) { e in
                    Button { pick(e.recipe) } label: {
                        HStack(spacing: Space.s) {
                            DishThumb(recipe: e.recipe, width: 56)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(e.recipe.name).font(.body.weight(.semibold)).foregroundStyle(Tone.ink)
                                HStack(spacing: 5) {
                                    Circle().fill(e.canMake ? Tone.fresh : Tone.restock).frame(width: 6, height: 6)
                                    Text(e.headline).font(.caption).foregroundStyle(Tone.inkSoft)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Tone.inkFaint)
                        }
                    }
                    .listRowBackground(Tone.card)
                }
            }
            .paperBackground()
            .searchable(text: $search, prompt: "搜索菜谱")
            .navigationTitle("加一道菜")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .navigationDestination(item: $picked) { r in
                DeductionPage(eyebrow: L("加一道 · \(r.name)"), lines: $lines, confirmTitle: L("确认用量，加进来")) { ds in
                    add(r, ds)
                } skip: {
                    add(r, [])
                }
                .navigationTitle("扣减确认")
            }
        }
    }

    private func pick(_ r: Recipe) {
        Task {
            await store.loadRecipeDetail(r.id)
            let fresh = store.recipe(r.id) ?? r
            lines = CookPlanner.leavingReserved(CookPlanner.deductions(CookPlanner.prep([fresh], store: store), store: store), store: store)
            picked = fresh
        }
    }

    private func add(_ r: Recipe, _ ds: [AppStore.Deduction]) {
        let ok = store.commit("加一道菜", toast: L("加了「\(r.name)」")) {
            store.addDishToCook(sessionKey, recipeID: r.id, deductions: ds, addToShopping: [])
        }
        guard ok else { return }
        added(r.id)
        dismiss()
    }
}
