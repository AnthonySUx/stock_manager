import SwiftUI

struct HomeView: View {
    @Environment(AppStore.self) private var store
    /// 首页「添加家里的厨具」点了 × 就不再出现（只记在这台设备上）
    @AppStorage("cookwareReminderDismissed") private var cookwareReminderDismissed = false

    var body: some View {
        LoadGate(key: "home") {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Space.section) {
                    VStack(alignment: .leading, spacing: Space.l) {
                        HomeHeader().reveal(0)
                        ContinueSection().id("continue")
                        PantryPulse().reveal(1)
                        if !store.cookwareConfigured && !cookwareReminderDismissed { CookwareReminderCard { cookwareReminderDismissed = true }.reveal(2) }
                    }
                    // 顺序固定（#215）：今日菜单在上、今天能做什么在下，不随正在看的餐次或菜单内容换位置。
                    // 这一餐还没菜时，推荐放在菜单卡里面（MealPage），不挪整块
                    TodayMenuSection().reveal(2).id("menu")
                    TodayHero().reveal(3).id("recs")
                    NeedsHandlingSection().reveal(4).id("handle")
                    UrgentSection().reveal(4).id("urgent")
                    RestockPreview().reveal(5).id("restock")
                    FamilyPulse().reveal(6).id("family")
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
                .padding(.horizontal, Space.page)
                .padding(.top, Space.xs)
                .padding(.bottom, 48)
                .readableWidth()
            }
            .background(Tone.paper)
            // 连服务器时下拉刷新
            .refreshable {
                guard store.isServerMode else { return }
                async let jobs: Void = store.refreshIntakeJobs()
                await store.refreshFromServer()
                await jobs
            }
            .animation(Motion.snappy, value: store.menu)
            .animation(Motion.snappy, value: store.suggestions.map(\.id))
            .onAppear {
                // 截图 / 演示用：-homeAnchor recs 直接停在某个区块
                if let a = store.demoHomeAnchor {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { proxy.scrollTo(a, anchor: .top) }
                }
            }
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { store.sheet = .memberPicker } label: { MemberAvatar(member: store.me, size: 32) }
                    .accessibilityLabel(store.isServerMode ? L("切换账号，当前：\(store.signedInAccount?.displayName ?? "")") : L("切换家庭成员，当前：\(store.me?.name ?? "")"))
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { store.sheet = .addShopping(nil) } label: { Image(systemName: "cart.badge.plus") }
                    .accessibilityLabel("加购物项")
                Button { store.sheet = .addItem(nil) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("加库存")
            }
        }
    }
}

// MARK: - Header：日期眉题 + 粗大问候

private struct HomeHeader: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(AppStore.self) private var store
    var greeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<11: return L("早上好")
        case 11..<14: return L("中午好")
        case 14..<18: return L("下午好")
        default: return L("晚上好")
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(Date().monthDayWeek) · \(store.family?.name ?? "")").eyebrow()
            Text("\(greeting)，\(store.me?.name ?? "")")
                .font(.display(.largeTitle))
                .tracking(-0.6)
                .foregroundStyle(Tone.ink)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
                .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Pantry pulse：一个主数字 + 一条按状态分段的库存条 + 四个可点的分项
// 口径：已过期 / 即将过期 / 待补货 / 正常 四类互斥（store.status），分段条和分项用同一套；
// 每格数字 = 点进去那个列表的条数，格子标签 = 列表标题。整卡点开库存页，不展示库存总数。

extension AppStore {
    var attentionStock: [InventoryItem] {
        items.filter {
            let state = status($0)
            return state == .expired || state == .expiringSoon
        }.sorted { urgencyRank($0) < urgencyRank($1) }
    }
}

struct AttentionStockView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        List(store.attentionStock) { item in
            NavigationLink(value: Route.item(item.id)) { InventoryRow(item: item) }
        }
        .navigationTitle(L("已过期或即将到期"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.refreshFromServer() }
    }
}

func pulseWidths(_ counts: [Int], available: CGFloat) -> [CGFloat] {
    let visible = CGFloat(counts.filter { $0 > 0 }.count)
    guard visible > 0 else { return counts.map { _ in 0 } }
    let minimum = min(6, max(0, available) / visible)
    let remaining = max(0, available - minimum * visible)
    let total = counts.reduce(CGFloat.zero) { $0 + CGFloat(max(0, $1)) }
    return counts.map { $0 > 0 ? minimum + remaining * CGFloat($0) / total : 0 }
}

