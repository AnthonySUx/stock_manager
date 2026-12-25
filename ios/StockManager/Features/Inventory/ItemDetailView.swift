import SwiftUI

struct ItemDetailView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    let itemID: UUID
    @State private var confirmDelete = false
    @State private var moving = false

    var body: some View {
        if let item = store.item(itemID) {
            List {
                header(item).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                basics(item)
                usage(item)
                let uses = store.recipes(using: item)
                if !uses.isEmpty {
                    Section("能用它做的菜") {
                        ForEach(uses.prefix(5)) { r in
                            NavigationLink(value: Route.recipe(r.id)) {
                                HStack(spacing: Space.s) {
                                    DishThumb(recipe: r, width: 56)
                                    Text(r.name).font(.body.weight(.medium)).foregroundStyle(Tone.ink)
                                    Spacer()
                                    StatusBadge(text: store.evaluate(r).headline, tone: store.evaluate(r).canMake ? Tone.fresh : Tone.restock)
                                }
                            }
                        }
                    }
                }
                if !item.note.isEmpty {
                    Section("备注") { Text(item.note).foregroundStyle(Tone.ink) }
                }
                if !store.otherSpaces.isEmpty {
                    Section {
                        Button { moving = true } label: { Label("移到其他空间…", systemImage: "arrow.right.circle") }
                    } footer: {
                        Text("把一部分或全部放到你的另一个空间")
                    }
                }
                Section {
                    Button("删除这件物品", role: .destructive) { confirmDelete = true }
                }
            }
            .paperBackground()
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("编辑") { store.sheet = .editItem(item.id) }
                }
            }
            .sheet(isPresented: $moving) {
                MoveItemSheet(itemID: item.id) { all in if all { dismiss() } }
            }
            .confirmationDialog("删除「\(item.name)」？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    if store.commit("删除", toast: nil, { store.deleteItem(item.id) }) { dismiss() }
                }
            } message: {
                if let hint = store.restorableHint { Text(hint) }
            }
        } else {
            EmptyStateView(art: .shelf, title: L("这件物品已经不在了"))
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Tone.paper)
        }
    }

    private func header(_ item: InventoryItem) -> some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(alignment: .center, spacing: Space.m) {
                ItemGlyph(symbol: store.symbol(for: item), size: 60)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name).font(.display(.title)).foregroundStyle(Tone.ink)
                    if !item.spec.isEmpty { Text(item.spec).font(.subheadline).foregroundStyle(Tone.inkSoft) }
                }
            }
            // 主角是剩余数量；保鲜和够用各自一行：名字 · 线 · 数字，线和数字挨着，一眼知道哪根线说的是什么
            Card {
                VStack(alignment: .leading, spacing: Space.l) {
                    bigStat(title: L("剩余"), value: item.quantity, unit: item.unit, tone: item.quantity <= 0 ? Tone.expired : Tone.ink)
                    if let using = store.usingText(item) {
                        InUseLabel(text: using).font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(Tone.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if store.daysLeft(item) != nil || store.supplyGauge(item) != nil {
                        VStack(spacing: Space.s) {
                            if let d = store.daysLeft(item) {
                                dataRow(store.expiryDrivenByOpening(item) ? L("开封后") : L("保鲜"),
                                        value: d == 0 ? L("今天到期") : (d < 0 ? L("过期 \(-d) 天") : L("剩 \(d) 天")),
                                        tone: store.expiryTone(item)) { FreshnessLine(item: item, height: 6) }
                            }
                            if let s = store.daysOfSupply(item), store.supplyGauge(item) != nil {
                                dataRow(L("够用"), value: s < 1 ? L("不到 1 天") : L("约 \(Int(s)) 天"),
                                        tone: store.isLowStock(item) ? Tone.restock : Tone.inkSoft) { SupplyGauge(item: item, height: 6) }
                            }
                        }
                    }
                }
            }
            AdaptiveStack(spacing: Space.xs) {
                Button { store.sheet = .consume(item.id) } label: { Label("消耗", systemImage: "minus").frame(maxWidth: .infinity) }
                    .buttonStyle(SoftButtonStyle(fullWidth: true))
                Button {
                    store.addToShopping(name: item.name, qty: item.restockQty ?? store.history.first { $0.name == item.name }?.lastQty, unit: item.unit, source: .manual, linkedItemID: item.id)
                } label: {
                    if typeSize.isAccessibilitySize {
                        Label("再买一次", systemImage: "arrow.clockwise")
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: Space.xs) {
                                Image(systemName: "arrow.clockwise")
                                Text("再买一次")
                            }
                            .fixedSize()
                            Text("再买一次")
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                    .buttonStyle(SoftButtonStyle(fullWidth: true))
            }
        }
        .padding(.horizontal, Space.xxs)
        .padding(.vertical, Space.s)
        .reveal()
    }

    private func dataRow<Bar: View>(_ title: String, value: String, tone: Color, @ViewBuilder bar: () -> Bar) -> some View {
        let label = Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Tone.inkSoft)
        let measurement = Text(value).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(tone)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s) {
                label.fixedSize(horizontal: true, vertical: false)
                bar().frame(minWidth: 28)
                measurement.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack {
                    label.layoutPriority(1)
                    Spacer(minLength: 0)
                    measurement
                }
                bar()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func bigStat(title: String, value: Double, unit: String, tone: Color) -> some View {
        let display = QuantityDisplay(unit, value: value)
        return VStack(alignment: .leading, spacing: 2) {
            Text(title).eyebrow()
            HStack(alignment: .firstTextBaseline, spacing: display.spacing) {
                Text(fmt(value)).font(.data(.largeTitle)).foregroundStyle(tone)
                    .contentTransition(.numericText())
                if !display.unit.isEmpty { Text(display.unit).font(.subheadline.weight(.medium)).foregroundStyle(Tone.inkSoft) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(qtyText(value, unit))
        }
        .accessibilityElement(children: .combine)
    }

    private func basics(_ item: InventoryItem) -> some View {
        Section("基本信息") {
            LabeledContent("分类") {
                HStack(spacing: 6) {
                    Text(store.categoryPath(item.subcategoryID))
                    if store.entersRecipes(item) { StatusBadge(text: L("进菜谱"), tone: Tone.fresh) }
                }
            }
            LabeledContent(L("位置"), value: item.location.isEmpty ? L("未填") : item.location)
            LabeledContent("所有者") {
                HStack(spacing: 6) { MemberAvatar(member: store.member(item.ownerID), size: 20); Text(store.memberName(item.ownerID)) }
            }
            LabeledContent(L("过期日"), value: item.expiry.map { "\($0.monthDay)（\(expiryText(days: $0.daysFromToday))）" } ?? L("没填"))
            if let o = item.openedAt {
                LabeledContent(L("开封"), value: L("\(o.monthDay)开封") + (item.daysAfterOpen.map { L("，开封后 \($0) 天内用完") } ?? ""))
            }
            LabeledContent("录入") {
                HStack(spacing: 6) { MemberAvatar(member: store.member(item.createdBy), size: 20); Text("\(store.memberName(item.createdBy)) · \(item.createdAt.monthDay)") }
            }
            if let by = item.updatedBy, let at = item.updatedAt {
                LabeledContent("最近修改", value: "\(store.memberName(by)) · \(at.humanAgo)")
            }
        }
    }

    private func usage(_ item: InventoryItem) -> some View {
        Section {
            LabeledContent(L("日均消耗"), value: item.dailyUsage.map { L("\(qtyText($0, item.unit))/天") } ?? L("没填"))
            LabeledContent(L("提醒阈值"), value: L("剩 \(item.thresholdDays ?? store.defaultThresholdDays) 天用量时提醒") + (item.thresholdDays == nil ? L("（默认）") : ""))
            LabeledContent(L("默认补货量"), value: item.restockQty.map { qtyText($0, item.unit) } ?? L("没填"))
            Toggle(isOn: Binding(get: { item.planPriority }, set: { v in
                var it = item; it.planPriority = v
                store.commit("购物计划优先", toast: v ? L("已开启购物计划优先") : L("已关闭")) { store.updateItem(it) }
            })) {
                Text("购物计划优先")
            }
            if let s = store.restockSuggestion(for: item) {
                VStack(alignment: .leading, spacing: 8) {
                    Label(s.reason, systemImage: "bell.badge").font(.subheadline).foregroundStyle(Tone.restock)
                    if store.pendingShopping(named: item.name) != nil {
                        Text("已经在购物清单里").font(.footnote).foregroundStyle(Tone.inkSoft)
                    } else {
                        Button("把 \(qtyText(s.qty, item.unit)) 加入购物清单") { store.acceptSuggestion(s) }.buttonStyle(SmallPillButtonStyle())
                    }
                }
                .padding(.vertical, 4)
            }
        } header: { Text("消耗与补货") }
    }
}

// MARK: - Consume

struct ConsumeDraft {
    var amount = "1"
    private var observedUnit: String?

    mutating func useHalf(of quantity: Double, locale: Locale = .current) {
        let half = quantity / 2
        let rounded = roundToTenth(half)
        let value = rounded > 0 && rounded <= quantity ? rounded : min(quantity, max(0.001, half))
        amount = editableQuantity(value, locale: locale)
    }

    mutating func useAll(of quantity: Double, locale: Locale = .current) {
        amount = editableQuantity(quantity, locale: locale)
    }

    mutating func observeUnit(_ unit: String) -> Bool {
        defer { observedUnit = unit }
        guard let observedUnit, !observedUnit.utf8.elementsEqual(unit.utf8) else { return false }
        amount = ""
        return true
    }
}

struct ConsumeSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let itemID: UUID
    @State private var draft = ConsumeDraft()
    @State private var addToList = true
    @State private var error: String?

    var body: some View {
        NavigationStack {
            if let item = store.item(itemID) {
                let value = parseNumber(draft.amount) ?? 0
                let after = max(0, item.quantity - value)
                Form {
                    Section {
                        HStack(spacing: 12) {
                            ItemGlyph(symbol: store.symbol(for: item), size: 44)
                            VStack(alignment: .leading) {
                                Text(item.name).font(.title(.headline))
                                Text("现有 \(qtyText(item.quantity, item.unit))").font(.footnote).foregroundStyle(Tone.inkSoft)
                            }
                        }
                    }
                    Section {
                        LabeledContent("用掉") {
                            QtyStepper(text: $draft.amount, unit: item.unit, context: .use, max: item.quantity, title: L("用掉多少"))
                        }
                        FieldError(text: error)
                        HStack {
                            Button("用掉一半") { draft.useHalf(of: item.quantity) }.buttonStyle(SmallPillButtonStyle())
                            Button("全部用完") { draft.useAll(of: item.quantity) }.buttonStyle(SmallPillButtonStyle())
                        }
                    } footer: {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("用完后剩 \(qtyText(after, item.unit))")
                            InUseNote(item: item, amount: value)
                        }
                    }
                    if after <= 0 {
                        Section {
                            Toggle("用完后加入购物清单", isOn: $addToList)
                        }
                    }
                }
                .paperBackground()
                .navigationTitle("消耗")
                .navigationBarTitleDisplayMode(.inline)
                .onChange(of: Array(item.unit.utf8), initial: true) { _, _ in observeUnit(item.unit) }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            guard let item = store.item(itemID), !observeUnit(item.unit) else { return }
                            guard let v = parseNumber(draft.amount), v > 0 else { error = L("填一个大于 0 的数字"); return }
                            guard v <= item.quantity + 0.0001 else { error = L("最多只有 \(qtyText(item.quantity, item.unit))"); return }
                            if store.saveConsumption(item, amount: v, addToList: addToList) { dismiss() }
                        }
                        .fontWeight(.semibold)
                        .disabled(draft.amount.isEmpty)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @discardableResult
    private func observeUnit(_ unit: String) -> Bool {
        guard draft.observeUnit(unit) else { return false }
        error = L("单位已改为 \(unit)，请重新填写用量")
        return true
    }
}
