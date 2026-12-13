import SwiftUI

struct RecipeFilter: Equatable {
    var sources: Set<RecipeSource> = []
    var categories: Set<String> = []
    var favoritesOnly = false
    var cookableWithMyTools = false
    var isEmpty: Bool { sources.isEmpty && categories.isEmpty && !favoritesOnly && !cookableWithMyTools }
    var count: Int { sources.count + categories.count + (favoritesOnly ? 1 : 0) + (cookableWithMyTools ? 1 : 0) }
}

struct RecipesView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Group {
            switch store.recipeSegment {
            case .library: RecipeLibraryView().transition(.opacity)
            case .explore: ExploreView().transition(.opacity)
            }
        }
        .animation(Motion.smooth, value: store.recipeSegment)
        .safeAreaInset(edge: .top, spacing: 0) {
            CapsuleSegment(selection: $store.recipeSegment, options: RecipeSegment.allCases) { $0.title }
                .padding(.horizontal, Space.page)
                .padding(.vertical, Space.xs)
                .readableWidth(420)
                .background(Tone.paper)
        }
        .navigationTitle("菜谱")
        // 粗体大标题放在导航栏左侧（分段控件钉在下面，系统大标题会和它打架）
        .toolbarTitleDisplayMode(.inlineLarge)
    }
}

/// 胶囊分段控件：选中块平滑滑动
struct CapsuleSegment<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let title: (T) -> String
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { o in
                let on = o == selection
                Button { withAnimation(Motion.snappy) { selection = o } } label: {
                    Text(title(o))
                        .font(.subheadline.weight(on ? .semibold : .medium))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(on ? Tone.ink : Tone.inkSoft)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background {
                            if on {
                                Capsule().fill(Tone.card)
                                    .shadow(color: Tone.shadow.opacity(0.08), radius: 6, y: 2)
                                    .matchedGeometryEffect(id: "seg", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Tone.wash, in: Capsule())
    }
}

// MARK: - Library

struct RecipeLibraryView: View {
    @Environment(AppStore.self) private var store
    @State private var search = ""
    @State private var filter = RecipeFilter()
    @State private var showFilter = false

    var body: some View {
        let list = filtered
        LoadGate(key: "recipes") {
            List {
                if !filter.isEmpty { chips }
                if list.isEmpty {
                    EmptyStateView(art: search.isEmpty ? .book : .search, title: search.isEmpty ? L("没有符合条件的菜谱") : L("没找到「\(search)」"),
                                   actionTitle: L("新建菜谱")) { store.sheet = .recipeEditor(.new) }
                        .frame(maxWidth: .infinity).listRowBackground(Color.clear)
                }
                ForEach(list) { e in
                    NavigationLink(value: Route.recipe(e.recipe.id)) { RecipeRow(eval: e) }
                        .listRowBackground(Tone.card)
                        .listRowSeparatorTint(Tone.hairline)
                        .swipeActions(edge: .leading) {
                            Button { store.toggleFavorite(e.recipe.id) } label: {
                                Label(e.recipe.favorite ? L("取消收藏") : L("收藏"), systemImage: e.recipe.favorite ? "heart.slash" : "heart")
                            }
                            .tint(Tone.expired)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { _ = store.commit("删除菜谱", toast: nil) { store.deleteRecipe(e.recipe.id) } } label: { Label(L("删除"), systemImage: "trash") }
                            Button { store.sheet = .recipeEditor(.fork(e.recipe.id)) } label: { Label("复刻", systemImage: "doc.on.doc") }
                                .tint(Tone.restock)
                        }
                }
            }
            .paperBackground()
            .readableListWidth()
            .animation(Motion.snappy, value: list.map(\.id))
        }
        .searchable(text: $search, prompt: "菜名或食材")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { showFilter = true } label: {
                    Image(systemName: filter.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel(filter.isEmpty ? L("筛选") : L("筛选，已选 \(filter.count) 项"))
                Button { store.sheet = .recipeEditor(.new) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("新建菜谱")
            }
        }
        .sheet(isPresented: $showFilter) { RecipeFilterSheet(applied: $filter) }
    }

    private var filtered: [RecipeEval] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return store.recipes.map(store.evaluate).filter { e in
            let r = e.recipe
            if !r.matchesTitle(q) && !r.ingredients.contains(where: {
                $0.name.localizedCaseInsensitiveContains(q) || $0.matchName.localizedCaseInsensitiveContains(q) ||
                    store.ingredientMatcher.canonical($0).base == store.ingredientMatcher.canonical(q).base
            }) { return false }
            if !filter.sources.isEmpty && !filter.sources.contains(r.source) { return false }
            if !filter.categories.isEmpty && !filter.categories.contains(r.category) { return false }
            if filter.favoritesOnly && !r.favorite { return false }
            if filter.cookableWithMyTools && !e.missingKeyTools.isEmpty { return false }
            return true
        }
        .sorted { a, b in a.recipe.favorite != b.recipe.favorite ? a.recipe.favorite : a.recipe.name < b.recipe.name }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(filter.sources), id: \.self) { s in FilterChip(text: s.title) { filter.sources.remove(s) } }
                ForEach(Array(filter.categories), id: \.self) { c in FilterChip(text: LD(c)) { filter.categories.remove(c) } }
                if filter.favoritesOnly { FilterChip(text: L("仅收藏")) { filter.favoritesOnly = false } }
                if filter.cookableWithMyTools { FilterChip(text: L("现有厨具能做")) { filter.cookableWithMyTools = false } }
            }
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
    }
}

