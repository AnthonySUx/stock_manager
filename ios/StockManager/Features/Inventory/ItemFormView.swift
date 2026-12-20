import SwiftUI

struct ItemDraft {
    var name = ""
    var spec = ""
    var quantity = "1"
    var unit = ""
    var subcategoryID: UUID?
    var location = ""
    var ownerID: UUID?
    var hasExpiry = false
    var expiry = Date.day(7)
    var isOpened = false
    var openedAt = Date.day(0)
    var daysAfterOpen = ""
    var note = ""
    var dailyUsage = ""
    var thresholdDays = ""
    var restockQty = ""
    var planPriority = false

    init() {}

    @MainActor
    func save(editingID: UUID?, original: ItemDraft? = nil, store: AppStore, errors: inout [ItemFormView.Field: String]) -> Bool {
        let isEdit = editingID != nil
        let base = editingID.flatMap { store.item($0) }
        // 表单打开期间库存可能刷新过：没改过的字段用最新值，不把旧值写回去
        var draft = self
        if let original, let base { draft = rebased(from: original, onto: ItemDraft(item: base)) }
        var e: [ItemFormView.Field: String] = [:]
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { e[.name] = L("名称不能空着") }
        let qty = parseNumber(draft.quantity)
        if qty == nil { e[.quantity] = L("数量要填数字，比如 2 或 0.5") } else if qty! < 0 { e[.quantity] = L("数量不能是负数") }
        if let qty, !qty.isFinite || qty > maxStockQuantity { e[.quantity] = L("数量不能超过 999999999.999") }
        if !isEdit, qty == 0 { e[.quantity] = L("填一个大于 0 的数字") }
        var afterOpen: Int?
        if draft.isOpened, !draft.daysAfterOpen.isEmpty {
            if let v = Int(draft.daysAfterOpen), v > 0 { afterOpen = v } else { e[.daysAfterOpen] = L("填一个整数天数，比如 3") }
        }
        var daily: Double?
        if !draft.dailyUsage.isEmpty { if let v = parseNumber(draft.dailyUsage), v >= 0 { daily = v } else { e[.dailyUsage] = L("日均消耗要填数字") } }
        var threshold: Int?
        if !draft.thresholdDays.isEmpty { if let v = Int(draft.thresholdDays), v >= 0 { threshold = v } else { e[.threshold] = L("阈值填整数天") } }
        var restock: Double?
        if !draft.restockQty.isEmpty { if let v = parseNumber(draft.restockQty), v > 0 { restock = v } else { e[.restock] = L("补货量要填大于 0 的数字") } }
        errors = e
        guard e.isEmpty, let qty else { return false }
        let item = InventoryItem(
            id: base?.id ?? UUID(), name: name, spec: draft.spec, quantity: qty, unit: draft.unit,
            subcategoryID: draft.subcategoryID, expiry: draft.hasExpiry ? draft.expiry : nil,
            openedAt: draft.isOpened ? draft.openedAt : nil, daysAfterOpen: draft.isOpened ? afterOpen : nil,
            location: draft.location, ownerID: draft.ownerID, createdAt: base?.createdAt ?? .now,
            createdBy: base?.createdBy ?? store.meID, updatedBy: base?.updatedBy, updatedAt: base?.updatedAt,
            note: draft.note, dailyUsage: daily, thresholdDays: threshold, restockQty: restock, planPriority: draft.planPriority)
        return store.commit(isEdit ? "修改库存" : "添加库存", toast: isEdit ? L("已保存修改") : L("已加入库存：\(item.name)"), reedit: .recoverItem(editingID, self, original: original)) {
            if isEdit { store.updateItem(item) } else { store.addItem(item) }
        }
    }

