import SwiftUI

// MARK: - 餐计划（#115）：首页今日菜单右上角的日历进来
//
// 顶部一条 7 天的日子条，左右翻看以前、以后；下面按天列出每顿饭。今天以前还没做的放在最上面。
// 每道菜一个红绿灯（家人的投票），点开看谁投了什么，自己也能投。

struct MealPlanView: View {
    @Environment(AppStore.self) private var store
    /// 这 7 天的第一天：默认今天，翻页一次 7 天
    @State private var start = Calendar.current.startOfDay(for: .now)
    @State private var loading = false
    @State private var sheet: PlanSheet?
    @State private var noteMeal: PlannedMeal?
    @State private var noteText = ""
    @State private var deleting: PlannedMeal?

    init(start: Date = .now) {
        _start = State(initialValue: Calendar.current.startOfDay(for: start))
    }

    private var cal: Calendar { .current }
    private var isCurrentWeek: Bool { cal.isDate(start, inSameDayAs: .now) }

    var body: some View {
        let week = store.planWeek(from: start)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    WishListLink()
                    WeekStrip(start: start, week: week) { day in
                        withAnimation(Motion.smooth) { proxy.scrollTo(day, anchor: .top) }
                    } shift: { days in
                        shift(days)
                    }

                    if isCurrentWeek, !store.unfinishedEarlierMeals.isEmpty {
                        VStack(alignment: .leading, spacing: Space.s) {
                            Text("之前没做完").font(.headline).foregroundStyle(Tone.ink)
                            ForEach(store.unfinishedEarlierMeals) { meal in
                                MealPlanCard(meal: meal, showsDay: true, actions: actions)
                            }
                        }
                    }

                    ForEach(week, id: \.day) { entry in
                        DaySection(day: entry.day, meals: entry.meals, actions: actions) {
                            sheet = .newMeal(entry.day, nextSlot(on: entry.day))
                        }
                        .id(entry.day)
                    }
                }
                .padding(Space.page)
                .readableWidth()
                .animation(Motion.snappy, value: store.meals)
            }
        }
        .background(Tone.paper)
        .navigationTitle("餐计划")
        .toolbar {
            if !isCurrentWeek {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("今天") { withAnimation(Motion.smooth) { start = cal.startOfDay(for: .now) } }
                }
            }
            // 家庭日历（#189）：数据来自服务器，没连服务器时不放入口
            if store.isServerMode {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink(value: Route.calendar) { Image(systemName: "calendar") }
                        .accessibilityLabel("日历")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { sheet = .newMeal(isCurrentWeek ? .now : start, nextSlot(on: isCurrentWeek ? .now : start)) } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("安排一顿饭")
            }
        }
        .overlay(alignment: .top) {
            if loading { ProgressView().padding(.top, Space.xs) }
        }
        // 翻到没读过的 7 天：从服务器读（刷新后已读的记录会清空，这里会再读一次）
        .task(id: "\(start.timeIntervalSince1970)-\(store.loadedMealWeeks.contains(start))") {
            guard !store.loadedMealWeeks.contains(start) else { return }
            loading = true
            await store.loadMealWeek(start)
            loading = false
        }
        .refreshable {
            await store.refreshFromServer()
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .newMeal(let day, let slot): MealEditorSheet(mode: .new(day, slot))
            case .move(let id): MealEditorSheet(mode: .move(id))
            case .addDish(let id): AddDishSheet(mealID: id)
            case .reorder(let id): ReorderDishesSheet(mealID: id)
            case .votes(let entry): DishVotesSheet(entryID: entry)
            }
        }
        .alert("备注", isPresented: Binding(get: { noteMeal != nil }, set: { if !$0 { noteMeal = nil } })) {
            TextField("比如：少放辣、奶奶来吃饭", text: $noteText)
            Button("保存") { if let m = noteMeal { store.setMealNote(m.id, noteText) }; noteMeal = nil }
            Button("取消", role: .cancel) { noteMeal = nil }
        }
        .confirmationDialog(deleting.map { L("删除\(store.mealLabel($0.day, $0.slot))？") } ?? "",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("删除这顿饭", role: .destructive) { if let m = deleting { store.deleteMeal(m.id) }; deleting = nil }
            Button("取消", role: .cancel) { deleting = nil }
        } message: {
            if let hint = store.restorableHint { Text(hint) }
        }
    }

    private var actions: MealActions {
        MealActions(
            addDish: { sheet = .addDish($0) },
            move: { sheet = .move($0) },
            reorder: { sheet = .reorder($0) },
            votes: { sheet = .votes($0) },
            note: { meal in noteText = meal.note; noteMeal = meal },
            delete: { deleting = $0 })
    }

    private func shift(_ days: Int) {
        guard let d = cal.date(byAdding: .day, value: days, to: start) else { return }
        withAnimation(Motion.smooth) { start = d }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// 新建时默认的餐次：今天按现在的时间，别的日子选第一顿还没安排的三餐
    private func nextSlot(on day: Date) -> MealSlot {
        if cal.isDateInToday(day) { return .suggested() }
        let taken = Set(store.meals(on: day).map(\.slot))
        return MealSlot.main.first { !taken.contains($0) } ?? .dinner
    }
}

