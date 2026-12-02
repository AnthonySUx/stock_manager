import SwiftUI

// MARK: - 首页：今日菜单区

struct TodayMenuSection: View {
    @Environment(AppStore.self) private var store
    @State private var heights: [MealSlot: CGFloat] = [:]

    var body: some View {
        let meal = store.viewingMeal
        VStack(alignment: .leading, spacing: Space.m) {
            // 标题和总数固定在区块顶部，不随翻页变化
            SectionHeader(title: L("今日菜单"), count: store.activeMenu.isEmpty ? nil : store.activeMenu.count, actionTitle: L("添加")) {
                store.sheet = .menuPicker
            }
            MealTabs(selection: meal, counts: Dictionary(uniqueKeysWithValues: MealSlot.allCases.map { m in (m, store.activeMenu.filter { $0.meal == m }.count) })) { m in
                withAnimation(Motion.smooth) { store.viewingMeal = m }
                UISelectionFeedbackGenerator().selectionChanged()
            }

            // 三页横向翻：系统分页滚动，滑动时不会误触页里的按钮
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: Space.page * 2) {
                        ForEach(MealSlot.allCases) { m in
                            MealPage(meal: m)
                                .fixedSize(horizontal: false, vertical: true)
                                .containerRelativeFrame(.horizontal)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[m] = $0 }
                                .id(m)
                        }
                    }
                    .scrollTargetLayout()
                    // 内容贴顶：只露出当前这一页的高度，别的页多出来的部分在屏幕外
                    .frame(height: heights[meal], alignment: .top)
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollClipDisabled()
                .clipsToColumn()
                .scrollPosition(id: Binding(get: { Optional(store.viewingMeal) },
                                            set: { if let v = $0, v != store.viewingMeal { store.viewingMeal = v; UISelectionFeedbackGenerator().selectionChanged() } }))
                .frame(height: heights[meal])
                .animation(Motion.smooth, value: heights[meal])
                .onAppear { DispatchQueue.main.async { proxy.scrollTo(store.viewingMeal, anchor: .leading) } }
                // 点标签、加菜后跳餐次：都显式滚到那一页（只靠 scrollPosition 绑定时偶尔不跟）
                .onChange(of: store.viewingMeal) { _, m in
                    withAnimation(Motion.smooth) { proxy.scrollTo(m, anchor: .leading) }
                }
            }

            if !store.rejectedMenu.isEmpty {
                // 次要入口：一行轻文字链接，不做成像按钮的灰胶囊
                HStack {
                    Spacer()
                    NavigationLink(value: Route.rejectedMenu) {
                        HStack(spacing: 4) {
                            Text("已驳回").foregroundStyle(Tone.inkSoft)
                            Text("\(store.rejectedMenu.count) 道").font(.data(.subheadline)).foregroundStyle(Tone.expired)
                                .contentTransition(.numericText(value: Double(store.rejectedMenu.count)))
                            Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(Tone.inkFaint)
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.vertical, Space.xs).padding(.leading, Space.m)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                }
                .padding(.top, -Space.xs)
            }
        }
    }
}

