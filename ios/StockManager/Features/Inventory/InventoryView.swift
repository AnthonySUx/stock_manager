import SwiftUI

enum InventoryGrouping: String, CaseIterable, Identifiable {
    case urgency = "按紧急度", location = "按位置", category = "按分类"
    var title: String { LD(rawValue) }
    var id: String { rawValue }
}

struct InventoryView: View {
    @Environment(AppStore.self) private var store
    var preset: StatusFilter? = nil

    @State private var search = ""
    @State private var filter: InventoryFilter
    @State private var showFilter = false
    @State private var grouping: InventoryGrouping = .urgency

    init(preset: StatusFilter? = nil) {
        self.preset = preset
        _filter = State(initialValue: InventoryFilter(statuses: preset.map { [$0] } ?? []))
    }

    var body: some View {
        LoadGate(key: "inventory") {
            content
        }
        .navigationTitle(preset?.title ?? L("库存"))
        .searchable(text: $search, prompt: "名称、分类、所有者、位置、备注")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("分组", selection: $grouping) {
                        ForEach(InventoryGrouping.allCases) { Text($0.title).tag($0) }
                    }
                    Divider()
                    Button {
                        if preset == nil { store.inventoryPath.append(.locations) } else { store.homePath.append(.locations) }
                    } label: { Label("管理存放位置", systemImage: "mappin.and.ellipse") }
                } label: { Image(systemName: "square.stack.3d.up") }
                    .accessibilityLabel("分组方式：\(grouping.title)")
                Button { showFilter = true } label: {
                    Image(systemName: filter.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel(filter.isEmpty ? L("筛选") : L("筛选，已选 \(filter.count) 项"))
                Button { store.sheet = .addItem(nil) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("加库存")
            }
        }
        .sheet(isPresented: $showFilter) {
            InventoryFilterSheet(applied: $filter)
        }
        .onAppear {
            if let g = store.demoGrouping, let v = ["urgency": InventoryGrouping.urgency, "location": .location, "category": .category][g] { grouping = v }
        }
    }