private enum PlanSheet: Identifiable {
    case newMeal(Date, MealSlot)
    case move(UUID)
    case addDish(UUID)
    case reorder(UUID)
    case votes(UUID)

    var id: String {
        switch self {
        case .newMeal(let d, let s): "new\(d.timeIntervalSince1970)\(s.rawValue)"
        case .move(let id): "move\(id)"
        case .addDish(let id): "add\(id)"
        case .reorder(let id): "order\(id)"
        case .votes(let id): "votes\(id)"
        }
    }
}

/// 卡片上的操作交给页面去开弹窗
struct MealActions {
    var addDish: (UUID) -> Void
    var move: (UUID) -> Void
    var reorder: (UUID) -> Void
    var votes: (UUID) -> Void
    var note: (PlannedMeal) -> Void
    var delete: (PlannedMeal) -> Void
}

// MARK: - 7 天日子条

private struct WeekStrip: View {
    @Environment(AppStore.self) private var store
    let start: Date
    let week: [(day: Date, meals: [PlannedMeal])]
    let select: (Date) -> Void
    let shift: (Int) -> Void

    var body: some View {
        VStack(spacing: Space.s) {
            HStack {
                Button { shift(-7) } label: { Image(systemName: "chevron.left").frame(width: 36, height: 32) }
                    .accessibilityLabel("前 7 天")
                Spacer()
                Text(rangeTitle).font(.subheadline.weight(.semibold)).foregroundStyle(Tone.ink)
                Spacer()
                Button { shift(7) } label: { Image(systemName: "chevron.right").frame(width: 36, height: 32) }
                    .accessibilityLabel("后 7 天")
            }
            .font(.subheadline.weight(.bold))
            .foregroundStyle(Tone.inkSoft)
            .buttonStyle(PressableStyle())

            HStack(spacing: 4) {
                ForEach(week, id: \.day) { entry in
                    let today = Calendar.current.isDateInToday(entry.day)
                    Button { select(entry.day) } label: {
                        VStack(spacing: 4) {
                            Text(entry.day.formatted(.dateTime.weekday(.narrow)))
                                .font(.caption2.weight(.semibold)).foregroundStyle(today ? Tone.accent : Tone.inkFaint)
                            Text(entry.day.formatted(.dateTime.day()))
                                .font(.data(.body, weight: today ? .bold : .semibold))
                                .foregroundStyle(today ? Tone.accent : Tone.ink)
                            // 一顿饭一个点：做完的实心，打算做的空心
                            HStack(spacing: 2) {
                                ForEach(entry.meals.prefix(4)) { m in
                                    Circle()
                                        .fill(m.status == .done ? Tone.inkSoft : Color.clear)
                                        .overlay(Circle().strokeBorder(m.status == .skipped ? Tone.inkFaint : Tone.inkSoft, lineWidth: 1))
                                        .frame(width: 5, height: 5)
                                }
                            }
                            .frame(height: 5)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Space.xs)
                        .background(today ? Tone.accent.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(L("\(store.dayLabel(entry.day))，\(entry.meals.count) 顿"))
                }
            }
        }
        .padding(Space.s)
        .background(Tone.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    private var rangeTitle: String {
        guard let last = Calendar.current.date(byAdding: .day, value: 6, to: start) else { return "" }
        return "\(start.formatted(.dateTime.month().day())) – \(last.formatted(.dateTime.month().day()))"
    }
}

// MARK: - 一天

private struct DaySection: View {
    @Environment(AppStore.self) private var store
    let day: Date
    let meals: [PlannedMeal]
    let actions: MealActions
    let add: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Text(title).font(.headline).foregroundStyle(Tone.ink)
                Text(day.formatted(showsWeekday ? .dateTime.month().day().weekday() : .dateTime.month().day()))
                    .font(.subheadline).foregroundStyle(Tone.inkSoft)
                Spacer()
            }
            ForEach(meals) { meal in
                MealPlanCard(meal: meal, showsDay: false, actions: actions)
            }
            Button(action: add) {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                    Text(meals.isEmpty ? L("安排一顿饭") : L("再安排一顿"))
                    Spacer()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Tone.inkSoft)
                .padding(.horizontal, Space.m).padding(.vertical, Space.s)
                .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .strokeBorder(Tone.inkFaint.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(L("给\(store.dayLabel(day))安排一顿饭"))
        }
    }

    /// 今天、明天、昨天的标题不带星期，日期后面补上；别的日子标题就是星期几
    private var showsWeekday: Bool {
        let cal = Calendar.current
        return cal.isDateInToday(day) || cal.isDateInTomorrow(day) || cal.isDateInYesterday(day)
    }

    private var title: String { showsWeekday ? store.dayLabel(day) : day.formatted(.dateTime.weekday(.wide)) }
}

// MARK: - 一顿饭

struct MealPlanCard: View {
    @Environment(AppStore.self) private var store
    let meal: PlannedMeal
    let showsDay: Bool
    let actions: MealActions

    var body: some View {
        Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header
                if !meal.note.isEmpty {
                    Text(meal.note).font(.subheadline).foregroundStyle(Tone.inkSoft)
                        .padding(.horizontal, Space.m).padding(.bottom, Space.xs)
                }
                if meal.dishes.isEmpty {
                    Button { actions.addDish(meal.id) } label: {
                        Label("还没加菜，加一道", systemImage: "plus").font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.borderless)
                    .padding(.horizontal, Space.m).padding(.bottom, Space.s)
                }
                ForEach(Array(meal.dishes.enumerated()), id: \.element.id) { idx, dish in
                    if idx > 0 { RowDivider(inset: 76) }
                    PlanDishRow(meal: meal, dish: dish) { actions.votes(dish.id) }
                }
                footer
            }
        }
        .opacity(meal.status == .skipped ? 0.6 : 1)
    }