/// 早 / 午 / 晚 三个标签：选中态就是页指示；数字告诉你别的餐次有几道
private struct MealTabs: View {
    let selection: MealSlot
    let counts: [MealSlot: Int]
    let select: (MealSlot) -> Void
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 0) {
            ForEach(MealSlot.allCases) { m in
                let on = m == selection
                let n = counts[m] ?? 0
                Button { select(m) } label: {
                    ViewThatFits(in: .horizontal) {
                        tabLabel(m, count: n, selected: on, showsSymbol: true)
                            .fixedSize(horizontal: true, vertical: false)
                        tabLabel(m, count: n, selected: on, showsSymbol: false)
                            .fixedSize(horizontal: true, vertical: false)
                        tabLabel(m, count: 0, selected: on, showsSymbol: false)
                            .minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background {
                        if on {
                            Capsule().fill(Tone.card)
                                .shadow(color: Tone.shadow.opacity(0.08), radius: 6, y: 2)
                                .matchedGeometryEffect(id: "meal", in: ns)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(m.title)，\(n) 道")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Tone.wash, in: Capsule())
        .animation(Motion.snappy, value: selection)
    }

    private func tabLabel(_ meal: MealSlot, count: Int, selected: Bool, showsSymbol: Bool) -> some View {
        HStack(spacing: 5) {
            if showsSymbol {
                Image(systemName: meal.symbol).font(.caption.weight(.semibold))
                    .foregroundStyle(selected ? Tone.accent : Tone.inkFaint)
            }
            Text(meal.title)
                .font(.subheadline.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? Tone.ink : Tone.inkSoft)
                .lineLimit(1)
            if count > 0 {
                Text("\(count)").font(.data(.caption, weight: .semibold))
                    .foregroundStyle(selected ? Tone.inkSoft : Tone.inkFaint)
                    .contentTransition(.numericText(value: Double(count)))
            }
        }
    }
}

/// 一页 = 一个餐次
private struct MealPage: View {
    @Environment(AppStore.self) private var store
    let meal: MealSlot
    var body: some View {
        let entries = store.activeMenu.filter { $0.meal == meal }
        if entries.isEmpty {
            EmptyMealPage(meal: meal)
        } else {
            MealCard(meal: meal, entries: entries)
        }
    }
}

/// 这一餐还没定：直接给两三道适合这一餐的菜，一点就加进来（#215）。早餐推早餐，午餐晚餐推正餐（#214）
private struct EmptyMealPage: View {
    @Environment(AppStore.self) private var store
    let meal: MealSlot

    var body: some View {
        let picks = store.mealPicks(for: meal)
        Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Space.s) {
                    Illustration(kind: .calm).frame(width: 48, height: 38)
                    Text("\(meal.title)还没定").font(.headline).foregroundStyle(Tone.inkSoft)
                    Spacer()
                    Button {
                        store.viewingMeal = meal
                        store.sheet = .menuPicker
                    } label: { HStack(spacing: 4) { Image(systemName: "plus"); Text("从菜谱库挑") } }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L("给\(meal.title)加一道菜"))
                }
                .padding(.horizontal, Space.m).padding(.vertical, Space.s)
                if !picks.isEmpty {
                    ForEach(picks) { e in
                        RowDivider(inset: Space.m)
                        HStack(spacing: Space.s) {
                            DishThumb(recipe: e.recipe, width: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.recipe.name).font(.subheadline.weight(.semibold)).foregroundStyle(Tone.ink).lineLimit(1)
                                Text(e.headline).font(.caption).foregroundStyle(Tone.inkSoft).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Button {
                                withAnimation(Motion.snappy) { store.propose(e.recipe.id, origin: .recommendation, meal: meal) }
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: { Text("加入") }
                                .buttonStyle(SmallPillButtonStyle())
                                .accessibilityLabel(L("把\(e.recipe.name)加入\(meal.title)"))
                        }
                        .padding(.horizontal, Space.m).padding(.vertical, Space.xs)
                    }
                    RowDivider(inset: Space.m)
                    Button { store.homePath.append(.recommendations) } label: {
                        HStack { Text("看全部推荐"); Spacer(); Image(systemName: "chevron.right").font(.caption.weight(.bold)) }
                            .font(.subheadline.weight(.medium)).foregroundStyle(Tone.inkSoft)
                            .padding(.horizontal, Space.m).padding(.vertical, Space.s)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// 一个餐次的卡：顶部「开始做这顿饭」+ 菜（餐次名已经在标签上，不重复）
private struct MealCard: View {
    @Environment(AppStore.self) private var store
    let meal: MealSlot
    let entries: [MenuEntry]

    var body: some View {
        // 一进菜单就能做：不看确认、不看意见
        let ready = entries.filter { !$0.isCooked }
        Card(padding: 0) {
            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                    MenuEntryRow(entry: entry)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)),
                                                removal: .opacity.combined(with: .scale(scale: 0.96))))
                    if idx < entries.count - 1 { RowDivider(inset: 92) }
                }
                // 这一餐唯一的主操作：放在菜的下面，看完菜再开工
                if let s = store.cookSession(for: meal) {
                    // 做到一半：同一个位置换成「继续」，并说清做到哪了
                    Button { store.resumeCook(s) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                            Text("继续做这顿饭")
                            Text("· 做好 \(s.done.count)/\(s.recipeIDs.count) 道").foregroundStyle(.white.opacity(0.8))
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.horizontal, Space.m).padding(.top, Space.xs).padding(.bottom, Space.m)
                    .transition(.opacity)
                } else if !ready.isEmpty {
                    Button { store.sheet = .cookMeal(meal) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "flame.fill")
                            Text("开始做这顿饭")
                            Text("· \(ready.count) 道").foregroundStyle(.white.opacity(0.8))
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.horizontal, Space.m).padding(.top, Space.xs).padding(.bottom, Space.m)
                    .transition(.opacity)
                }
            }
            .padding(.top, Space.xxs)
        }
    }
}

