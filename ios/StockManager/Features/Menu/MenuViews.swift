import SwiftUI

// MARK: - 首页：今日菜单区

struct TodayMenuSection: View {
    @Environment(AppStore.self) private var store
    @State private var heights: [MealSlot: CGFloat] = [:]

    var body: some View {
        let slots = store.todaySlots
        let meal = slots.contains(store.viewingMeal) ? store.viewingMeal : (slots.first ?? .dinner)
        VStack(alignment: .leading, spacing: Space.m) {
            // 标题和总数固定在区块顶部，不随翻页变化。日历 = 餐计划：看过去吃了什么、排以后几天（#115）
            SectionHeader(title: L("今日菜单"), count: store.activeMenu.isEmpty ? nil : store.activeMenu.count, actionTitle: L("添加"),
                          accessory: AnyView(calendarButton)) {
                store.sheet = .menuPicker
            }
            MealTabs(slots: slots, selection: meal, counts: Dictionary(uniqueKeysWithValues: slots.map { m in (m, store.activeMenu.filter { $0.meal == m }.count) })) { m in
                withAnimation(Motion.smooth) { store.viewingMeal = m }
                UISelectionFeedbackGenerator().selectionChanged()
            }

            // 每个餐次一页横向翻：系统分页滚动，滑动时不会误触页里的按钮
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: Space.page * 2) {
                        ForEach(slots) { m in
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
                .scrollPosition(id: Binding(get: { Optional(meal) },
                                            set: { if let v = $0, v != store.viewingMeal { store.viewingMeal = v; UISelectionFeedbackGenerator().selectionChanged() } }))
                .frame(height: heights[meal])
                .animation(Motion.smooth, value: heights[meal])
                .onAppear { DispatchQueue.main.async { proxy.scrollTo(meal, anchor: .leading) } }
                // 点标签、加菜后跳餐次：都显式滚到那一页（只靠 scrollPosition 绑定时偶尔不跟）
                .onChange(of: store.viewingMeal) { _, m in
                    withAnimation(Motion.smooth) { proxy.scrollTo(m, anchor: .leading) }
                }
            }
        }
    }

    private var calendarButton: some View {
        Button { store.homePath.append(.mealPlan) } label: {
            Image(systemName: "calendar")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Tone.inkSoft)
                .frame(width: 34, height: 30)
                .background(Tone.wash, in: Capsule())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(L("餐计划"))
        .accessibilityHint(L("看过去的菜单，安排以后几天"))
    }
}

/// 早 / 午 / 晚（今天有下午茶、夜宵时也在）几个标签：选中态就是页指示；数字告诉你别的餐次有几道
private struct MealTabs: View {
    let slots: [MealSlot]
    let selection: MealSlot
    let counts: [MealSlot: Int]
    let select: (MealSlot) -> Void
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 0) {
            ForEach(slots) { m in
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
        // 一进菜单就能做：不看投票。一句话（比如「想出去吃」）不用做。同一餐有几顿时，按钮只管要做的那一顿
        let toCook = store.todayMealToCook(meal)
        Card(padding: 0) {
            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                    MenuEntryRow(entry: entry)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)),
                                                removal: .opacity.combined(with: .scale(scale: 0.96))))
                    if idx < entries.count - 1 { RowDivider(inset: 92) }
                }
                // 这一餐唯一的主操作：放在菜的下面，看完菜再开工
                if let planned = toCook, let s = store.cookSession(forMeal: planned.id) {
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
                } else if let planned = toCook {
                    Button { store.sheet = .cookMeal(planned.id) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "flame.fill")
                            Text("开始做这顿饭")
                            Text("· \(planned.cookableDishes.count) 道").foregroundStyle(.white.opacity(0.8))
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

// MARK: - 加入餐计划：选哪天、哪一餐

struct AddToMenuSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let recipeID: UUID
    let origin: MenuOrigin
    @State private var meal: MealSlot = .suggested()
    @State private var day: Date = .now

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            if let r = store.recipe(recipeID) {
                HStack(spacing: Space.s) {
                    DishThumb(recipe: r, width: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("加入餐计划").eyebrow()
                        Text(r.name).font(.title(.title3)).foregroundStyle(Tone.ink).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
            }
            DayPicker(day: $day)
            MealPicker(meal: $meal)
            Button {
                store.propose(recipeID, origin: origin, meal: meal, day: day)
                if Calendar.current.isDateInToday(day) { store.viewingMeal = meal }
                dismiss()
            } label: { Text("加入\(store.mealLabel(day, meal))") }
                .buttonStyle(PrimaryButtonStyle())
            // 还定不下来：先放进想吃清单让家人投票（#116），想的日子和餐次一起记上
            Button {
                if store.addWish(recipeID: recipeID, text: nil, day: day, slot: meal) { dismiss() }
            } label: { Text("先放进想吃清单") }
                .buttonStyle(SoftButtonStyle(fullWidth: true))
        }
        .padding(Space.page)
        .padding(.top, Space.xs)
        .presentationDetents([.height(440)])
        .presentationCornerRadius(Radius.card + 6)
        .presentationBackground(Tone.paper)
    }
}

/// 哪天：今天、明天，或者选一个日子
struct DayPicker: View {
    @Binding var day: Date
    @State private var choosing = false