    private var content: some View {
        let list = store.filtered(search: search, filter: filter)
        return List {
            if !filter.isEmpty { activeChips }
            if list.isEmpty {
                emptyState
            } else {
                ForEach(sections(list), id: \.title) { section in
                    Section {
                        ForEach(section.items) { item in
                            NavigationLink(value: Route.item(item.id)) {
                                InventoryRow(item: item)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                                .inventorySwipeActions(item: item)
                                .listRowBackground(Tone.card)
                                .listRowSeparatorTint(Tone.hairline)
                        }
                    } header: {
                        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                            if let tone = section.tone { Circle().fill(tone).frame(width: 7, height: 7).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 } }
                            Text(section.title).font(.title(.title3)).foregroundStyle(Tone.ink)
                            Text("\(section.items.count)").font(.data(.subheadline, weight: .semibold)).foregroundStyle(Tone.inkFaint)
                                .contentTransition(.numericText(value: Double(section.items.count)))
                            Spacer()
                        }
                        .textCase(nil)
                        .padding(.top, Space.xs)
                    }
                }
            }
        }
        .paperBackground()
        .readableListWidth()
        .animation(Motion.snappy, value: list.map(\.id))
        .animation(Motion.snappy, value: list.map(\.quantity))
    }

    private var activeChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(filter.statuses), id: \.self) { s in FilterChip(text: s.title) { filter.statuses.remove(s) } }
                ForEach(Array(filter.groups), id: \.self) { g in
                    FilterChip(text: store.categories.first { $0.id == g }?.name ?? L("分类")) { filter.groups.remove(g) }
                }
                ForEach(Array(filter.owners), id: \.self) { o in FilterChip(text: store.filterLabel(owner: o)) { filter.owners.remove(o) } }
                ForEach(Array(filter.locations), id: \.self) { l in FilterChip(text: l) { filter.locations.remove(l) } }
                Button("清除全部") { filter = InventoryFilter() }.font(.footnote).foregroundStyle(Tone.inkSoft)
            }
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
    }

    @ViewBuilder
    private var emptyState: some View {
        Group {
            if store.items.isEmpty {
                EmptyStateView(art: .shelf, title: L("库存还是空的"), actionTitle: L("加第一样")) {
                    store.sheet = .addItem(nil)
                }
            } else if !search.isEmpty {
                EmptyStateView(art: .search, title: L("没找到「\(search)」"), actionTitle: L("把「\(search)」加进库存")) {
                    var d = ItemDraft(); d.name = search
                    store.sheet = .addItem(d)
                }
            } else {
                EmptyStateView(art: preset == .expired ? .calm : .search, title: preset == .expired ? L("没有过期的东西") : L("没有符合筛选的物品"), actionTitle: L("清除筛选")) {
                    filter = InventoryFilter()
                }
            }
        }
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
    }

    private struct ItemSection { let title: String; let tone: Color?; let items: [InventoryItem] }

    private func sections(_ list: [InventoryItem]) -> [ItemSection] {
        switch grouping {
        case .urgency:
            // 与首页状态卡同一套互斥分类
            return StatusFilter.allCases.map { s in
                ItemSection(title: s.title, tone: s == .normal ? nil : s.tone, items: list.filter { store.status($0) == s })
            }.filter { !$0.items.isEmpty }
        case .location:
            let keys = store.locations.filter { l in list.contains { $0.location == l } }
            var out = keys.map { k in ItemSection(title: k, tone: nil, items: list.filter { $0.location == k }) }
            let none = list.filter { $0.location.isEmpty }
            if !none.isEmpty { out.append(ItemSection(title: L("未填位置"), tone: nil, items: none)) }
            return out
        case .category:
            var out: [ItemSection] = store.categories.compactMap { g in
                let its = list.filter { store.sub($0.subcategoryID)?.group.id == g.id }
                return its.isEmpty ? nil : ItemSection(title: g.name, tone: nil, items: its)
            }
            let none = list.filter { store.sub($0.subcategoryID) == nil }
            if !none.isEmpty { out.append(ItemSection(title: L("未分类"), tone: nil, items: none)) }
            return out
        }
    }
}

// MARK: - Row：名称 + 一根数据线（保鲜线或库存油表）+ 右侧大数字

struct InventoryRow: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    let item: InventoryItem

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Text(item.name).font(.body.weight(.semibold)).foregroundStyle(Tone.ink)
                Text(qtyText(item.quantity, item.unit)).font(.data(.title3)).foregroundStyle(item.quantity <= 0 ? Tone.expired : Tone.ink)
                if let s = status { Text(s.text).font(.subheadline.weight(.semibold)).foregroundStyle(s.tone) }
                if !item.location.isEmpty { Text(item.location).font(.footnote).foregroundStyle(Tone.inkSoft) }
                if let using = store.usingText(item) { Text(using).font(.footnote).foregroundStyle(Tone.inkSoft) }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        } else {
            compact
        }
    }

    private var compact: some View {
        HStack(spacing: Space.s) {
            ItemGlyph(symbol: store.symbol(for: item), size: 44)
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(item.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Tone.ink)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if !item.spec.isEmpty { Text(item.spec).font(.caption).foregroundStyle(Tone.inkFaint).lineLimit(1) }
                    if let o = item.ownerID { MemberAvatar(member: store.member(o), size: 16) }
                }
                dataLine
                HStack(spacing: 4) {
                    if let s = status {
                        Text(s.text)
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(s.tone)
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                    if !item.location.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            Text(status == nil ? item.location : L("· \(item.location)"))
                                .font(.caption)
                                .foregroundStyle(Tone.inkSoft)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                        }
                    }
                }
                // 谁正在做饭用着（#282）
                if let using = store.usingText(item) {
                    InUseLabel(text: using).font(.caption.weight(.medium)).monospacedDigit()
                        .foregroundStyle(Tone.inkSoft).lineLimit(2)
                }
            }
            Spacer(minLength: Space.xs)
            VStack(alignment: .trailing, spacing: 0) {
                Text(fmt(item.quantity))
                    .font(.data(.title2))
                    .foregroundStyle(item.quantity <= 0 ? Tone.expired : Tone.ink)
                    .contentTransition(.numericText(value: item.quantity))
                Text(QuantityDisplay(item.unit, value: item.quantity).unit).font(.caption2.weight(.medium)).foregroundStyle(Tone.inkSoft)
            }
            .frame(minWidth: 40, alignment: .trailing)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(qtyText(item.quantity, item.unit))
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var dataLine: some View {
        if store.daysLeft(item) != nil && (store.isExpired(item) || store.isExpiringSoon(item) || store.supplyGauge(item) == nil) {
            FreshnessLine(item: item, height: 4).frame(maxWidth: 140)
        } else if store.supplyGauge(item) != nil {
            SupplyGauge(item: item, height: 4).frame(maxWidth: 140)
        }
    }

    /// 只说一件最要紧的事：过期/快过期 > 待补货 > 够用几天 > 剩余天数
    private var status: (text: String, tone: Color)? {
        if store.isExpired(item) || store.isExpiringSoon(item), let l = store.expiryLabel(item) { return (l, store.expiryTone(item)) }
        if store.isLowStock(item) {
            if let d = store.daysOfSupply(item) { return (L("够用\(store.supplyText(d))"), Tone.restock) }
            return (L("待补货"), Tone.restock)
        }
        if let d = store.daysOfSupply(item) { return (L("够用\(store.supplyText(d))"), Tone.inkSoft) }
        if let l = store.expiryLabel(item) { return (l, Tone.inkSoft) }
        return nil
    }
}