    private var header: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: meal.slot.symbol).font(.subheadline.weight(.semibold)).foregroundStyle(Tone.accent)
            Text(showsDay ? store.mealLabel(meal.day, meal.slot) : meal.slot.title)
                .font(.headline).foregroundStyle(Tone.ink)
            switch meal.status {
            case .done: StatusBadge(text: L("做完了"), tone: Tone.restock)
            case .skipped: StatusBadge(text: L("跳过了"), tone: Tone.inkFaint)
            case .planned: EmptyView()
            }
            Spacer()
            Menu {
                Button { actions.addDish(meal.id) } label: { Label("加一道菜", systemImage: "plus") }
                Button { actions.move(meal.id) } label: { Label("改日子或餐次", systemImage: "calendar") }
                if meal.dishes.count > 1 {
                    Button { actions.reorder(meal.id) } label: { Label("调整顺序", systemImage: "arrow.up.arrow.down") }
                }
                Button { actions.note(meal) } label: { Label(meal.note.isEmpty ? "写备注" : "改备注", systemImage: "square.and.pencil") }
                if meal.status == .skipped {
                    Button { store.setMealSkipped(meal.id, false) } label: { Label("恢复这顿", systemImage: "arrow.uturn.backward") }
                } else if meal.status == .planned {
                    Button { store.setMealSkipped(meal.id, true) } label: { Label("这顿不做了", systemImage: "forward") }
                }
                if store.isServerMode, !store.otherSpaces.isEmpty {
                    Menu {
                        ForEach(store.otherSpaces) { space in
                            Button(space.isPersonal ? L("\(space.name)（个人）") : space.name) {
                                Task { await store.copyMeal(meal.id, to: space) }
                            }
                        }
                    } label: { Label("复制到…", systemImage: "square.on.square") }
                }
                Divider()
                Button(role: .destructive) { actions.delete(meal) } label: { Label("删除这顿饭", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis").font(.subheadline.weight(.bold)).foregroundStyle(Tone.inkSoft)
                    .frame(width: 36, height: 32).contentShape(Rectangle())
            }
            .accessibilityLabel(L("\(meal.slot.title)的更多操作"))
        }
        .padding(.leading, Space.m).padding(.trailing, Space.xs).padding(.vertical, Space.xs)
    }

    @ViewBuilder
    private var footer: some View {
        let cookable = meal.cookableDishes
        if meal.isPlanned, !cookable.isEmpty {
            Group {
                if let s = store.cookSession(forMeal: meal.id) {
                    Button { store.resumeCook(s) } label: {
                        Label("继续做 · 做好 \(s.done.count)/\(s.recipeIDs.count) 道", systemImage: "play.fill")
                    }
                } else {
                    Button { store.sheet = .cookMeal(meal.id) } label: {
                        Label("开始做饭 · \(cookable.count) 道", systemImage: "flame.fill")
                    }
                }
            }
            .buttonStyle(SmallPillButtonStyle())
            .padding(.horizontal, Space.m).padding(.vertical, Space.s)
        } else {
            Color.clear.frame(height: Space.xs)
        }
    }
}