// MARK: - 加入今日菜单：选餐次

struct AddToMenuSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let recipeID: UUID
    let origin: MenuOrigin
    @State private var meal: MealSlot = .suggested()

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            if let r = store.recipe(recipeID) {
                HStack(spacing: Space.s) {
                    DishThumb(recipe: r, width: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("加入今日菜单").eyebrow()
                        Text(r.name).font(.title(.title3)).foregroundStyle(Tone.ink).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
            }
            MealPicker(meal: $meal)
            Button {
                store.propose(recipeID, origin: origin, meal: meal)
                store.viewingMeal = meal
                dismiss()
            } label: { Text("加入\(meal.title)") }
                .buttonStyle(PrimaryButtonStyle())
        }
        .padding(Space.page)
        .padding(.top, Space.xs)
        .presentationDetents([.height(300)])
        .presentationCornerRadius(Radius.card + 6)
        .presentationBackground(Tone.paper)
    }
}

/// 早 / 中 / 晚 三选一（默认按现在的时间）
struct MealPicker: View {
    @Binding var meal: MealSlot
    var body: some View {
        CapsuleSegment(selection: $meal, options: MealSlot.allCases) { $0.title }
            .accessibilityLabel("餐次")
    }
}

struct MenuStatusBadge: View {
    @Environment(AppStore.self) private var store
    let status: MenuStatus
    var body: some View {
        Group {
            switch status {
            case .proposed, .confirmed: EmptyView()   // 菜单里的菜不分“待确认/已确认”
            case .rejected: StatusBadge(text: L("已驳回"), tone: Tone.expired)
            case .cooked: StatusBadge(text: L("做好了"), tone: Tone.restock)
            }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
        .id(statusKey)
    }
    private var statusKey: Int {
        switch status { case .proposed: 0; case .confirmed: 1; case .rejected: 2; case .cooked: 3 }
    }
}

struct MenuEntryRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    let entry: MenuEntry
    @State private var showWho = false

    var body: some View {
        if let r = store.recipe(entry.recipeID) {
            // 一行三层：菜名 + 状态 / 谁提议 / 这一行能做的事。缩略图与文字顶对齐，行高收紧
            VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: Space.s) {
                NavigationLink(value: Route.recipe(r.id)) {
                    DishThumb(recipe: r, width: 64)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("查看\(r.name)")
                VStack(alignment: .leading, spacing: Space.xs) {
                    NavigationLink(value: Route.recipe(r.id)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(r.name).font(.headline).foregroundStyle(Tone.ink).lineLimit(1)
                            HStack(spacing: 6) {
                                MemberAvatar(member: store.member(entry.proposedBy), size: 18)
                                Text(byline).font(.caption).foregroundStyle(Tone.inkSoft).lineLimit(1)
                                if entry.isRejected || entry.isCooked {
                                    Spacer(minLength: 0)
                                    MenuStatusBadge(status: entry.status).fixedSize(horizontal: true, vertical: false)
                                }
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                }
            }
            .padding(.horizontal, Space.m).padding(.top, Space.s)
            if !entry.isRejected && !entry.isCooked {
                if typeSize.isAccessibilitySize {
                    actions(r)
                        .padding(.horizontal, Space.m)
                        .padding(.top, Space.xs)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Space.s) {
                            Color.clear.frame(width: 64, height: 0).accessibilityHidden(true)
                            actions(r).fixedSize(horizontal: true, vertical: false)
                        }
                        actions(r)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.m)
                    .padding(.top, Space.xs)
                }
            }
            // 家人的意见：挂在这道菜下面，占满整行宽，只是参考
            ReactionBar(entry: entry, expanded: $showWho)
                .padding(.horizontal, Space.m).padding(.top, Space.xs).padding(.bottom, Space.s)
            }
        }
    }

    /// 谁加的 / 谁做好——只说一次
    private var byline: String {
        switch entry.status {
        case .cooked(let by, let at): return "\(store.memberName(by)) · \(at.humanAgo)"
        default: return L("\(store.memberName(entry.proposedBy)) 加的")
        }
    }

    private func actions(_ recipe: Recipe) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs))
            : AnyLayout(HStackLayout(spacing: Space.xs))
        return layout { actionButtons(recipe) }
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.8)
    }

    @ViewBuilder
    private func actionButtons(_ recipe: Recipe) -> some View {
        let style = SmallPillButtonStyle(tone: Tone.inkSoft, fullWidth: typeSize.isAccessibilitySize)
        // 单独做这一道：次一级的样式，主操作留给「开始做这顿饭」
        Button { store.sheet = .cook(recipe.id, entry.id) } label: {
            Label {
                Text("单做这道")
            } icon: {
                Image(systemName: "flame")
                    .fixedSize()
            }
        }
        .buttonStyle(style)
        if entry.proposedBy == store.meID {
            // 自己加的：改主意直接取消，不走驳回
            Button(L("从菜单取消加入")) { store.cancelMyMenuEntry(entry.id) }
                .buttonStyle(style)
        } else {
            // 别人加的：做饭的人自己决定要不要拿下
            Button("驳回") { store.sheet = .reject(entry.id) }
                .buttonStyle(style)
        }
    }
}