struct RecipeRow: View {
    @Environment(AppStore.self) private var store
    let eval: RecipeEval
    var body: some View {
        let r = eval.recipe
        // 第八轮放大一档：封面 120 宽、菜名 title3、用时/分类/状态都到正文字号；右侧一颗直接可点的收藏心形
        HStack(spacing: Space.s) {
            DishThumb(recipe: r, width: 104)
                .zoomSource(r.id)
            VStack(alignment: .leading, spacing: 7) {
                Text(r.name).font(.title3.weight(.semibold)).foregroundStyle(Tone.ink).lineLimit(2)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(r.minutes)").font(.data(.body)).foregroundStyle(Tone.ink)
                    Text("分钟").font(.body).foregroundStyle(Tone.inkSoft)
                }
                HStack(spacing: 6) {
                    Circle().fill(tone).frame(width: 8, height: 8)
                    Text(!eval.expiringNames.isEmpty && eval.canMake ? L("能用掉快过期的") : eval.headline)
                        .font(.body).foregroundStyle(Tone.inkSoft).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            FavoriteButton(recipe: r, size: 36)
        }
        .padding(.vertical, 10)
    }
    private var tone: Color {
        if !eval.missingKeyTools.isEmpty { return Tone.expired }
        if eval.canMake { return eval.expiringNames.isEmpty ? Tone.fresh : Tone.urgent }
        return Tone.restock
    }
}

/// 收藏：心形，点一下收藏 / 取消，空心和实心一眼分得清
struct FavoriteButton: View {
    @Environment(AppStore.self) private var store
    let recipe: Recipe
    var size: CGFloat = 44
    var onCover = false

    var body: some View {
        let on = recipe.favorite
        Button {
            store.toggleFavorite(recipe.id)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } label: {
            Image(systemName: on ? "heart.fill" : "heart")
                .font(.system(size: size * 0.44, weight: .medium))
                // 收藏用主色而不是“过期红”：心形是偏好，不是警告
                .foregroundStyle(on ? Tone.accent : (onCover ? Tone.ink : Tone.inkFaint))
                .symbolEffect(.bounce, value: on)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size)
                .background {
                    if onCover { Circle().fill(on ? Tone.accent.opacity(0.12) : Tone.wash) }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(on ? L("已收藏，点一下取消") : L("收藏"))
    }
}

struct RecipeFilterSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Binding var applied: RecipeFilter
    @State private var draft = RecipeFilter()

    private func sourceTitle(_ source: RecipeSource) -> String {
        if source == .howToCook, store.recipes.contains(where: { $0.source == source && $0.sampleScene != nil }) {
            return L("内置示例菜谱")
        }
        return source.title
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("来源") {
                    FlowLayout(spacing: 8) {
                        ForEach(RecipeSource.allCases) { s in
                            SelectChip(text: sourceTitle(s), selected: draft.sources.contains(s)) {
                                if draft.sources.contains(s) { draft.sources.remove(s) } else { draft.sources.insert(s) }
                            }
                        }
                    }.padding(.vertical, 4)
                }
                Section("分类") {
                    FlowLayout(spacing: 8) {
                        ForEach(store.recipeCategories, id: \.self) { c in
                            SelectChip(text: LD(c), selected: draft.categories.contains(c)) {
                                if draft.categories.contains(c) { draft.categories.remove(c) } else { draft.categories.insert(c) }
                            }
                        }
                    }.padding(.vertical, 4)
                }
                Section {
                    Toggle("仅收藏", isOn: $draft.favoritesOnly)
                    Toggle("只看现有厨具能做的", isOn: $draft.cookableWithMyTools)
                        .disabled(!store.cookwareConfigured)
                }
            }
            .paperBackground()
            .navigationTitle("筛选菜谱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("应用") { applied = draft; dismiss() }.fontWeight(.semibold) }
                ToolbarItem(placement: .bottomBar) { Button("重置") { draft = RecipeFilter() }.disabled(draft.isEmpty) }
            }
        }
        .onAppear { draft = applied }
    }
}