    var body: some View {
        let cal = Calendar.current
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: .now)) ?? .now
        HStack(spacing: Space.xs) {
            SelectChip(text: L("今天"), selected: cal.isDateInToday(day)) { day = .now }
            SelectChip(text: L("明天"), selected: cal.isDateInTomorrow(day)) { day = tomorrow }
            let other = !cal.isDateInToday(day) && !cal.isDateInTomorrow(day)
            SelectChip(text: other ? day.formatted(.dateTime.month().day().weekday()) : L("选日子…"), selected: other) { choosing = true }
            Spacer(minLength: 0)
        }
        .sheet(isPresented: $choosing) {
            NavigationStack {
                DatePicker("日子", selection: $day, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .padding(Space.page)
                    .navigationTitle("选日子")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("好") { choosing = false } } }
            }
            .presentationDetents([.medium, .large])
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("哪天")
    }
}

/// 五个餐次选一个（默认按现在的时间在三餐里选）
struct MealPicker: View {
    @Binding var meal: MealSlot
    var options: [MealSlot] = MealSlot.allCases
    var body: some View {
        CapsuleSegment(selection: $meal, options: options) { $0.title }
            .accessibilityLabel("餐次")
    }
}

struct MenuStatusBadge: View {
    let status: MenuStatus
    var body: some View {
        Group {
            switch status {
            case .proposed: EmptyView()
            case .cooked: StatusBadge(text: L("做好了"), tone: Tone.restock)
            }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }
}

/// 一句话的菜（「想出去吃」）没有菜谱封面：放一个说话的图标
struct FreeTextThumb: View {
    var width: CGFloat = 64
    var body: some View {
        RoundedRectangle(cornerRadius: Radius.tile + 2, style: .continuous)
            .fill(Tone.wash)
            .overlay(Image(systemName: "text.bubble").font(.system(size: width * 0.32, weight: .medium)).foregroundStyle(Tone.inkSoft))
            .frame(width: width, height: width * 3 / 4)
            .accessibilityHidden(true)
    }
}

struct MenuEntryRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    let entry: MenuEntry
    @State private var showWho = false

    var body: some View {
        let r = entry.recipeID.flatMap { store.recipe($0) }
        // 一行三层：菜名 + 状态 / 谁提议 / 这一行能做的事。缩略图与文字顶对齐，行高收紧
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: Space.s) {
                if let r {
                    NavigationLink(value: Route.recipe(r.id)) {
                        DishThumb(recipe: r, width: 64)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("查看\(r.name)")
                } else {
                    FreeTextThumb(width: 64)
                }
                VStack(alignment: .leading, spacing: Space.xs) {
                    if let r {
                        NavigationLink(value: Route.recipe(r.id)) { titleBlock }
                            .buttonStyle(PressableStyle())
                    } else {
                        titleBlock
                    }
                }
            }
            .padding(.horizontal, Space.m).padding(.top, Space.s)
            if !entry.isCooked {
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
            // 家人的投票：挂在这道菜下面，占满整行宽，只是参考。这顿做完以后就不能再投了
            if store.mealContaining(entry.id)?.isPlanned ?? true {
                ReactionBar(entry: entry, expanded: $showWho)
                    .padding(.horizontal, Space.m).padding(.top, Space.xs).padding(.bottom, Space.s)
            } else {
                Color.clear.frame(height: Space.s)
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(store.dishTitle(entry)).font(.headline).foregroundStyle(Tone.ink).lineLimit(1)
            HStack(spacing: 6) {
                if entry.proposedBy != nil || entry.isCooked {
                    MemberAvatar(member: store.member(byMember), size: 18)
                    Text(byline).font(.caption).foregroundStyle(Tone.inkSoft).lineLimit(1)
                }
                if entry.isCooked {
                    Spacer(minLength: 0)
                    MenuStatusBadge(status: entry.status).fixedSize(horizontal: true, vertical: false)
                }
            }
            // 投票时参考：上次是哪天吃的（#189）。做好了就不用再提
            if !entry.isCooked, let last = store.lastCookedText(entry) {
                Text(last).font(.caption).foregroundStyle(Tone.inkFaint)
            }
        }
        .contentShape(Rectangle())
    }

    private var byMember: UUID? {
        if case let .cooked(by, _) = entry.status, let by { return by }
        return entry.proposedBy
    }

    /// 谁加的 / 谁做好——只说一次
    private var byline: String {
        switch entry.status {
        case .cooked(let by?, let at): return "\(store.memberName(by)) · \(at.humanAgo)"
        case .cooked: return entry.proposedBy.map { L("\(store.memberName($0))加的") } ?? ""
        case .proposed: return entry.proposedBy.map { L("\(store.memberName($0))加的") } ?? ""
        }
    }

    private func actions(_ recipe: Recipe?) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs))
            : AnyLayout(HStackLayout(spacing: Space.xs))
        return layout { actionButtons(recipe) }
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.8)
    }

    @ViewBuilder
    private func actionButtons(_ recipe: Recipe?) -> some View {
        let style = SmallPillButtonStyle(tone: Tone.inkSoft, fullWidth: typeSize.isAccessibilitySize)
        if let recipe {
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
        }
        // 谁加的都能拿掉；不同意就投「不想吃」，灯会变红（#115）
        Button(L("从菜单拿掉")) { store.removeDish(entry.id) }
            .buttonStyle(style)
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
                ForEach(store.recommendations.filter { $0.recipe.matchesTitle(search) }) { e in
                    // 看的是上面选的这一餐：同一道菜在别的餐次里，不算已经在这一餐
                    let inMeal = store.todayDish(e.recipe.id, in: meal)
                    Button {
                        if let inMeal {
                            if inMeal.isCooked { store.showToast(L("「\(e.recipe.name)」已经做好了"), symbol: "info.circle") }
                            else { store.removeDish(inMeal.id) }
                            return
                        }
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
                            Image(systemName: inMeal != nil ? "checkmark" : "plus")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(inMeal != nil ? AnyShapeStyle(Tone.inkFaint) : AnyShapeStyle(.tint))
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