// MARK: - 驳回（必须给理由）

struct RejectMenuSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let entryID: UUID
    @State private var preset: String?
    @State private var custom = ""
    @State private var showError = false
    @FocusState private var focused: Bool

    private let presets = [L("今天不想吃"), L("最近吃过"), L("口味不合"), L("时间不合适"), L("食材不太新鲜")]

    private var reason: String {
        let c = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        if let preset, !c.isEmpty { return "\(preset)：\(c)" }
        return preset ?? c
    }

    var body: some View {
        let entry = store.menu.first { $0.id == entryID }
        let r = entry.flatMap { store.recipe($0.recipeID) }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    if let r {
                        HStack(spacing: Space.s) {
                            DishThumb(recipe: r, width: 88)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(r.name).font(.title(.title3)).foregroundStyle(Tone.ink)
                                HStack(spacing: 6) {
                                    MemberAvatar(member: store.member(entry?.proposedBy), size: 20)
                                    Text("\(store.memberName(entry?.proposedBy)) 提议").font(.caption).foregroundStyle(Tone.inkSoft)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                    }

                    VStack(alignment: .leading, spacing: Space.s) {
                        Text("为什么不想吃？").font(.headline).foregroundStyle(Tone.ink)
                        FlowLayout(spacing: Space.xs) {
                            ForEach(presets, id: \.self) { p in
                                SelectChip(text: p, selected: preset == p) {
                                    preset = preset == p ? nil : p
                                    showError = false
                                }
                            }
                        }
                        TextField("补一句（可选）", text: $custom, axis: .vertical)
                            .lineLimit(1...3)
                            .focused($focused)
                            .padding(.horizontal, Space.m).padding(.vertical, Space.s)
                            .background(Tone.wash, in: RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
                            .frame(maxWidth: .infinity)
                            .onChange(of: custom) { _, _ in showError = false }
                        FieldError(text: showError ? L("选一个理由，或者写一句") : nil)
                    }
                }
                .padding(Space.page)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(Motion.snappy, value: showError)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Tone.paper)
            .navigationTitle("驳回")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("驳回") {
                        guard !reason.isEmpty else { showError = true; return }
                        if store.rejectMenu(entryID, reason: reason) { dismiss() }
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationCornerRadius(Radius.card + 6)
    }
}

// MARK: - 已驳回记录

struct RejectedMenuView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        ScrollView {
            VStack(spacing: Space.m) {
                if store.rejectedMenu.isEmpty {
                    EmptyStateView(art: .calm, title: L("没有被驳回的菜")).padding(.top, 60)
                }
                ForEach(Array(store.rejectedMenu.enumerated()), id: \.element.id) { idx, entry in
                    if case let .rejected(by, reason, at) = entry.status, let r = store.recipe(entry.recipeID) {
                        Card {
                            VStack(alignment: .leading, spacing: Space.m) {
                                HStack(spacing: Space.s) {
                                    DishThumb(recipe: r, width: 76)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(r.name).font(.headline).foregroundStyle(Tone.ink)
                                        Text("\(store.memberName(entry.proposedBy)) 提议 · \(entry.proposedAt.humanAgo)")
                                            .font(.caption).foregroundStyle(Tone.inkSoft)
                                    }
                                    Spacer(minLength: 0)
                                }
                                HStack(alignment: .top, spacing: Space.s) {
                                    Rectangle().fill(Tone.expired).frame(width: 2.5).clipShape(Capsule())
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("“\(reason)”").font(.body.weight(.medium)).foregroundStyle(Tone.ink)
                                        HStack(spacing: 6) {
                                            MemberAvatar(member: store.member(by), size: 18)
                                            Text("\(store.memberName(by)) · \(at.humanAgo)").font(.caption).foregroundStyle(Tone.inkSoft)
                                        }
                                    }
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                Button { store.restoreMenu(entry.id) } label: { Label("重新提议", systemImage: "arrow.uturn.backward") }
                                    .buttonStyle(SmallPillButtonStyle())
                            }
                        }
                        .reveal(idx)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
            }
            .padding(Space.page)
            .readableWidth()
            .animation(Motion.snappy, value: store.rejectedMenu.map(\.id))
        }
        .background(Tone.paper)
        .navigationTitle("驳回菜单")
    }
}