private struct PantryPulse: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var grown = false

    private let cells = StatusFilter.allCases

    var body: some View {
        let attention = store.attentionStock.count
        Card(padding: 0) {
            // 收紧一档：主数字 52、行距 16，首屏能多露出今日菜单
            VStack(alignment: .leading, spacing: Space.m) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .lastTextBaseline, spacing: Space.xs) {
                        attentionHeadline(attention).fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        inventoryLink(showTitle: true).fixedSize()
                    }
                    HStack(alignment: .lastTextBaseline, spacing: Space.xs) {
                        attentionHeadline(attention).fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        inventoryLink(showTitle: false)
                    }
                    VStack(alignment: .trailing, spacing: Space.xxs) {
                        attentionHeadline(attention)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        inventoryLink(showTitle: true)
                    }
                }

                distribution

                Group {
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: Space.s) { ForEach(cells) { cell($0) } }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: Space.s) {
                                ForEach(cells) {
                                    cell($0)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            LazyVGrid(columns: [
                                GridItem(.flexible(), spacing: Space.s, alignment: .leading),
                                GridItem(.flexible(), alignment: .leading)
                            ], alignment: .leading, spacing: Space.s) {
                                ForEach(cells) { cell($0) }
                            }
                        }
                    }
                }
            }
            .padding(Space.l)
            // 背景只接收未被数字或分项链接处理的点击。
            .background {
                Button { store.selectedTab = .inventory } label: {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("打开库存"))
            }
        }
        .onAppear { withAnimation(Motion.grow.delay(0.15)) { grown = true } }
    }

    private func attentionHeadline(_ count: Int) -> some View {
        let suffix = count == 1 ? L("样已过期或即将到期（单件）") : L("样已过期或即将到期")
        return NavigationLink(value: Route.attentionStock) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(alignment: .lastTextBaseline, spacing: Space.xs))
            layout {
                CountUp(value: count)
                    .bigNumber(52)
                    .foregroundStyle(count > 0 ? Tone.expired : Tone.ink)
                    .fixedSize(horizontal: true, vertical: false)
                Text(suffix)
                    .font(.headline)
                    .foregroundStyle(Tone.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(count) \(suffix)"))
    }

    private func inventoryLink(showTitle: Bool) -> some View {
        HStack(spacing: 2) {
            if showTitle { Text("库存").lineLimit(1) }
            Image(systemName: "chevron.right").font(.caption2.weight(.bold))
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Tone.inkSoft)
    }

    /// 四段互斥，段长按件数占比
    private var distribution: some View {
        let parts = cells.map { ($0, store.count($0)) }
        let shown = parts.filter { $0.1 > 0 }
        return GeometryReader { geo in
            let gap = min(2, geo.size.width / CGFloat(max(1, shown.count)))
            let w = geo.size.width - CGFloat(max(0, shown.count - 1)) * gap
            let widths = pulseWidths(shown.map { $0.1 }, available: w)
            HStack(spacing: gap) {
                ForEach(shown.indices, id: \.self) { i in
                    Capsule().fill(shown[i].0.tone)
                        .frame(width: grown ? widths[i] : min(6, widths[i]))
                }
            }
            .frame(width: geo.size.width, alignment: .leading)
        }
        .frame(height: 10)
        .accessibilityHidden(true)
    }

    private func cell(_ s: StatusFilter) -> some View {
        let n = store.count(s)
        return NavigationLink(value: Route.inventoryList(s)) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(n)")
                    .font(.data(.title2))
                    .foregroundStyle(Tone.ink)
                    .contentTransition(.numericText(value: Double(n)))
                HStack(spacing: 5) {
                    Circle().fill(s.tone).frame(width: 6, height: 6)
                    Text(s.title).font(.caption.weight(.medium)).foregroundStyle(Tone.inkSoft).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("\(s.title) \(n) 项")
    }
}

// MARK: - Cookware reminder（一行，不解释）

private struct CookwareReminderCard: View {
    @Environment(AppStore.self) private var store
    let dismiss: () -> Void
    var body: some View {
        Button { store.sheet = .addCookware } label: {
            HStack(spacing: Space.s) {
                ItemGlyph(symbol: "frying.pan", size: 40, tone: store.palette.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("添加家里的厨具").font(.headline).foregroundStyle(Tone.ink)
                    Text("设置后，推荐里没有厨具做不了的菜会排到最后").font(.caption).foregroundStyle(Tone.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "plus").font(.subheadline.weight(.bold)).foregroundStyle(.tint)
                Button(action: dismiss) {
                    Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(Tone.inkFaint).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("不再提醒设置厨具")
            }
            .padding(Space.s)
            .padding(.trailing, Space.xs)
            .background(Tone.card.opacity(0.0))
            .overlay(RoundedRectangle(cornerRadius: Radius.inner + 4, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])).foregroundStyle(Tone.inkFaint))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}

// MARK: - 今天能做什么：同一规格的卡片横向翻，一次一张

private struct TodayHero: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        // 按现在几点推早餐或正餐，酱料不出现（#214）
        let recs = store.recommendations(for: .current())
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeader(title: L("今天能做什么"), count: recs.isEmpty ? nil : recs.count, actionTitle: L("全部")) {
                store.homePath.append(.recommendations)
            }
            if recs.isEmpty {
                Card { EmptyStateView(art: .book, title: L("还没有菜谱"), actionTitle: L("新建菜谱")) { store.sheet = .recipeEditor(.new) } }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Space.s) {
                        ForEach(recs) { e in
                            RecCard(eval: e)
                                // 卡宽 = 区块宽的 86%：停稳时一张完整居左，右边露出下一张。宽屏（iPad）上一次放两张
                                .containerRelativeFrame(.horizontal) { w, _ in w > 600 ? (w - Space.s) * 0.47 : w * 0.86 }
                                .scrollTransition(axis: .horizontal) { c, phase in
                                    c.opacity(phase.isIdentity ? 1 : 0.75).scaleEffect(phase.isIdentity ? 1 : 0.97)
                                }
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.bottom, Space.s)
                }
                .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
                .scrollClipDisabled()
                .clipsToColumn()
            }
        }
    }
}