/// 一道菜：封面 / 名字 / 红绿灯
private struct PlanDishRow: View {
    @Environment(AppStore.self) private var store
    let meal: PlannedMeal
    let dish: MenuEntry
    let showVotes: () -> Void

    var body: some View {
        HStack(spacing: Space.s) {
            if let r = dish.recipeID.flatMap({ store.recipe($0) }) {
                NavigationLink(value: Route.recipe(r.id)) {
                    HStack(spacing: Space.s) {
                        DishThumb(recipe: r, width: 52)
                        title
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
            } else {
                FreeTextThumb(width: 52)
                title
            }
            Spacer(minLength: Space.xs)
            Button(action: showVotes) {
                VoteLightView(light: dish.light, count: dish.reactions.count)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(L("\(store.dishTitle(dish))：\(dish.light.label)，\(dish.reactions.count) 人投了票"))
            .accessibilityHint(L("看谁投了什么"))
        }
        .padding(.horizontal, Space.m).padding(.vertical, Space.xs)
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(store.dishTitle(dish)).font(.subheadline.weight(.semibold)).foregroundStyle(Tone.ink).lineLimit(1)
            if dish.isCooked, meal.status != .done {
                Text("做好了").font(.caption).foregroundStyle(Tone.restock)
            } else if meal.isPlanned {
                // 我的票，和上次是哪天吃的（#189）
                let parts = [dish.reactions[store.meID].map { L("我：\($0.label)") }, store.lastCookedText(dish)].compactMap { $0 }
                if !parts.isEmpty {
                    Text(parts.joined(separator: " · ")).font(.caption).foregroundStyle(Tone.inkSoft).lineLimit(1)
                }
            } else if let mine = dish.reactions[store.meID] {
                Text(L("我：\(mine.label)")).font(.caption).foregroundStyle(Tone.inkSoft)
            }
        }
    }
}

/// 红绿灯：一个圆点 + 投票人数
struct VoteLightView: View {
    let light: VoteLight
    var count: Int = 0

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(light.color).frame(width: 12, height: 12)
                .overlay(Circle().strokeBorder(.white.opacity(0.6), lineWidth: 1.5))
            if count > 0 {
                Text("\(count)").font(.data(.caption, weight: .semibold)).foregroundStyle(Tone.inkSoft)
            }
        }
        .padding(.horizontal, 8).frame(height: 30)
        .background(light.color.opacity(0.12), in: Capsule())
    }
}

extension VoteLight {
    var color: Color {
        switch self {
        case .red: Tone.expired
        case .yellow: Tone.soon
        case .green: Tone.fresh
        }
    }
}

// MARK: - 投票