    /// 和 original 相同（没改过）的字段换成 current 的值。数量和单位、过期日、开封信息各算一组，不拆开混用
    func rebased(from original: ItemDraft, onto current: ItemDraft) -> ItemDraft {
        var d = self
        if name == original.name { d.name = current.name }
        if spec == original.spec { d.spec = current.spec }
        if quantity == original.quantity, unit == original.unit { d.quantity = current.quantity; d.unit = current.unit }
        if subcategoryID == original.subcategoryID { d.subcategoryID = current.subcategoryID }
        if location == original.location { d.location = current.location }
        if ownerID == original.ownerID { d.ownerID = current.ownerID }
        if hasExpiry == original.hasExpiry, !hasExpiry || expiry == original.expiry {
            d.hasExpiry = current.hasExpiry; d.expiry = current.expiry
        }
        if isOpened == original.isOpened, !isOpened || (openedAt == original.openedAt && daysAfterOpen == original.daysAfterOpen) {
            d.isOpened = current.isOpened; d.openedAt = current.openedAt; d.daysAfterOpen = current.daysAfterOpen
        }
        if note == original.note { d.note = current.note }
        if dailyUsage == original.dailyUsage { d.dailyUsage = current.dailyUsage }
        if thresholdDays == original.thresholdDays { d.thresholdDays = current.thresholdDays }
        if restockQty == original.restockQty { d.restockQty = current.restockQty }
        if planPriority == original.planPriority { d.planPriority = current.planPriority }
        return d
    }

    mutating func clearAmountIfUnitChanged(from current: ItemDraft, original: inout ItemDraft) -> Bool {
        guard quantity != original.quantity || unit != original.unit,
              !original.unit.utf8.elementsEqual(current.unit.utf8) else { return false }
        original.quantity = current.quantity
        original.unit = current.unit
        quantity = ""
        unit = current.unit
        return true
    }

    init(item: InventoryItem) {
        name = item.name; spec = item.spec; quantity = editableQuantity(item.quantity); unit = item.unit
        subcategoryID = item.subcategoryID; location = item.location; ownerID = item.ownerID
        hasExpiry = item.expiry != nil; expiry = item.expiry ?? .day(7)
        isOpened = item.openedAt != nil; openedAt = item.openedAt ?? .day(0)
        daysAfterOpen = item.daysAfterOpen.map(String.init) ?? ""
        note = item.note; dailyUsage = item.dailyUsage.map(editableQuantity) ?? ""
        thresholdDays = item.thresholdDays.map(String.init) ?? ""
        restockQty = item.restockQty.map(editableQuantity) ?? ""; planPriority = item.planPriority
    }
}

struct ItemFormView: View {
    enum Mode { case add(ItemDraft?), edit(UUID) }
    enum Field: Hashable { case name, quantity, daysAfterOpen, dailyUsage, threshold, restock }

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let mode: Mode
    var recoveredDraft: ItemDraft?
    /// 保存失败的那次编辑，打开表单时的样子，用来分辨哪些字段改过
    var recoveredOriginal: ItemDraft?

    @State private var draft = ItemDraft()
    @State private var original = ItemDraft()
    @State private var errors: [Field: String] = [:]
    @State private var showMore = false
    @State private var guessedCategory = false
    /// 按分类默认保质期自动填的日期；人改过日期或关掉开关后就不再自动改
    @State private var autoExpiry: Date?
    @State private var confirmDiscard = false
    @State private var loaded = false
    /// 保存了或明确放弃了：不再留草稿
    @State private var finished = false
    @State private var showingAI = false
    @FocusState private var focus: Field?

    private var isEdit: Bool { if case .edit = mode { return true } else { return false } }
    private var editingID: UUID? { if case .edit(let id) = mode { return id } else { return nil } }
    private var isDirty: Bool { draft.name != original.name || draft.quantity != original.quantity || draft.note != original.note || draft.unit != original.unit || draft.location != original.location }

    var body: some View {
        Group {
            if showingAI {
                AIIntakeView()
            } else {
                manualForm
            }
        }
        // 加库存时下滑关掉也不丢：草稿留到首页「继续」；编辑已有物品仍然拦一下
        .interactiveDismissDisabled(isEdit && isDirty)
        .onAppear(perform: load)
        .onDisappear {
            guard !isEdit, !finished, isDirty else { return }
            store.itemDraft = (draft, .now)
        }
    }