/// 一道菜一张卡，所有卡同一规格：封面 + 菜名 + 用时/份量/难度 + 一句状态 + 两个动作
private struct RecCard: View {
    @Environment(AppStore.self) private var store
    let eval: RecipeEval

    var body: some View {
        let r = eval.recipe
        NavigationLink(value: Route.recipe(r.id)) {
            VStack(alignment: .leading, spacing: 0) {
                // 横翻时照片在卡片里以更慢的速度移动（视差），翻页更有纵深。
                // 视差要把图放大、裁掉四边；文字封面的字会被裁到，所以文字封面不放大也不视差
                let art = DishArtwork(recipe: r)
                let parallax = art.hasPhoto
                Color.clear
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    .overlay {
                        art
                            .scaleEffect(parallax ? 1.14 : 1)
                            .visualEffect { c, proxy in
                                c.offset(x: parallax ? -proxy.frame(in: .scrollView).minX * 0.10 : 0)
                            }
                    }
                    .clipped()
                    .overlay(alignment: .topLeading) {
                        Text(eval.canMake ? L("现在就能做") : (eval.tier == 1 ? L("差一点") : L("要先采购")))
                            .font(.caption.weight(.bold))
                            .tracking(1)
                            .foregroundStyle(Tone.ink)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(.regularMaterial, in: Capsule())
                            .padding(Space.m)
                    }

                VStack(alignment: .leading, spacing: Space.s) {
                    Text(r.name)
                        .font(.display(.title))
                        .tracking(-0.4)
                        .foregroundStyle(Tone.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    HStack(spacing: Space.s) {
                        meta("\(r.minutes)", L("分钟"))
                        meta("\(r.servings)", servingLabel(r.servings))
                        Text(LD(r.difficulty)).font(.subheadline.weight(.medium)).foregroundStyle(Tone.inkSoft)
                    }
                    HStack(spacing: 6) {
                        Circle().fill(status.tone).frame(width: 7, height: 7)
                        Text(status.text).font(.subheadline.weight(.medium)).foregroundStyle(status.tone)
                            .lineLimit(1)
                    }
                    // 主次：加入今日菜单是常用动作 → 大按钮；直接开做某一道 → 小圆按钮
                    HStack(spacing: Space.xs) {
                        RecAddButton(recipeID: r.id, compact: false)
                        Button { store.sheet = .cook(r.id, store.activeEntry(for: r.id)?.id) } label: {
                            Image(systemName: "flame")
                                .font(.headline)
                                .frame(width: 52, height: 52)
                                .background(Tone.wash, in: Circle())
                                .foregroundStyle(Tone.ink)
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityLabel("开始烹饪")
                    }
                    .padding(.top, Space.xxs)
                }
                .padding(Space.l)
            }
            .background(Tone.card)
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .surface()
            .contentShape(RoundedRectangle(cornerRadius: Radius.card))
            .zoomSource(r.id)
        }
        .buttonStyle(PressableStyle())
    }

    /// 一句话说清这道菜现在的状况：缺厨具 > 能用掉快过期的 > 缺什么 > 库存齐全
    private var status: (text: String, tone: Color) {
        if !eval.missingKeyTools.isEmpty { return (eval.headline, Tone.expired) }
        if !eval.expiringNames.isEmpty { return (L("用掉 ") + eval.expiringNames.joined(separator: listSep), Tone.urgent) }
        if !eval.missing.isEmpty { return (L("缺 ") + eval.missing.map(\.ingredient.name).joined(separator: listSep), Tone.restock) }
        return (eval.headline, Tone.fresh)
    }

    private func meta(_ n: String, _ unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(n).font(.data(.headline)).foregroundStyle(Tone.ink)
            Text(unit).font(.subheadline).foregroundStyle(Tone.inkSoft)
        }
    }
}

/// “会用掉”的一行：名字 + 保鲜线 + 剩余天数
struct UsesRow: View {
    @Environment(AppStore.self) private var store
    let item: InventoryItem
    var body: some View {
        HStack(spacing: Space.s) {
            Text(item.name).font(.subheadline.weight(.semibold)).foregroundStyle(Tone.ink)
                .frame(minWidth: 52, alignment: .leading)
            FreshnessLine(item: item)
            Text(store.expiryLabel(item) ?? "")
                .font(.caption.weight(.semibold)).monospacedDigit()
                .foregroundStyle(store.expiryTone(item))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Urgent：即将过期（第八轮改名：库存里不只是吃的，日用品、药品也会到期；口径不变：未过期且快到期）

private struct UrgentSection: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        let list = store.urgentItems
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: Space.m) {
                SectionHeader(title: L("即将过期"), count: list.count, actionTitle: L("全部")) {
                    store.homePath.append(.inventoryList(.expiringSoon))
                }
                Card(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(Array(list.prefix(5).enumerated()), id: \.element.id) { idx, item in
                            UrgentRow(item: item)
                            if idx < min(list.count, 5) - 1 { RowDivider(inset: 72) }
                        }
                    }
                    .padding(.vertical, Space.xxs)
                }
            }
        }
    }
}

