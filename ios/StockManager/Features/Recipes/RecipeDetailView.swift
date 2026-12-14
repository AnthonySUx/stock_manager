import SwiftUI

struct RecipeDetailView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let recipeID: UUID
    @State private var confirmDelete = false
    @State private var titleShown = false
    @State private var original: Recipe?
    @State private var showingOriginal = false
    @State private var originalFailed = false
    @State private var detailFailed = false
    @State private var detailRetry = 0
    @Environment(\.horizontalSizeClass) private var hSize

    /// 大图高度跟屏幕走：大屏约 380，SE 这类小屏收到 300 左右，保证首屏能看到「开始烹饪」
    private var heroHeight: CGFloat {
        let h = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.bounds.height ?? 844
        return hSize == .regular ? 420 : min(380, max(280, h * 0.44))
    }

    var body: some View {
        Group {
            if let localized = store.recipe(recipeID) {
                if !store.recipeNeedsServerDetails(recipeID) || store.recipeListLocale == store.language.serverLocale {
                    detail(original ?? localized, localized: localized)
                } else if detailFailed {
                    VStack(spacing: Space.s) {
                        Text("无法加载菜谱详情").foregroundStyle(Tone.inkSoft)
                        Button("重试") { detailRetry += 1 }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Tone.paper)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Tone.paper)
                }
            } else {
                EmptyStateView(art: .book, title: L("这道菜谱已被删除"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Tone.paper)
            }
        }
        .task(id: [store.recipeLocaleRevision, detailRetry]) {
            detailFailed = false
            let loaded = await store.loadRecipeDetail(recipeID)
            if !Task.isCancelled { detailFailed = !loaded }
        }
        .onChange(of: store.recipeLocaleRevision) {
            original = nil
            showingOriginal = false
            originalFailed = false
        }
        .task(id: showingOriginal) {
            guard showingOriginal else { return }
            do {
                original = try await store.fetchOriginalRecipe(recipeID)
            } catch {
                guard !Task.isCancelled else { return }
                originalFailed = true
                showingOriginal = false
            }
        }
    }

    private func detail(_ r: Recipe, localized: Recipe) -> some View {
        let e = store.evaluate(r)
        let localizedEvaluation = original == nil ? e : store.evaluate(localized)
        return ScrollView {
            VStack(spacing: 0) {
                // 通栏大图：铺到状态栏下面，下拉时放大，上滑时轻微视差
                HeroPhoto(recipe: r, height: heroHeight) { titleShown = $0 }
                VStack(alignment: .leading, spacing: Space.section) {
                    hero(r, e, localized: localizedEvaluation)
                    ingredients(e, localized: localizedEvaluation)
                    tools(e)
                    steps(r)
                    meta(r)
                }
                .padding(.horizontal, Space.page)
                .padding(.top, Space.l)
                .padding(.bottom, 48)
                .readableWidth()
                .frame(maxWidth: .infinity)
                // 内容像一张纸从图上升起来：顶部大圆角压住图片底边
                .background(alignment: .top) {
                    UnevenRoundedRectangle(topLeadingRadius: Radius.card + 6, topTrailingRadius: Radius.card + 6, style: .continuous)
                        .fill(Tone.paper)
                        .shadow(color: Tone.shadow.opacity(0.10), radius: 16, y: -6)
                }
                .padding(.top, -(Radius.card + 6))
            }
        }
        .background(Tone.paper)
        .ignoresSafeArea(edges: .top)
        .modifier(HideTopScrollEdge(hidden: !titleShown))
        .zoomDestination(r.id)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // 菜名只在大标题滑出屏幕后才出现在导航栏，避免同屏两个菜名
            ToolbarItem(placement: .principal) {
                Text(r.name).font(.headline).foregroundStyle(Tone.ink).lineLimit(1)
                    .opacity(titleShown ? 1 : 0)
                    .offset(y: titleShown ? 0 : 6)
                    .animation(Motion.snappy, value: titleShown)
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button { store.sheet = .recipeEditor(.edit(r.id)) } label: { Label("编辑", systemImage: "pencil") }
                    Button { store.sheet = .recipeEditor(.fork(r.id)) } label: { Label("复刻一份我的版本", systemImage: "doc.on.doc") }
                    if !store.otherSpaces.isEmpty {
                        Menu {
                            ForEach(store.otherSpaces) { space in
                                Button(space.isPersonal ? L("\(space.name)（个人）") : space.name) {
                                    Task { await store.copyRecipe(r.id, to: space) }
                                }
                            }
                        } label: { Label("复制到…", systemImage: "square.on.square") }
                    }
                    Divider()
                    Button(role: .destructive) { confirmDelete = true } label: { Label("删除", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("更多操作")
            }
        }
        .confirmationDialog("删除「\(r.name)」？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if store.commit("删除菜谱", toast: nil, { store.deleteRecipe(r.id) }) { dismiss() }
            }
        } message: {
            if let hint = store.restorableHint { Text(hint) }
        }
    }

    // MARK: Hero — 封面 + 菜名 + 三个数字 + 备齐进度 + 「开始烹饪」

    private func hero(_ r: Recipe, _ e: RecipeEval, localized: RecipeEval) -> some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(alignment: .top, spacing: Space.s) {
                    VStack(alignment: .leading, spacing: 6) {
                        if !r.category.isEmpty { Text(r.displayCategory).eyebrow(Tone.accent) }
                        Text(r.name)
                            .font(.display(.largeTitle))
                            .tracking(-0.6)
                            .foregroundStyle(Tone.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        if let title = r.originalName {
                            Text(title).font(.subheadline).foregroundStyle(Tone.inkSoft)
                        }
                        if let translation = r.translation, translation.machine && !translation.reviewed {
                            Text("机器翻译")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Tone.inkSoft)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Tone.wash, in: Capsule())
                        }
                    }
                    Spacer(minLength: 0)
                    // 收藏：菜名旁一颗直接可点的心形
                    FavoriteButton(recipe: localized.recipe, size: 46, onCover: true)
                }
                if localized.recipe.translation != nil { translationToggle }
                HStack(spacing: Space.xl) {
                    stat("\(r.minutes)", L("分钟"))
                    stat("\(r.servings)", servingLabel(r.servings))
                    stat(LD(r.difficulty), L("难度"), isText: true)
                }
            }

            let extra = e.reasons.filter { [.substitute, .recent, .tool].contains($0.kind) }
            if !extra.isEmpty { ReasonChips(reasons: extra) }

            if !e.expiringNames.isEmpty {
                VStack(alignment: .leading, spacing: Space.xs) {
                    ForEach(expiringItems(e), id: \.id) { UsesRow(item: $0) }
                }
            }

            VStack(spacing: Space.xs) {
                Button { store.sheet = .cook(r.id, store.activeMenu.first { $0.recipeID == r.id }?.id) } label: {
                    Label("开始烹饪", systemImage: "flame.fill")
                }
                .buttonStyle(PrimaryButtonStyle())
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.xs) { menuActions(localized.recipe, localized, singleLine: true) }
                    VStack(spacing: Space.xs) { menuActions(localized.recipe, localized, singleLine: false) }
                }
            }
        }
    }

    private var translationToggle: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            if showingOriginal && original == nil {
                ProgressView("正在加载原文…").font(.subheadline)
            } else {
                Button {
                    originalFailed = false
                    original = nil
                    showingOriginal.toggle()
                } label: {
                    Label(original == nil ? L("查看原文") : L("查看译文"), systemImage: "translate")
                }
                .buttonStyle(SmallPillButtonStyle(tone: Tone.accent))
            }
            if originalFailed {
                Text("无法加载原文，请重试。")
                    .font(.caption)
                    .foregroundStyle(Tone.expired)
            }
        }
    }

    @ViewBuilder
    private func menuActions(_ recipe: Recipe, _ evaluation: RecipeEval, singleLine: Bool) -> some View {
        // 收窄横排按钮的内容留白，保留原胶囊高度及两端对齐。
        let labelInset: CGFloat = singleLine ? -Space.s : 0
        Button { store.toggleMenu(recipe.id, origin: .library) } label: {
            Label(store.meal(of: recipe.id).map { L("已在\($0.title)") } ?? L("加入餐计划"), systemImage: store.isOnMenu(recipe.id) ? "checkmark" : "text.badge.plus")
                .fixedSize(horizontal: singleLine, vertical: false)
                .padding(.horizontal, labelInset)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(SoftButtonStyle(fullWidth: true))
        .accessibilityHint(store.isOnMenu(recipe.id) ? L("再点一下取消加入") : "")
        if !evaluation.missing.isEmpty {
            Button { addMissing(recipe, evaluation) } label: {
                Label("缺的加入清单", systemImage: "cart.badge.plus")
                    .fixedSize(horizontal: singleLine, vertical: false)
                    .padding(.horizontal, labelInset)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(SoftButtonStyle(fullWidth: true))
        }
    }

    private func stat(_ value: String, _ label: String, isText: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(isText ? .title(.title3) : .data(.title2)).foregroundStyle(Tone.ink)
            Text(label).eyebrow()
        }
        .accessibilityElement(children: .combine)
    }

    private func expiringItems(_ e: RecipeEval) -> [InventoryItem] {
        var seen = Set<UUID>()
        return e.checks.compactMap { c in
            guard c.usesExpiring, let it = c.alternatives.first(where: { store.isExpiringSoon($0.item) })?.item, !seen.contains(it.id) else { return nil }
            seen.insert(it.id); return it
        }
    }

    // MARK: Ingredients — 计数口径：列出的每一样都算，备齐 = 家里有（够量或单位不同待确认）

    private func ingredients(_ e: RecipeEval, localized: RecipeEval) -> some View {
        let shoppingChecks = Dictionary(uniqueKeysWithValues: localized.checks.map { ($0.id, $0) })
        let have = e.checks.filter(\.isInStock).count
        return VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .firstTextBaseline) {
                Text("食材").font(.title(.title2)).foregroundStyle(Tone.ink)
                Spacer()
                let available = Text("\(have)").font(.data(.title3)).foregroundColor(Tone.ink)
                Text("\(available)/\(e.checks.count) 样在家")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Tone.inkSoft)
                    .contentTransition(.numericText(value: Double(have)))
            }
            SegmentBar(total: e.checks.count, filled: have, tone: e.canMake ? Tone.fresh : Tone.restock)
            Card(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(e.checks.enumerated()), id: \.element.id) { idx, c in
                        IngredientCheckRow(check: c, shoppingCheck: shoppingChecks[c.id] ?? c,
                                           recipeName: localized.recipe.name)
                        if idx < e.checks.count - 1 { RowDivider(inset: 48) }
                    }
                }
                .padding(.vertical, Space.xxs)
            }
        }
    }

    private func tools(_ e: RecipeEval) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("厨具").font(.title(.title2)).foregroundStyle(Tone.ink)
            if !store.cookwareConfigured {
                Button { store.sheet = .addCookware } label: { Label("添加我的厨具", systemImage: "plus") }
                    .buttonStyle(SoftButtonStyle())
            }
            if e.tools.isEmpty {
                Text("无").font(.subheadline).foregroundStyle(Tone.inkSoft)
            } else {
                FlowLayout(spacing: Space.xs) {
                    ForEach(e.tools) { t in toolChip(t) }
                }
            }
        }
    }

    /// 厨具：有 = 实心墨色，缺 = 暖色描边，未设置 = 灰；“非必需”用虚线
    private func toolChip(_ t: ToolCheck) -> some View {
        let tone: Color = t.have == false ? Tone.expired : (t.have == true ? Tone.ink : Tone.inkSoft)
        return HStack(spacing: 6) {
            Image(systemName: t.have == false ? "xmark" : (t.have == true ? "checkmark" : "questionmark"))
                .font(.caption2.weight(.bold))
            Text(t.tool.name)
            if !t.tool.isKey { Text("可选").font(.caption2).foregroundStyle(Tone.inkFaint) }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(tone)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Tone.card, in: Capsule())
        .overlay(Capsule().strokeBorder(tone.opacity(t.have == false ? 0.6 : 0.15), style: StrokeStyle(lineWidth: 1, dash: t.tool.isKey ? [] : [3, 3])))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(t.tool.name)，\(t.have == nil ? "未设置" : (t.have! ? "我有" : "我缺"))\(t.tool.isKey ? "" : "，非必需")")
    }

    private func steps(_ r: Recipe) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("步骤").font(.title(.title2)).foregroundStyle(Tone.ink)
            VStack(alignment: .leading, spacing: Space.l) {
                ForEach(Array(r.steps.enumerated()), id: \.element.id) { idx, s in
                    HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                        Text(String(format: "%02d", idx + 1))
                            .font(.data(.title3))
                            .foregroundStyle(.tint)
                            .frame(width: 32, alignment: .leading)
                        Text(s.text).font(.body).foregroundStyle(Tone.ink).lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !r.note.isEmpty {
                HStack(alignment: .top, spacing: Space.s) {
                    Rectangle().fill(.tint).frame(width: 2.5).clipShape(Capsule())
                    Text(r.note).font(.callout).foregroundStyle(Tone.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 元信息弱化放在最后
    private func meta(_ r: Recipe) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                Text(r.displaySourceTitle + (forkSource(r).map { L(" · 复刻自「\($0)」") } ?? ""))
                if let by = r.createdBy, let m = store.member(by) { Text("\(m.name) · \(r.createdAt.monthDay)") }
                Text(([r.displayCategory] + r.tastes).joined(separator: " · "))
                if let o = r.origin {
                    Text(o.displayAttribution)
                }
            }
            .font(.caption)
            .foregroundStyle(Tone.inkFaint)
            if let link = r.origin?.url.flatMap(URL.init(string:)) {
                Link(destination: link) { Label("打开来源网页", systemImage: "arrow.up.right.square") }
                    .font(.caption.weight(.semibold))
                    .padding(.top, 2)
            }
        }
    }

    /// 服务器上的复刻只记了原菜谱的 id（"#12"）：能找到就显示菜名
    private func forkSource(_ r: Recipe) -> String? {
        guard let f = r.forkedFrom else { return nil }
        if f.hasPrefix("#"), let id = Int(f.dropFirst()) {
            return store.recipe(RemoteID.uuid(.recipe, id))?.name ?? L("另一道菜谱")
        }
        return f
    }

    private func addMissing(_ r: Recipe, _ e: RecipeEval) {
        var added = 0, skipped = 0
        for c in e.missing {
            let ingredient = c.ingredient
            if store.addToShopping(name: ingredient.name, qty: c.missingQty, unit: ingredient.unit,
                                   source: .recipeGap(r.name), silent: true, sourceName: ingredient.sourceName,
                                   unitSource: ingredient.unitSource) {
                added += 1
            } else {
                skipped += 1
            }
        }
        if added > 0 { store.showSaveToast(L("已加入 \(added) 样") + (skipped > 0 ? L("，\(skipped) 样已在清单") : ""), symbol: "cart.badge.plus") }
        else if skipped > 0 { store.showToast(L("缺的食材都已经在清单里了"), symbol: "info.circle") }
    }
}

struct IngredientCheckRow: View {
    @Environment(AppStore.self) private var store
    let check: IngredientCheck
    let shoppingCheck: IngredientCheck
    let recipeName: String

    var body: some View {
        let ing = check.ingredient
        HStack(alignment: .top, spacing: Space.s) {
            Image(systemName: icon).foregroundStyle(tone).font(.body.weight(.semibold)).frame(width: 22).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(ing.name).font(.body.weight(.semibold)).foregroundStyle(check.isInStock ? Tone.ink : Tone.inkSoft)
                    if ing.optional { Text("可选").font(.caption2.weight(.semibold)).foregroundStyle(Tone.inkFaint) }
                    Spacer(minLength: 4)
                    Text(ing.quantityText()).font(.subheadline).monospacedDigit().foregroundStyle(Tone.inkSoft)
                }
                if let line = detail {
                    Text(line.text).font(.caption).foregroundStyle(line.tone).fixedSize(horizontal: false, vertical: true)
                }
            }
            if shoppingCheck.countsAsMissing || (shoppingCheck.ingredient.optional && !shoppingCheck.isInStock) {
                let shoppingIngredient = shoppingCheck.ingredient
                let pending = store.pendingShopping(named: shoppingIngredient.matchName) != nil
                Button {
                    store.addToShopping(name: shoppingIngredient.name, qty: shoppingCheck.missingQty,
                                        unit: shoppingIngredient.unit, source: .recipeGap(recipeName),
                                        sourceName: shoppingIngredient.sourceName, unitSource: shoppingIngredient.unitSource)
                } label: {
                    Image(systemName: pending ? "checkmark" : "cart.badge.plus")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(SmallPillButtonStyle(tone: pending ? Tone.inkFaint : Tone.restock))
                .disabled(pending)
                .accessibilityLabel(pending ? L("\(shoppingIngredient.name) 已在购物清单")
                               : L("把 \(shoppingIngredient.name) 加入购物清单"))
            }
        }
        .padding(.horizontal, Space.m).padding(.vertical, Space.s)
    }

    /// 每行只给一条最重要的补充：快过期 > 替代 > 缺多少 > 有多少
    private var detail: (text: String, tone: Color)? {
        if check.usesExpiring, let b = check.alternatives.first(where: { store.isExpiringSoon($0.item) }) {
            return ("\(b.item.name) \(store.expiryLabel(b.item) ?? "")", Tone.urgent)
        }
        if let b = check.best, b.fit != .exact, check.satisfied, check.isInStock {
            return (L("用\(b.item.name) · \(b.note)"), Tone.soon)
        }
        if case .missing = check.state, let alt = check.alternatives.first {
            return (L("只有\(alt.item.name) · \(alt.note)"), Tone.inkSoft)
        }
        if case .missing = check.state, check.ingredient.optional { return nil }
        return (check.statusText, tone)
    }

    private var icon: String {
        switch check.state {
        case .enough: return "checkmark.circle.fill"
        case .unitMismatch: return "checkmark.circle"
        case .partial: return "circle.lefthalf.filled"
        case .missing: return check.ingredient.optional ? "circle.dashed" : "circle"
        case .expiredOnly: return "exclamationmark.circle"
        }
    }
    private var tone: Color {
        switch check.state {
        case .enough: return Tone.fresh
        case .unitMismatch: return Tone.soon
        case .partial: return Tone.restock
        case .missing: return check.ingredient.optional ? Tone.inkFaint : Tone.restock
        case .expiredOnly: return Tone.expired
        }
    }
}

