import SwiftUI

// MARK: - 想吃清单（#116）：餐计划页顶上进来
//
// 每条：谁提的、想哪天哪顿吃（写了的话）、家人的态度和红绿灯。
// 一下就能投 想吃 / 无所谓 / 不想吃，再点一下撤回；做饭的人把它排进餐计划，或者不采纳。

struct WishListView: View {
    @Environment(AppStore.self) private var store
    @State private var adding = false
    @State private var planning: MealWish?
    @State private var dismissing: MealWish?

    var body: some View {
        let list = store.sortedWishes
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                if list.isEmpty {
                    EmptyStateView(art: .calm, title: L("还没人提想吃的"),
                                   message: L("想吃哪道菜、想出去吃，都可以写在这里，家人一起投票"),
                                   actionTitle: L("提一个"), action: { adding = true })
                        .padding(.top, 60)
                } else {
                    Text("意见只是参考，做什么由做饭的人定").font(.caption).foregroundStyle(Tone.inkFaint)
                    ForEach(list) { w in
                        WishCard(wish: w, plan: { planning = w }, dismiss: { dismissing = w })
                    }
                }
            }
            .padding(Space.page)
            .readableWidth()
            .animation(Motion.snappy, value: store.wishes)
        }
        .background(Tone.paper)
        .navigationTitle("想吃清单")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("提一个想吃的")
            }
        }
        .refreshable { await store.refreshFromServer() }
        .sheet(isPresented: $adding) { AddWishSheet() }
        .sheet(item: $planning) { w in PlanWishSheet(wishID: w.id) }
        .confirmationDialog(dismissing.map { L("不采纳「\(store.wishTitle($0))」？") } ?? "",
                            isPresented: Binding(get: { dismissing != nil }, set: { if !$0 { dismissing = nil } }),
                            titleVisibility: .visible) {
            Button("不采纳", role: .destructive) { if let w = dismissing { store.dismissWish(w.id) }; dismissing = nil }
            Button("取消", role: .cancel) { dismissing = nil }
        } message: {
            Text("从想吃清单拿掉，家人那边也不再显示。")
        }
    }
}

/// 想吃清单的入口：餐计划页顶上一行，写着有几条
struct WishListLink: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        NavigationLink(value: Route.wishes) {
            HStack(spacing: Space.s) {
                Image(systemName: "heart.text.square").font(.title3).foregroundStyle(Tone.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("想吃清单").font(.headline).foregroundStyle(Tone.ink)
                    Text(store.wishes.isEmpty ? L("想吃什么，写下来让家人投票") : L("\(store.wishes.count) 个还没排进餐计划"))
                        .font(.caption).foregroundStyle(Tone.inkSoft)
                }
                Spacer(minLength: Space.xs)
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Tone.inkFaint)
            }
            .padding(Space.m)
            .background(Tone.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}

struct WishCard: View {
    @Environment(AppStore.self) private var store
    let wish: MealWish
    let plan: () -> Void
    let dismiss: () -> Void
    @State private var expanded = false