private struct UrgentRow: View {
    @Environment(AppStore.self) private var store
    let item: InventoryItem
    var body: some View {
        let uses = store.recipes(using: item)
        let left = store.daysLeft(item) ?? 0
        NavigationLink(value: Route.item(item.id)) {
            HStack(spacing: Space.s) {
                ItemGlyph(symbol: store.symbol(for: item), size: 44)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.name).font(.body.weight(.semibold)).foregroundStyle(Tone.ink)
                        Spacer(minLength: 4)
                        if !store.isExpired(item), let first = uses.first {
                            Text(first.name).font(.caption).foregroundStyle(Tone.inkSoft).lineLimit(1)
                        } else {
                            Text(item.location).font(.caption).foregroundStyle(Tone.inkSoft).lineLimit(1)
                        }
                    }
                    FreshnessLine(item: item, height: 4)
                }
                DaysLeftBadge(days: left, tone: store.expiryTone(item))
            }
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.name)，\(store.expiryLabel(item) ?? "")")
    }
}

/// 剩余天数：数字是主角。“2 天” / “今天” / “过 3 天”
struct DaysLeftBadge: View {
    let days: Int
    let tone: Color
    /// 英文要区分 1 day 和 2 days。中文和日文写法相同。
    var dayLabel: String {
        let one = days == 1 || days == -1
        if days < 0 { return one ? L("天前过期（单数）") : L("天前过期") }
        return one ? L("天（单数）") : L("天")
    }
    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            if days == 0 {
                Text("今天").font(.data(.headline)).foregroundStyle(tone)
                Text("到期").font(.caption2.weight(.medium)).foregroundStyle(Tone.inkSoft)
            } else {
                Text("\(abs(days))").font(.data(.title2)).foregroundStyle(tone)
                    .contentTransition(.numericText(value: Double(days)))
                Text(dayLabel).font(.caption2.weight(.medium)).foregroundStyle(Tone.inkSoft)
            }
        }
        .frame(minWidth: 44, alignment: .trailing)
    }
}