extension IngredientCheck {
    /// 家里有这样东西（够量，或单位不同待做时确认）。食材计数“x/y 样在家”按它算，y = 列出的全部食材。
    var isInStock: Bool {
        switch state {
        case .enough, .unitMismatch: return true
        default: return false
        }
    }
}


// MARK: - 通栏大图

private struct HeroPhoto: View {
    let recipe: Recipe
    let height: CGFloat
    let onTitleVisibility: (Bool) -> Void
    @State private var settled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let minY = geo.frame(in: .scrollView).minY
            // 下拉（minY > 0）：图片向上铺满并放大；上滑：以一半速度移动，形成视差
            let stretch = max(0, minY)
            DishArtwork(recipe: recipe)
                // 进入时照片从 1.08 缓缓落到 1（像镜头对焦），之后不再动
                .scaleEffect(settled || reduceMotion ? 1 : 1.08)
                .frame(width: geo.size.width, height: height + stretch)
                .clipped()
                .overlay(alignment: .top) {
                    // 顶部一层很淡的暗角，让状态栏和返回按钮在亮色图片上也看得清
                    LinearGradient(colors: [.black.opacity(0.28), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 140)
                }
                .offset(y: minY > 0 ? -minY : -minY * 0.45)
                .onChange(of: minY < -(height - 150)) { _, v in onTitleVisibility(v) }
        }
        .onAppear { withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 1.1)) { settled = true } }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// iOS 26 的滚动边缘模糊会把通栏图顶部糊掉：详情页自己处理顶部，不用系统的那层
/// 图滑出屏幕后再交还给系统模糊，正文不会和状态栏、返回按钮叠在一起
private struct HideTopScrollEdge: ViewModifier {
    let hidden: Bool
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(hidden, for: .top)
        } else {
            content
        }
    }
}