struct DishVotesSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let entryID: UUID

    var body: some View {
        NavigationStack {
            ScrollView {
                if let meal = store.mealContaining(entryID), let dish = store.dish(entryID) {
                    VStack(alignment: .leading, spacing: Space.l) {
                        HStack(spacing: Space.s) {
                            VoteLightView(light: dish.light, count: dish.reactions.count)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(store.dishTitle(dish)).font(.title(.title3)).foregroundStyle(Tone.ink)
                                Text("\(store.mealLabel(meal.day, meal.slot)) · \(dish.light.label)")
                                    .font(.subheadline).foregroundStyle(Tone.inkSoft)
                                if let last = store.lastCookedText(dish) {
                                    Text(last).font(.caption).foregroundStyle(Tone.inkFaint)
                                }
                            }
                        }
                        if meal.isPlanned {
                            VStack(alignment: .leading, spacing: Space.s) {
                                Text("我想不想吃").font(.headline).foregroundStyle(Tone.ink)
                                HStack(spacing: Space.xs) {
                                    ForEach(MenuReaction.allCases) { r in voteButton(r, dish: dish) }
                                }
                                Text("再点一下撤回").font(.caption).foregroundStyle(Tone.inkFaint)
                            }
                        }
                        ReactionDetail(entry: dish)
                    }
                    .padding(Space.page)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    EmptyStateView(art: .shelf, title: L("这道菜已经不在了")).padding(.top, 60)
                }
            }
            .background(Tone.paper)
            .navigationTitle("投票")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("好") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationCornerRadius(Radius.card + 6)
    }

    private func voteButton(_ r: MenuReaction, dish: MenuEntry) -> some View {
        let mine = dish.reactions[store.meID] == r
        return Button { store.react(entryID, r) } label: {
            VStack(spacing: 6) {
                ReactionFace(kind: r, size: 28)
                Text(r.label).font(.subheadline.weight(.semibold)).foregroundStyle(mine ? r.tone : Tone.inkSoft)
            }
            .frame(maxWidth: .infinity).padding(.vertical, Space.s)
            .background(mine ? r.tone.opacity(0.14) : Tone.wash, in: RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.inner, style: .continuous).strokeBorder(mine ? r.tone : .clear, lineWidth: 1.4))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(r.label)
        .accessibilityAddTraits(mine ? .isSelected : [])
    }
}

// MARK: - 新建一顿 / 改日子或餐次

struct MealEditorSheet: View {
    enum Mode { case new(Date, MealSlot), move(UUID) }

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let mode: Mode
    @State private var day: Date = .now
    @State private var slot: MealSlot = .dinner
    @State private var dishes: [MenuEntry] = []
    @State private var note = ""
    @State private var text = ""
    @State private var search = ""
    @State private var ready = false

    private var isNew: Bool { if case .new = mode { return true } else { return false } }

    /// 那天那个餐次已经有的一顿（挪的时候不算自己）
    private var existing: PlannedMeal? {
        var movingID: UUID?
        if case .move(let id) = mode { movingID = id }
        return store.meals(on: day).first { $0.slot == slot && $0.status != .skipped && $0.id != movingID }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("日子", selection: $day, displayedComponents: .date)
                    Picker("餐次", selection: $slot) {
                        ForEach(MealSlot.allCases) { Text($0.title).tag($0) }
                    }
                } footer: {
                    if existing != nil {
                        Text(isNew ? L("\(store.mealLabel(day, slot))已经安排了，菜会加到那一顿里。")
                                   : L("\(store.mealLabel(day, slot))已经有一顿了，挪过去会排成两顿。"))
                    }
                }
                if isNew {
                    Section("菜") {
                        ForEach(dishes) { d in
                            HStack {
                                Image(systemName: d.isFreeText ? "text.bubble" : "fork.knife").foregroundStyle(Tone.inkSoft)
                                Text(store.dishTitle(d))
                            }
                        }
                        .onDelete { dishes.remove(atOffsets: $0) }
                        HStack {
                            TextField("写一句，比如：想出去吃", text: $text)
                                .submitLabel(.done)
                                .onSubmit(addText)
                            Button("加", action: addText).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                    Section("从菜谱里加") {
                        TextField("搜索菜谱", text: $search)
                        ForEach(matches) { r in
                            Button {
                                dishes.append(MenuEntry(recipeID: r.id, meal: slot, proposedBy: store.meID))
                            } label: {
                                HStack {
                                    Text(r.name).foregroundStyle(Tone.ink)
                                    Spacer()
                                    Image(systemName: "plus").foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                    Section("备注") {
                        TextField("比如：奶奶来吃饭", text: $note, axis: .vertical).lineLimit(1...3)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Tone.paper)
            .navigationTitle(isNew ? "安排一顿饭" : "改日子或餐次")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "安排" : "保存") { save() }.fontWeight(.semibold)
                }
            }
            .onAppear(perform: setUp)
        }
        .presentationDetents(isNew ? [.large] : [.medium])
    }

    /// 还没加进来的菜谱，按名字搜；不搜时给几道推荐
    private var matches: [Recipe] {
        let added = Set(dishes.compactMap(\.recipeID))
        let pool = search.isEmpty ? store.recommendations(for: .for(slot)).map(\.recipe) : store.recipes.filter { $0.matchesTitle(search) }
        return Array(pool.filter { !added.contains($0.id) }.prefix(search.isEmpty ? 6 : 30))
    }

    private func setUp() {
        guard !ready else { return }
        ready = true
        switch mode {
        case .new(let d, let s): day = d; slot = s
        case .move(let id):
            if let m = store.plannedMeal(id) { day = m.day; slot = m.slot }
        }
    }

    private func addText() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        dishes.append(MenuEntry(recipeID: nil, text: String(t.prefix(100)), meal: slot, proposedBy: store.meID))
        text = ""
    }

    private func save() {
        switch mode {
        case .new:
            addText()
            if let meal = existing {
                // 同一天同一餐次只排一顿：菜加进去，备注那顿没写才补上
                for d in dishes { store.addDish(recipeID: d.recipeID, text: d.text, day: day, slot: slot) }
                let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, meal.note.isEmpty { store.setMealNote(meal.id, trimmed) }
                dismiss()
            } else if store.createMeal(day: day, slot: slot, dishes: dishes, note: note) {
                dismiss()
            }
        case .move(let id):
            store.moveMeal(id, to: day, slot: slot)
            dismiss()
        }
    }
}

// MARK: - 往一顿饭里加菜

struct AddDishSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let mealID: UUID
    @State private var search = ""
    @State private var text = ""