// MARK: - Swipe（全 App 一致：左滑主操作，右滑删除）

extension View {
    func inventorySwipeActions(item: InventoryItem) -> some View {
        modifier(InventorySwipe(item: item))
    }
}

private struct InventorySwipe: ViewModifier {
    @Environment(AppStore.self) private var store
    let item: InventoryItem
    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button { store.sheet = .consume(item.id) } label: { Label("消耗", systemImage: "minus.circle") }
                    .tint(.accentColor)
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) { _ = store.commit("删除", toast: nil) { store.deleteItem(item.id) } } label: { Label(L("删除"), systemImage: "trash") }
                Button {
                    store.addToShopping(name: item.name, qty: item.restockQty, unit: item.unit, source: .manual, linkedItemID: item.id)
                } label: { Label("加购", systemImage: "cart.badge.plus") }
                    .tint(Tone.restock)
            }
    }
}

// MARK: - Filter sheet（改了不点应用就不生效）

struct InventoryFilterSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Binding var applied: InventoryFilter
    @State private var draft = InventoryFilter()

    var body: some View {
        NavigationStack {
            Form {
                Section("状态") {
                    chips(StatusFilter.allCases.map { ($0.title, $0) }, set: $draft.statuses)
                }
                Section("分类") {
                    chips(store.categories.map { ($0.name, $0.id) }, set: $draft.groups)
                }
                Section("所有者") {
                    chips([(L("全家"), "family")] + store.familyMembers.map { ($0.name, $0.id.uuidString) }, set: $draft.owners)
                }
                Section {
                    chips(store.locations.map { ($0, $0) }, set: $draft.locations)
                } header: { Text("位置") }
            }
            .paperBackground()
            .navigationTitle("筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") { applied = draft; dismiss() }.fontWeight(.semibold)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("重置") { draft = InventoryFilter() }.disabled(draft.isEmpty)
                }
            }
        }
        .onAppear { draft = applied }
        .presentationDetents([.large])
    }

    private func chips<T: Hashable>(_ options: [(String, T)], set: Binding<Set<T>>) -> some View {
        FlowLayout(spacing: 8) {
            ForEach(options, id: \.1) { opt in
                SelectChip(text: opt.0, selected: set.wrappedValue.contains(opt.1)) {
                    if set.wrappedValue.contains(opt.1) { set.wrappedValue.remove(opt.1) } else { set.wrappedValue.insert(opt.1) }
                }
            }
        }
        .padding(.vertical, 4)
    }
}