    var body: some View {
        Card(padding: Space.m) {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(alignment: .top, spacing: Space.s) {
                    if let r = wish.recipeID.flatMap({ store.recipe($0) }) {
                        NavigationLink(value: Route.recipe(r.id)) { DishThumb(recipe: r, width: 56) }
                            .buttonStyle(PressableStyle())
                    } else {
                        FreeTextThumb(width: 56)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.wishTitle(wish)).font(.body.weight(.semibold)).foregroundStyle(Tone.ink).lineLimit(2)
                        HStack(spacing: 4) {
                            if let who = wish.proposedBy {
                                MemberAvatar(member: store.member(who), size: 15)
                                Text(who == store.meID ? L("我提的") : L("\(store.memberName(who))提的"))
                            }
                            if let target = store.wishTarget(wish) { Text(L("· 想\(target)吃")) }
                        }
                        .font(.caption).foregroundStyle(Tone.inkSoft)
                        HStack(spacing: 6) {
                            if wish.isPastTarget() { StatusBadge(text: L("日子过了"), tone: Tone.restock) }
                            if let last = wish.lastCookedOn {
                                Text(L("上次做：\(store.dayLabel(last))")).font(.caption2).foregroundStyle(Tone.inkFaint)
                            }
                        }
                    }
                    Spacer(minLength: Space.xs)
                    VoteLightView(light: wish.light, count: wish.reactions.count)
                        .accessibilityLabel(L("\(wish.light.label)，\(wish.reactions.count) 人投了票"))
                }
                ReactionBar(entry: wish.asEntry, expanded: $expanded) { store.voteWish(wish.id, $0) }
                HStack(spacing: Space.xs) {
                    Button(action: plan) { Label("排进餐计划", systemImage: "calendar.badge.plus") }
                        .buttonStyle(SmallPillButtonStyle(tone: Tone.accent))
                    Button(action: dismiss) { Label("不采纳", systemImage: "xmark") }
                        .buttonStyle(SmallPillButtonStyle(tone: Tone.inkSoft))
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

// MARK: - 提一个想吃的

struct AddWishSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var search = ""
    @State private var hasTarget = false
    @State private var day: Date = .now
    @State private var slot: MealSlot = .suggested()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("写一句，比如：想出去吃", text: $text)
                            .submitLabel(.done)
                            .onSubmit(addText)
                        Button("提", action: addText).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Section {
                    Toggle("写上想哪天哪顿吃", isOn: $hasTarget.animation())
                    if hasTarget {
                        DayPicker(day: $day)
                        MealPicker(meal: $slot)
                    }
                }
                Section(search.isEmpty ? "推荐" : "菜谱") {
                    ForEach(matches) { r in
                        Button { add(recipeID: r.id, text: nil) } label: {
                            HStack(spacing: Space.s) {
                                DishThumb(recipe: r, width: 44)
                                Text(r.name).foregroundStyle(Tone.ink)
                                Spacer()
                                Image(systemName: "plus").foregroundStyle(.tint)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Tone.paper)
            .searchable(text: $search, prompt: "搜索菜谱")
            .navigationTitle("想吃什么")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }

    /// 还没在清单里的菜谱，按名字搜；不搜时给几道推荐
    private var matches: [Recipe] {
        let wished = Set(store.wishes.compactMap(\.recipeID))
        // 推荐看的是家里的库存；没有推荐时（比如还没录库存）列出全部菜谱，不让这一栏空着
        let recommended = store.recommendations(for: .for(hasTarget ? slot : .suggested())).map(\.recipe)
        let pool = !search.isEmpty ? store.recipes.filter { $0.matchesTitle(search) }
                 : recommended.isEmpty ? store.recipes : recommended
        return Array(pool.filter { !wished.contains($0.id) }.prefix(search.isEmpty ? 12 : 40))
    }

    private func addText() {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        add(recipeID: nil, text: text)
    }

    private func add(recipeID: UUID?, text: String?) {
        if store.addWish(recipeID: recipeID, text: text, day: hasTarget ? day : nil, slot: hasTarget ? slot : nil) { dismiss() }
    }
}

// MARK: - 排进餐计划：选哪天、哪一顿

struct PlanWishSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let wishID: UUID
    @State private var day: Date = .now
    @State private var slot: MealSlot = .suggested()
    @State private var ready = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            if let w = store.wish(wishID) {
                HStack(spacing: Space.s) {
                    if let r = w.recipeID.flatMap({ store.recipe($0) }) { DishThumb(recipe: r, width: 72) } else { FreeTextThumb(width: 72) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("排进餐计划").eyebrow()
                        Text(store.wishTitle(w)).font(.title(.title3)).foregroundStyle(Tone.ink).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                DayPicker(day: $day)
                MealPicker(meal: $slot)
                Text(footnote(w)).font(.caption).foregroundStyle(Tone.inkSoft)
                Button {
                    if store.planWish(wishID, day: day, slot: slot) { dismiss() }
                } label: { Text("排进\(store.mealLabel(day, slot))") }
                    .buttonStyle(PrimaryButtonStyle())
            } else {
                EmptyStateView(art: .calm, title: L("这条想吃已经处理过了"))
            }
        }
        .padding(Space.page)
        .padding(.top, Space.xs)
        .presentationDetents([.height(420)])
        .presentationCornerRadius(Radius.card + 6)
        .presentationBackground(Tone.paper)
        .onAppear {
            guard !ready, let w = store.wish(wishID) else { return }
            ready = true
            // 写了想哪天哪顿吃就先选那个；日子过了的从今天选
            if let d = w.day, !w.isPastTarget() { day = d }
            if let s = w.slot { slot = s }
        }
    }

    private func footnote(_ w: MealWish) -> String {
        let label = store.mealLabel(day, slot)
        let existing = store.meals(on: day).contains { $0.slot == slot && $0.status != .skipped }
        let votes = w.reactions.isEmpty ? "" : L("家人的投票会一起带过去。")
        return (existing ? L("加到已经安排的\(label)里。") : L("新建\(label)。")) + votes
    }
}