    private var manualForm: some View {
        NavigationStack {
            Form {
                if !isEdit { aiEntry }
                essentials
                common
                dates
                more
                if let id = editingID {
                    Section {
                        Button("删除这件物品", role: .destructive) {
                            if store.commit("删除", toast: nil, { store.deleteItem(id) }) { dismiss() }
                        }
                    }
                }
            }
            .paperBackground()
            .navigationTitle(isEdit ? L("编辑库存") : L("加库存"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { if isDirty { confirmDiscard = true } else { finished = true; dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save).fontWeight(.semibold)
                }
            }
            .confirmationDialog(isEdit ? L("放弃刚改的内容？") : L("刚填的内容怎么办？"), isPresented: $confirmDiscard, titleVisibility: .visible) {
                if !isEdit {
                    Button("留着，稍后在首页继续") { dismiss() }
                }
                Button("放弃", role: .destructive) { finished = true; dismiss() }
                Button("继续填写", role: .cancel) {}
            }
        }
    }

    // MARK: Sections

    private var aiEntry: some View {
        Section {
            Button {
                focus = nil
                withAnimation(.easeInOut(duration: 0.2)) { showingAI = true }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles").font(.title3).foregroundStyle(.tint)
                        .frame(width: 36, height: 36).background(.tint.opacity(0.12), in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AI 批量入库").font(.subheadline.weight(.semibold)).foregroundStyle(Tone.ink)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Tone.inkFaint)
                }
            }
        }
    }

    private var essentials: some View {
        Section {
            LabeledContent("名称") {
                TextField("比如：土鸡蛋", text: $draft.name)
                    .multilineTextAlignment(.trailing)
                    .focused($focus, equals: .name)
                    .submitLabel(.next)
                    .onChange(of: draft.name) { _, new in nameChanged(new) }
            }
            FieldError(text: errors[.name])
            suggestionsRow
            LabeledContent("数量") {
                HStack(spacing: 8) {
                    QtyStepper(text: $draft.quantity, unit: "", context: .stock, title: L("数量"))
                    unitMenu
                }
            }
            FieldError(text: errors[.quantity])
            if !isEdit, let existing = store.existingItem(named: draft.name, unit: draft.unit), !draft.name.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("库存里已有「\(existing.name) \(qtyText(existing.quantity, existing.unit))」", systemImage: "info.circle")
                        .font(.footnote).foregroundStyle(Tone.restock)
                    Button("合并：直接加到已有数量上") { mergeIntoExisting(existing) }
                        .buttonStyle(SmallPillButtonStyle(tone: Tone.restock))
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("必填")
        }
    }

    @ViewBuilder
    private var suggestionsRow: some View {
        let q = draft.name.trimmingCharacters(in: .whitespaces)
        let list: [HistoryEntry] = q.isEmpty
            ? Array(store.history.prefix(8))
            : store.history.filter { $0.name.contains(q) || store.ingredientMatcher.sameIngredient($0.name, q) }.filter { $0.name != q }.prefix(6).map { $0 }
        if !isEdit && !list.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(q.isEmpty ? L("再买一次") : L("历史记录")).font(.caption).foregroundStyle(Tone.inkSoft)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(list, id: \.name) { h in
                            Button { applyHistory(h) } label: {
                                Text("\(h.name) \(qtyText(h.lastQty, h.unit))")
                                    .font(.footnote)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(Tone.wash, in: Capsule())
                                    .foregroundStyle(Tone.ink)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var unitMenu: some View {
        let selectedUnit = QuantityDisplay.unitLabel(draft.unit)
        return Menu {
            ForEach(Matcher.commonUnits, id: \.self) { unit in
                Button(QuantityDisplay.unitLabel(unit)) { draft.unit = unit }
            }
        } label: {
            HStack(spacing: 2) {
                Text(draft.unit.isEmpty ? L("单位") : selectedUnit).foregroundStyle(draft.unit.isEmpty ? Tone.inkFaint : Tone.ink)
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(Tone.inkFaint)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Tone.wash, in: Capsule())
        }
        .accessibilityLabel("单位：\(draft.unit.isEmpty ? "未选" : selectedUnit)")
    }

    private var common: some View {
        Section {
            Picker(selection: $draft.subcategoryID) {
                Text("未分类").tag(UUID?.none)
                ForEach(store.categories) { g in
                    Section(g.name) {
                        ForEach(g.subs) { s in Text(s.name).tag(Optional(s.id)) }
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("分类")
                    if guessedCategory, draft.subcategoryID != nil { Text("根据名称猜的，可以改").font(.caption2).foregroundStyle(Tone.inkSoft) }
                }
            }
            .onChange(of: draft.subcategoryID) { _, _ in guessedCategory = false; applyShelfDays() }
            LabeledContent("位置") { LocationPicker(selection: $draft.location) }
            Picker("所有者", selection: $draft.ownerID) {
                Text("全家").tag(UUID?.none)
                ForEach(store.familyMembers) { m in Text(m.name).tag(Optional(m.id)) }
            }
        } header: { Text("常用") }
    }

    private var dates: some View {
        Section {
            // 开关只控制显示，不会偷改已经填好的日期
            Toggle("有过期日", isOn: $draft.hasExpiry.animation())
            if draft.hasExpiry {
                DatePicker("过期日", selection: $draft.expiry, displayedComponents: .date)
                if let auto = autoExpiry, auto == draft.expiry, let s = draft.subcategoryID.flatMap({ store.sub($0)?.sub }), let d = s.shelfDays {
                    Text("按「\(s.name)」的默认保质期 \(d) 天填的，核对一下包装").font(.caption).foregroundStyle(Tone.inkSoft)
                }
                HStack {
                    ForEach([3, 7, 30, 180], id: \.self) { d in
                        Button(d >= 30 ? L("\(d / 30)个月") : L("\(d)天")) { draft.expiry = .day(d) }.buttonStyle(SmallPillButtonStyle(tone: Tone.inkSoft))
                    }
                }
            }
            Toggle("已开封", isOn: $draft.isOpened.animation())
            if draft.isOpened {
                DatePicker("开封日", selection: $draft.openedAt, in: ...Date.day(0, hour: 23), displayedComponents: .date)
                LabeledContent("开封后几天到期") {
                    TextField("比如 3", text: $draft.daysAfterOpen).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                }
                FieldError(text: errors[.daysAfterOpen])
            }
        } header: { Text("日期（可选）") }
    }

    private var more: some View {
        Section {
            DisclosureGroup(isExpanded: $showMore) {
                LabeledContent("形态/规格") {
                    TextField("比如：切片、500g装", text: $draft.spec).multilineTextAlignment(.trailing)
                }
                LabeledContent("日均消耗") {
                    QtyStepper(text: $draft.dailyUsage, unit: draft.unit, context: .use, perDay: true, emptyLabel: L("不填"), title: L("日均消耗"))
                }
                FieldError(text: errors[.dailyUsage])
                LabeledContent("提醒阈值") {
                    QtyStepper(text: $draft.thresholdDays, unit: L("天"), emptyLabel: L("默认 \(store.defaultThresholdDays) 天"), title: L("提醒阈值"))
                }
                FieldError(text: errors[.threshold])
                LabeledContent("默认补货量") {
                    QtyStepper(text: $draft.restockQty, unit: draft.unit, context: .stock, emptyLabel: L("不填"), title: L("默认补货量"))
                }
                FieldError(text: errors[.restock])
                Toggle("购物计划优先", isOn: $draft.planPriority)
                LabeledContent("备注") {
                    TextField("可选", text: $draft.note, axis: .vertical).multilineTextAlignment(.trailing)
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("更多信息")
                    Text("规格、消耗速度、补货、备注").font(.caption).foregroundStyle(Tone.inkSoft)
                }
            }
        }
    }


    // MARK: Logic

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let recoveredDraft {
            draft = recoveredDraft
            if let current = editingID.flatMap(store.item).map(ItemDraft.init(item:)) {
                original = current
                if let recoveredOriginal {
                    // 没改过的字段显示最新值，改过的保留原来的基准（刷新可能还没完成）
                    draft = recoveredDraft.rebased(from: recoveredOriginal, onto: current)
                    original = recoveredOriginal.rebased(from: recoveredDraft, onto: current)
                }
                reviewRefreshedUnit(current)
            }
            showMore = true
            return
        }
        switch mode {
        case .add(let prefill):
            var d = prefill ?? ItemDraft()
            if d.unit.isEmpty { d.unit = store.lastUnit }
            if d.location.isEmpty { d.location = store.lastLocation }
            if d.subcategoryID == nil { d.subcategoryID = store.lastSubcategoryID }
            draft = d
            applyShelfDays()
            // 和空白表单比：带着内容进来（包括从首页「继续」回来的）也算填过
            var blank = ItemDraft()
            blank.unit = store.lastUnit; blank.location = store.lastLocation; blank.subcategoryID = store.lastSubcategoryID
            // 按分类自动填的日期不算「填过」
            if autoExpiry != nil { blank.hasExpiry = draft.hasExpiry; blank.expiry = draft.expiry }
            original = blank
            if prefill == nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { focus = .name } }
        case .edit(let id):
            if let item = store.item(id) { draft = ItemDraft(item: item); original = draft }
            showMore = true
        }
    }

    /// 新增时：分类设了默认保质期，且人还没自己定过期日，就按它预填
    private func applyShelfDays() {
        guard !isEdit else { return }
        let untouched = autoExpiry == nil ? !draft.hasExpiry : (draft.hasExpiry && draft.expiry == autoExpiry)
        guard untouched else { return }
        if let d = draft.subcategoryID.flatMap({ store.sub($0)?.sub.shelfDays }) {
            let date = Date.day(d)
            draft.hasExpiry = true
            draft.expiry = date
            autoExpiry = date
        } else if autoExpiry != nil {
            draft.hasExpiry = false
            autoExpiry = nil
        }
    }

    private func nameChanged(_ new: String) {
        errors[.name] = nil
        guard !isEdit else { return }
        if let g = store.guessSubcategory(for: new), g != draft.subcategoryID {
            draft.subcategoryID = g
            DispatchQueue.main.async { guessedCategory = true }
        }
    }

    private func applyHistory(_ h: HistoryEntry) {
        draft.name = h.name
        draft.quantity = editableQuantity(h.lastQty)
        if !h.unit.isEmpty { draft.unit = h.unit }
        if let s = h.subcategoryID { draft.subcategoryID = s }
        if !h.location.isEmpty { draft.location = h.location }
    }

    private func save() {
        if let current = editingID.flatMap(store.item).map(ItemDraft.init(item:)), reviewRefreshedUnit(current) { return }
        guard draft.save(editingID: editingID, original: isEdit ? original : nil, store: store, errors: &errors) else {
            guard !errors.isEmpty else { return }
            if errors[.dailyUsage] != nil || errors[.threshold] != nil || errors[.restock] != nil {
                showMore = true
            }
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            focus = errors[.name] != nil ? .name : (errors[.quantity] != nil ? .quantity : nil)
            return
        }
        finished = true
        dismiss()
    }

    @discardableResult
    private func reviewRefreshedUnit(_ current: ItemDraft) -> Bool {
        guard store.isServerMode, draft.clearAmountIfUnitChanged(from: current, original: &original) else { return false }
        errors[.quantity] = L("单位已改为 \(current.unit)，请重新填写用量")
        focus = .quantity
        return true
    }

    private func mergeIntoExisting(_ existing: InventoryItem) {
        guard let qty = parseNumber(draft.quantity), qty > 0 else { errors[.quantity] = L("先填要加的数量"); return }
        let ok = store.commit("合并库存", toast: L("已合并：\(existing.name) +\(qtyText(qty, existing.unit))")) {
            store.mergeInto(existing.id, qty: qty, expiry: draft.hasExpiry ? draft.expiry : nil)
        }
        if ok { finished = true; dismiss() }
    }
}