    var body: some View {
        let meal = store.plannedMeal(mealID)
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("写一句，比如：想出去吃", text: $text)
                            .submitLabel(.done)
                            .onSubmit(addText)
                        Button("加", action: addText).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Section(search.isEmpty ? "推荐" : "菜谱") {
                    ForEach(matches(meal)) { r in
                        Button { add(recipe: r.id, meal: meal) } label: {
                            HStack(spacing: Space.s) {
                                DishThumb(recipe: r, width: 52)
                                Text(r.name).font(.body.weight(.semibold)).foregroundStyle(Tone.ink)
                                Spacer()
                                Image(systemName: "plus").font(.subheadline.weight(.bold)).foregroundStyle(.tint)
                            }
                        }
                        .listRowBackground(Tone.card)
                    }
                }
            }
            .paperBackground()
            .searchable(text: $search, prompt: "搜索菜谱")
            .navigationTitle(meal.map { L("加到\(store.mealLabel($0.day, $0.slot))") } ?? L("加一道菜"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }

    private func matches(_ meal: PlannedMeal?) -> [Recipe] {
        let added = Set(meal?.dishes.compactMap(\.recipeID) ?? [])
        let pool = search.isEmpty ? store.recommendations(for: .for(meal?.slot ?? .dinner)).map(\.recipe) : store.recipes.filter { $0.matchesTitle(search) }
        return Array(pool.filter { !added.contains($0.id) }.prefix(search.isEmpty ? 12 : 40))
    }

    private func add(recipe: UUID, meal: PlannedMeal?) {
        guard let meal else { return }
        if store.addDish(recipeID: recipe, text: nil, day: meal.day, slot: meal.slot) { dismiss() }
    }

    private func addText() {
        guard let meal = store.plannedMeal(mealID) else { return }
        if store.addDish(recipeID: nil, text: text, day: meal.day, slot: meal.slot) { dismiss() }
    }
}

// MARK: - 调整顺序

struct ReorderDishesSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let mealID: UUID
    @State private var order: [MenuEntry] = []

    var body: some View {
        NavigationStack {
            List {
                ForEach(order) { d in
                    HStack(spacing: Space.s) {
                        Image(systemName: d.isFreeText ? "text.bubble" : "fork.knife").foregroundStyle(Tone.inkSoft)
                        Text(store.dishTitle(d))
                    }
                    .listRowBackground(Tone.card)
                }
                .onMove { order.move(fromOffsets: $0, toOffset: $1) }
            }
            .environment(\.editMode, .constant(.active))
            .paperBackground()
            .navigationTitle("调整顺序")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { store.reorderDishes(mealID, order.map(\.id)); dismiss() }.fontWeight(.semibold)
                }
            }
            .onAppear { if order.isEmpty { order = store.plannedMeal(mealID)?.dishes ?? [] } }
        }
        .presentationDetents([.medium, .large])
    }
}