// MARK: - 从菜谱库加入今日菜单

struct MenuPickerSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var meal: MealSlot = .suggested()

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.recommendations.filter { search.isEmpty || $0.recipe.name.contains(search) }) { e in
                    Button {
                        if store.isOnMenu(e.recipe.id) { store.toggleMenu(e.recipe.id, origin: .library); return }
                        store.propose(e.recipe.id, origin: .library, meal: meal)
                        store.viewingMeal = meal
                        dismiss()
                    } label: {
                        HStack(spacing: Space.s) {
                            DishThumb(recipe: e.recipe, width: 64)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(e.recipe.name).font(.body.weight(.semibold)).foregroundStyle(Tone.ink)
                                HStack(spacing: 5) {
                                    Circle().fill(e.canMake ? Tone.fresh : Tone.restock).frame(width: 6, height: 6)
                                    Text(e.headline).font(.caption).foregroundStyle(Tone.inkSoft)
                                }
                            }
                            Spacer()
                            Image(systemName: store.isOnMenu(e.recipe.id) ? "checkmark" : "plus")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(store.isOnMenu(e.recipe.id) ? AnyShapeStyle(Tone.inkFaint) : AnyShapeStyle(.tint))
                        }
                    }
                    .listRowBackground(Tone.card)
                }
            }
            .paperBackground()
            // 餐次选择钉在列表上方，滚动时一直看得到要加到哪一餐
            .safeAreaInset(edge: .top, spacing: 0) {
                MealPicker(meal: $meal)
                    .padding(.horizontal, Space.page).padding(.vertical, Space.xs)
                    .background(Tone.paper)
            }
            .searchable(text: $search, prompt: "搜索菜谱")
            .onAppear { meal = store.viewingMeal }
            .navigationTitle("加入今日菜单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

// MARK: - 全部推荐

struct RecommendationsView: View {
    @Environment(AppStore.self) private var store
    /// 默认和首页一样按现在的时间段；可以换成别的类别或「全部」
    @State private var scene: RecipeScene = .current()

    var body: some View {
        let recs = store.recommendations(for: scene)
        let groups: [(String, [RecipeEval])] = [
            (L("现在就能做"), recs.filter { $0.tier == 0 }),
            (L("差一点"), recs.filter { $0.tier == 1 }),
            (L("要先采购"), recs.filter { $0.tier == 2 }),
        ]
        ScrollView {
            VStack(alignment: .leading, spacing: Space.section) {
                CapsuleSegment(selection: $scene, options: RecipeScene.allCases) { $0.title }
                if recs.isEmpty {
                    Text("这一类还没有菜谱").font(.subheadline).foregroundStyle(Tone.inkSoft)
                }
                ForEach(groups, id: \.0) { g in
                    if !g.1.isEmpty {
                        VStack(alignment: .leading, spacing: Space.m) {
                            SectionHeader(title: g.0, count: g.1.count)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: Space.s)], spacing: Space.l) {
                                ForEach(Array(g.1.enumerated()), id: \.element.id) { idx, e in
                                    RecTile(eval: e).reveal(idx)
                                }
                            }
                        }
                    }
                }
            }
            .padding(Space.page)
            .readableWidth()
        }
        .background(Tone.paper)
        .navigationTitle("全部推荐")
    }
}