// MARK: - Restock preview

private struct RestockPreview: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        let list = store.suggestions
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: Space.m) {
                SectionHeader(title: L("该补货了"), count: list.count, actionTitle: L("购物")) { store.selectedTab = .shopping }
                Card(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(Array(list.prefix(3).enumerated()), id: \.element.id) { idx, s in
                            SuggestionRow(suggestion: s)
                                .padding(.horizontal, Space.m).padding(.vertical, Space.s + 2)
                                .transition(.opacity.combined(with: .move(edge: .leading)))
                            if idx < min(list.count, 3) - 1 { RowDivider(inset: Space.m) }
                        }
                    }
                }
            }
        }
    }
}

/// 补货建议：油表（竖线 = 提醒阈值）+ 够用几天 + 一键加入建议量
struct SuggestionRow: View {
    @Environment(AppStore.self) private var store
    let suggestion: RestockSuggestion
    /// 放在 List 里时用隐藏链接：整行可点，但不出现系统的箭头（行尾已经有两个按钮）
    var inList = false

    var body: some View {
        if inList {
            content
                .background { NavigationLink(value: Route.item(suggestion.item.id)) { EmptyView() }.opacity(0) }
        } else {
            NavigationLink(value: Route.item(suggestion.item.id)) { content }
                .buttonStyle(PressableStyle())
        }
    }

    private var content: some View {
        let s = suggestion
        // 整行可点进物品详情；行内两个小按钮各管各的
        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .center, spacing: Space.xs) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.item.name).font(.body.weight(.semibold)).foregroundStyle(Tone.ink).lineLimit(1)
                    Text(s.daysLeft <= 0 ? L("已用完") : L("够用\(store.supplyText(s.daysLeft))"))
                        .font(.caption.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(Tone.restock)
                }
                Spacer(minLength: 4)
                Button { store.acceptSuggestion(s) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus").font(.caption.weight(.bold))
                        Text(qtyText(s.qty, s.item.unit))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(SmallPillButtonStyle())
                .accessibilityLabel("把 \(s.item.name) \(qtyText(s.qty, s.item.unit)) 加入购物清单")
                Button { store.dismissSuggestion(s) } label: { Image(systemName: "xmark") }
                    .buttonStyle(SmallPillButtonStyle(tone: Tone.inkSoft))
                    .accessibilityLabel("忽略这条补货提醒")
            }
            SupplyGauge(item: s.item, height: 4)
            if s.planDriven {
                Text("\(store.nextShoppingLabel)去买。错过要等到 \(store.shoppingAfterNext.monthDay)")
                    .font(.caption).foregroundStyle(Tone.inkSoft)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: - Family pulse

private struct FamilyPulse: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        if !store.activities.isEmpty {
            VStack(alignment: .leading, spacing: Space.m) {
                SectionHeader(title: L("家里动态"), actionTitle: L("全部")) { store.homePath.append(.activity) }
                VStack(alignment: .leading, spacing: Space.s) {
                    ForEach(store.activities.prefix(3)) { a in ActivityRow(activity: a) }
                }
            }
        }
    }
}

struct ActivityRow: View {
    @Environment(AppStore.self) private var store
    let activity: Activity
    var body: some View {
        HStack(alignment: .top, spacing: Space.s) {
            MemberAvatar(member: store.member(activity.memberID), size: 28)
            VStack(alignment: .leading, spacing: 2) {
                (Text(store.memberName(activity.memberID)).fontWeight(.semibold) + Text(" \(activity.text)"))
                    .font(.subheadline).foregroundStyle(Tone.ink)
                Text(activity.date.humanAgo).font(.caption).foregroundStyle(Tone.inkFaint)
            }
            Spacer(minLength: 0)
        }
    }
}