/// 推荐网格里的一格：封面 + 菜名 + 一行“会用掉/缺什么”
struct RecTile: View {
    @Environment(AppStore.self) private var store
    let eval: RecipeEval
    var body: some View {
        // 和首页「今天能做什么」同一种卡：封面贴顶、信息在白卡里，只是更窄
        NavigationLink(value: Route.recipe(eval.recipe.id)) {
            VStack(alignment: .leading, spacing: 0) {
                DishCover(recipe: eval.recipe, cornerRadius: 0)
                VStack(alignment: .leading, spacing: 4) {
                    Text(eval.recipe.name).font(.headline).foregroundStyle(Tone.ink).lineLimit(1)
                    HStack(spacing: 5) {
                        Circle().fill(tone).frame(width: 6, height: 6)
                        Text(line).font(.caption.weight(.medium)).foregroundStyle(tone).lineLimit(1)
                    }
                    // 和首页推荐卡同一套主次：加入菜单是主按钮，开始烹饪是小圆按钮
                    HStack(spacing: 6) {
                        RecAddButton(recipeID: eval.recipe.id, compact: true)
                        Button { store.sheet = .cook(eval.recipe.id, store.activeEntry(for: eval.recipe.id)?.id) } label: {
                            Image(systemName: "flame").font(.subheadline.weight(.semibold))
                                .frame(width: 38, height: 38)
                                .background(Tone.wash, in: Circle())
                                .foregroundStyle(Tone.ink)
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityLabel("开始烹饪")
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, Space.s).padding(.vertical, Space.s)
            }
            .background(Tone.card)
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .surface(radius: Radius.card)
            .contentShape(RoundedRectangle(cornerRadius: Radius.card))
            .zoomSource(eval.recipe.id)
        }
        .buttonStyle(PressableStyle())
        .contextMenu {
            Button { store.requestAddToMenu(eval.recipe.id, origin: .recommendation) } label: { Label("加入今日菜单", systemImage: "text.badge.plus") }
                .disabled(store.isOnMenu(eval.recipe.id))
        }
    }

    private var line: String {
        if !eval.missingKeyTools.isEmpty { return eval.headline }
        if !eval.expiringNames.isEmpty { return L("用掉 ") + eval.expiringNames.joined(separator: listSep) }
        if !eval.missing.isEmpty { return L("缺 ") + eval.missing.map(\.ingredient.name).joined(separator: listSep) }
        return eval.headline
    }
    private var tone: Color {
        if !eval.missingKeyTools.isEmpty { return Tone.expired }
        if !eval.expiringNames.isEmpty { return Tone.urgent }
        if !eval.missing.isEmpty { return Tone.restock }
        return Tone.inkSoft
    }
}

/// 推荐卡上的主按钮：没加 =「加入今日菜单」；加了 =「已在晚餐」带勾，再点就取消（A2）
struct RecAddButton: View {
    @Environment(AppStore.self) private var store
    let recipeID: UUID
    let compact: Bool

    var body: some View {
        let meal = store.meal(of: recipeID)
        let on = meal != nil
        Button { store.toggleMenu(recipeID, origin: .recommendation) } label: {
            HStack(spacing: 6) {
                Image(systemName: on ? "checkmark" : "text.badge.plus")
                    .contentTransition(.symbolEffect(.replace))
                Text(on ? L("已在\(meal!.title)") : (compact ? L("加入菜单") : L("加入今日菜单")))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(compact ? .subheadline.weight(.semibold) : .headline)
            .frame(maxWidth: .infinity)
            .frame(height: compact ? 38 : 52)
            .foregroundStyle(on ? AnyShapeStyle(Tone.accent) : AnyShapeStyle(Color.white))
            .background(on ? AnyShapeStyle(Tone.accent.opacity(0.12)) : AnyShapeStyle(Tone.accent), in: Capsule())
            .overlay(Capsule().strokeBorder(on ? Tone.accent.opacity(0.5) : .clear, lineWidth: 1.2))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(on ? L("已在\(meal!.title)，点一下取消加入") : L("加入今日菜单"))
        .animation(Motion.snappy, value: on)
    }
}

// MARK: - 家庭动态

struct ActivityView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        List(store.activities) { a in
            ActivityRow(activity: a).padding(.vertical, 4)
                .listRowBackground(Tone.card)
        }
        .paperBackground()
        .navigationTitle("家里动态")
    }
}
