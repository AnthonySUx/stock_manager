import SwiftUI

struct ShoppingView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(AppStore.self) private var store
    @State private var showCategories = false
    @State private var addingOffList = false
    @State private var offName = ""
    @State private var offQty = "1"
    @State private var offListError: String?
    @State private var offUnit = "个"

    static func offListQuantity(_ input: String) -> Double? {
        guard let value = parseNumber(input), value.isFinite, value > 0, value <= maxStockQuantity else { return nil }
        let rounded = (value * 1000).rounded() / 1000
        return rounded > 0 ? rounded : nil
    }

    var body: some View {
        LoadGate(key: "shopping") {
            List {
                Section { NextShoppingCard() }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: Space.xs, leading: Space.page, bottom: Space.xs, trailing: Space.page))

                // 为今天的菜临时加的：单独一组，排最前
                let now = store.buyNowShopping
                if !now.isEmpty {
                    Section {
                        ForEach(now) { item in pendingRow(item) }
                    } header: {
                        header(L("现在就要买"), count: now.count, tone: Tone.urgent, note: L("今天做菜缺的"))
                    }
                }

                let sugg = store.suggestions
                if !sugg.isEmpty {
                    Section {
                        ForEach(sugg) { s in
                            SuggestionRow(suggestion: s, inList: true).padding(.vertical, 6)
                                .listRowBackground(Tone.card)
                        }
                    } header: {
                        header(L("该补货了"), count: sugg.count, tone: Tone.restock)
                    }
                }

                // 日常待买：按用户自建分类分组（「现在就要买」在上面单独一组，不被分类吞掉）
                let groups = store.laterShoppingGroups
                if groups.isEmpty {
                    Section {
                        HStack(spacing: Space.s) {
                            Illustration(kind: .basket).frame(width: 60, height: 48)
                            Text(store.pendingShopping.isEmpty ? L("都买齐了") : L("日常的都买齐了")).font(.headline).foregroundStyle(Tone.secondaryText)
                        }
                        .padding(.vertical, 6)
                        .listRowBackground(Tone.card)
                    } header: { header(L("待买"), count: 0, tone: nil) }
                }
                ForEach(groups, id: \.category?.id) { g in
                    Section {
                        ForEach(g.items) { item in pendingRow(item) }
                    } header: {
                        header(g.category?.name ?? L("未分类"), count: g.items.count, tone: nil, folder: true)
                    }
                }

                // 已买：独立一组；顶部两个入口——清单外手动补登一件、AI 批量入库
                Section {
                    boughtActions
                    ForEach(store.doneShopping) { item in
                        ShoppingRow(item: item) { store.commit("移回待买", toast: nil) { store.markDone(item.id, done: false) } }
                            .listRowBackground(Tone.card)
                            .swipeActions(edge: .leading) {
                                if !item.offList {
                                    Button { store.commit("移回待买", toast: nil) { store.markDone(item.id, done: false) } } label: { Label(L("移回待买"), systemImage: "arrow.uturn.backward") }
                                        .tint(store.palette.accent)
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { _ = store.commit("删除", toast: nil) { store.deleteShopping(item.id) } } label: { Label(L("删除"), systemImage: "trash") }
                            }
                    }
                } header: {
                    header(L("已买"), count: store.doneShopping.count, tone: nil, note: L("入库前在这里核对"))
                }
            }
            .paperBackground()
            .readableListWidth()
            .animation(Motion.snappy, value: store.shopping.map(\.id))
            .animation(Motion.snappy, value: store.shopping.map(\.isDone))
            .animation(Motion.snappy, value: store.suggestions.map(\.id))
        }
        .navigationTitle("购物")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                let unstocked = store.doneShopping.filter { $0.unstockedQty > 0 }
                if !unstocked.isEmpty {
                    Button { store.sheet = .stockIn(unstocked.map(\.id)) } label: { Label("入库已买", systemImage: "tray.and.arrow.down") }
                        .accessibilityLabel("把已买的 \(unstocked.count) 项入库")
                }
                Button { showCategories = true } label: { Image(systemName: "folder") }
                    .accessibilityLabel("管理购物分类")
                Button { store.sheet = .addShopping(nil) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("加购物项")
            }
        }
        .sheet(isPresented: $showCategories) {
            ShoppingCategoriesSheet().environment(store).tint(store.palette.accent)
        }
        .alert("补登一件", isPresented: $addingOffList) {
            TextField("买了什么，比如：蒜", text: $offName)
            TextField("数量", text: $offQty).keyboardType(.decimalPad)
            TextField("单位，比如：头", text: $offUnit)
            Button("取消", role: .cancel) {}
            Button("下一步：核对入库") {
                let n = offName.trimmingCharacters(in: .whitespaces)
                guard !n.isEmpty else { return }
                guard let q = Self.offListQuantity(offQty) else {
                    offListError = (parseNumber(offQty) ?? 0) > maxStockQuantity
                        ? L("数量不能超过 999999999.999") : L("填一个大于 0 的数字")
                    DispatchQueue.main.async { addingOffList = true }
                    return
                }
                var id: UUID?
                if store.commit("补登", toast: nil, { id = store.addOffListBought(name: n, qty: q, unit: offUnit.trimmingCharacters(in: .whitespaces)) }), let id {
                    // 直接进同一套入库审核表单
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { store.sheet = .stockIn([id]) }
                }
            }
        } message: {
            if let offListError { Text(offListError) }
            else { Text("清单里没有、顺手买回来的，直接记到已买，再核对入库") }
        }
    }

    /// 已买区顶部的两个入口
    private var boughtActions: some View {
        HStack(spacing: Space.xs) {
            Button {
                offListError = nil
                offName = ""; offQty = "1"; offUnit = "个"
                addingOffList = true
            } label: {
                Label("手动加一件", systemImage: "plus.circle").frame(maxWidth: .infinity)
            }
            .buttonStyle(SoftButtonStyle(fullWidth: true))
            Button { store.sheet = .aiIntake } label: {
                Label("AI 批量入库", systemImage: "sparkles").frame(maxWidth: .infinity)
            }
            .buttonStyle(SoftButtonStyle(fullWidth: true))
        }
        .buttonStyle(.borderless)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
    }

    /// 待买一行：点圈直接落到「已买」，不问买齐没有
    private func pendingRow(_ item: ShoppingItem) -> some View {
        ShoppingRow(item: item) { store.markBought(item.id) }
            .listRowBackground(Tone.card)
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                Button { store.sheet = .partialBuy(item.id) } label: { Label("部分买到", systemImage: "circle.lefthalf.filled") }
                    .tint(store.palette.accent)
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) { _ = store.commit("删除", toast: nil) { store.deleteShopping(item.id) } } label: { Label(L("删除"), systemImage: "trash") }
            }
            .contextMenu {
                // 把已有物品移到别的分类
                Menu {
                    ForEach(store.shoppingCategories) { c in
                        Button { store.commit("移分类", toast: L("已移到「\(c.name)」")) { store.moveShopping(item.id, to: c.id) } } label: {
                            if item.categoryID == c.id { Label(c.name, systemImage: "checkmark") } else { Text(c.name) }
                        }
                    }
                    Button(L("未分类")) { store.commit("移分类", toast: L("已移到「未分类」")) { store.moveShopping(item.id, to: nil) } }
                } label: { Label("移到分类", systemImage: "folder") }
                Button { store.sheet = .editShopping(item.id) } label: { Label("编辑", systemImage: "pencil") }
            }
    }

    private func header(_ title: String, count: Int, tone: Color?, note: String? = nil, folder: Bool = false) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xxs))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Space.xs))
        return layout {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                if let tone { Circle().fill(tone).frame(width: 7, height: 7) }
                if folder { Image(systemName: "folder").font(.caption.weight(.semibold)).foregroundStyle(Tone.inkFaint) }
                Text(title)
                    .font(.title(.title3))
                    .foregroundStyle(tone == Tone.urgent ? Tone.urgent : Tone.ink)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .layoutPriority(1)
                Text("\(count)").font(.data(.subheadline, weight: .semibold)).foregroundStyle(Tone.secondaryText)
                    .contentTransition(.numericText(value: Double(count)))
                    .fixedSize()
            }
            if let note {
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Text(note).font(.caption).foregroundStyle(Tone.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .textCase(nil)
        .padding(.top, Space.xs)
    }
}

/// 顶部：进度环（已买/全部）+ 下次购物日 + 购物间隔
private struct NextShoppingCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(AppStore.self) private var store
    var body: some View {
        let done = store.doneShopping.count
        let total = store.shopping.count
        Card(flat: true) {
            VStack(alignment: .leading, spacing: Space.l) {
                let summary = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs))
                    : AnyLayout(HStackLayout(spacing: Space.l))
                summary {
                    ZStack {
                        Ring(progress: total == 0 ? 0 : Double(done) / Double(total), tone: Tone.accent2, lineWidth: 7)
                        VStack(spacing: -2) {
                            CountUp(value: done).font(.data(.title2)).foregroundStyle(Tone.ink)
                            Text("/\(total)").font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(Tone.secondaryText)
                        }
                    }
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(width: 76, height: 76)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("已买 \(done) 项，共 \(total) 项")

                    VStack(alignment: .leading, spacing: 4) {
                        Text("下次购物").eyebrow(Tone.secondaryText).fixedSize(horizontal: false, vertical: true)
                        Text(store.nextShoppingLabel)
                            .font(.display(.title))
                            .foregroundStyle(Tone.ink)
                            .lineLimit(1).minimumScaleFactor(0.6)
                            .contentTransition(.interpolate)
                    }
                    Spacer(minLength: 0)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.xs) {
                        shoppingDate.fixedSize()
                        Spacer(minLength: 0)
                        shoppingInterval.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: Space.s) {
                        shoppingDate
                        shoppingInterval
                    }
                }
            }
        }
    }

    private var shoppingDate: some View {
        @Bindable var store = store
        return DatePicker(
            "下次购物日期", selection: $store.nextShoppingDate.animation(Motion.snappy),
            in: Date.day(0)..., displayedComponents: .date
        )
        .labelsHidden()
    }

    private var shoppingInterval: some View {
        @Bindable var store = store
        return Stepper(value: $store.shoppingIntervalDays, in: 1...30) {
            let days = store.shoppingIntervalDays
            let daysText = Text("\(days)").font(.data(.headline)).foregroundColor(Tone.ink)
            Text("每 \(daysText) 天")
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .font(.subheadline)
                .foregroundStyle(Tone.secondaryText)
                .contentTransition(.numericText(value: Double(days)))
        }
        .accessibilityLabel("购物间隔 \(store.shoppingIntervalDays) 天")
    }
}

struct ShoppingRow: View {
    @Environment(AppStore.self) private var store
    let item: ShoppingItem
    var onCheck: () -> Void

    var body: some View {
        HStack(spacing: Space.s) {
            Button(action: onCheck) {
                Image(systemName: item.isDone ? "checkmark.circle.fill" : (item.boughtQty > 0 ? "circle.lefthalf.filled" : "circle"))
                    .font(.title2.weight(.light))
                    .foregroundStyle(item.isDone ? AnyShapeStyle(Tone.inkFaint) : AnyShapeStyle(.tint))
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: item.isDone)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.isDone ? L("取消勾选 \(item.name)") : L("勾选 \(item.name)"))

            Button { store.sheet = .editShopping(item.id) } label: {
                HStack(spacing: Space.xs) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(item.name)
                                .font(.body.weight(.semibold))
                                .strikethrough(item.isDone, color: Tone.inkFaint)
                                .foregroundStyle(item.isDone ? Tone.secondaryText : Tone.ink)
                            // 已入库的显示实际入库数量；其余显示清单数量
                            if let q = item.isDone && item.stockedQty > 0 ? item.stockedQty : item.quantity,
                               !(item.boughtQty > 0 && !item.isDone), !(item.isDone && item.unstockedQty > 0) {
                                Text(item.quantityText(q)).font(.subheadline).monospacedDigit().foregroundStyle(Tone.secondaryText)
                            }
                        }
                        if let q = item.quantity, item.boughtQty > 0, !item.isDone {
                            HStack(spacing: Space.xs) {
                                SegmentBar(total: min(Int(q.rounded(.up)), 12), filled: min(Int(item.boughtQty), 12), tone: Tone.accent2, height: 5, spacing: 2)
                                    .frame(maxWidth: 110)
                                Text("\(fmt(item.boughtQty))/\(item.quantityText(q))").font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(Tone.secondaryText)
                            }
                        }
                        meta
                    }
                    Spacer(minLength: 4)
                    MemberAvatar(member: store.member(item.addedBy), size: 24)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("编辑这一项")

            if item.isDone && item.unstockedQty > 0 {
                // 已买区每件两个动作：调数量（买到的和清单不一样时）、入库（进审核表单）
                HStack(spacing: 6) {
                    Button { store.sheet = .adjustBought(item.id) } label: {
                        Text(item.quantityText(item.boughtQty)).font(.subheadline.weight(.semibold)).monospacedDigit()
                            .padding(.horizontal, 10).frame(height: 32)
                            .background(Tone.wash, in: Capsule())
                            .foregroundStyle(Tone.ink)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("调整数量，现在是 \(item.quantityText(item.boughtQty))")
                    Button("入库") { store.sheet = .stockIn([item.id]) }
                        .buttonStyle(SmallPillButtonStyle())
                }
                .transition(.scale.combined(with: .opacity))
            } else if store.isServerMode && item.unstockedQty > 0 {
                Button(L("核对入库")) { store.sheet = .stockIn([item.id]) }
                    .buttonStyle(SmallPillButtonStyle())
            }
        }
        .padding(.vertical, 4)
    }

    /// 一行灰色小字：来源（只有不是手动加的才说）· 入库状态 · 备注
    @ViewBuilder
    private var meta: some View {
        let parts: [String] = [
            {
                switch item.source {
                case .manual: return nil
                case .recipeGap(let n): return L("做\(n)缺的")
                case .restock: return L("补货")
                }
            }(),
            item.offList ? L("清单外补登") : nil,
            item.isDone && item.unstockedQty > 0 ? item.quantity.flatMap { q in q != item.boughtQty ? L("清单上 \(item.quantityText(q))") : nil } : nil,
            item.fullyStocked ? L("已入库") : (item.stockedQty > 0 ? L("已入库\(item.quantityText(item.stockedQty))") : nil),
            item.note.isEmpty ? nil : item.note,
        ].compactMap { $0 }
        // 连服务器时图在服务器上，这里只有张数
        let photoCount = store.isServerMode ? (store.notePhotoStorageOff ? 0 : item.notePhotoCount) : item.notePhotos.count
        if !parts.isEmpty || photoCount > 0 {
            HStack(spacing: 4) {
                // 有备注图只标一个小记号，图本身点开备注才看
                if photoCount > 0 {
                    Image(systemName: "photo").font(.caption2)
                    Text("\(photoCount)").font(.caption2.weight(.semibold)).monospacedDigit()
                    if !parts.isEmpty { Text("·") }
                }
                Text(parts.joined(separator: " · ")).lineLimit(1)
            }
            .font(.caption).foregroundStyle(Tone.secondaryText)
        }
    }
}

// MARK: - Add / edit (编辑不偷补默认单位)

struct ShoppingFormView: View {
    enum Mode { case add(ShoppingDraft?), edit(UUID) }
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let mode: Mode
    /// 保存失败后重新编辑：草稿、照片改动、打开表单时的样子（新加的没有）
    var recovered: (draft: ShoppingDraft, photos: NotePhotoEdits, original: ShoppingDraft?)?
    @State private var draft = ShoppingDraft()
    /// 编辑时打开表单的样子：保存时没改过的字段用最新值
    @State private var original: ShoppingDraft?
    @State private var nameError: String?
    @State private var qtyError: String?
    @State private var loaded = false
    @FocusState private var nameFocused: Bool
    /// 查重（#17）：清单上已经有的同一样东西；用户点了「还是新加一条」就不再拦
    @State private var duplicates: [ShoppingItem] = []
    @State private var allowDuplicate = false
    /// 备注图：只在这里（点开这件的备注）看到；保存时才落到本地
    @State private var photos: [UIImage] = []
    @State private var photosChanged = false
    @State private var showCapture = false
    /// 连服务器时：服务器上的照片和这次的改动，保存后才发
    @State private var serverPhotos = NotePhotoEdits()
    @State private var serverPhotosLoading = false

    private var editingID: UUID? { if case .edit(let id) = mode { return id } else { return nil } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("名称") {
                        TextField("比如：香菜", text: $draft.name).multilineTextAlignment(.trailing).focused($nameFocused)
                            .onChange(of: draft.name) { _, _ in nameError = nil; allowDuplicate = false }
                    }
                    if editingID == nil && !duplicates.isEmpty && !allowDuplicate { duplicateNotice }
                    FieldError(text: nameError)
                    if editingID == nil { quickPicks }
                    LabeledContent("数量") {
                        HStack {
                            QtyStepper(text: $draft.quantity, unit: "", context: .stock, emptyLabel: L("不写"), title: L("要买多少"))
                            TextField("单位", text: $draft.unit).frame(width: 56).multilineTextAlignment(.center)
                                .padding(.vertical, 4).background(Tone.wash, in: Capsule())
                        }
                    }
                    FieldError(text: qtyError)
                    LabeledContent("分类") { ShoppingCategoryPicker(selection: $draft.categoryID) }
                } header: { Text("要买什么") }
                Section {
                    LabeledContent("备注") { TextField("比如：要小包装的", text: $draft.note).multilineTextAlignment(.trailing) }
                    if store.isServerMode {
                        if !store.notePhotoStorageOff { ServerNotePhotosRow(edits: $serverPhotos, loading: serverPhotosLoading) }
                    } else {
                        notePhotosRow
                    }
                    LabeledContent("来源") {
                        Label(draft.source.label, systemImage: draft.source.symbol).foregroundStyle(draft.source.tone)
                    }
                    if let id = editingID, let item = store.shoppingItem(id) {
                        LabeledContent("添加人") {
                            HStack(spacing: 6) { MemberAvatar(member: store.member(item.addedBy), size: 20); Text("\(store.memberName(item.addedBy)) · \(item.addedAt.humanAgo)") }
                        }
                    }
                }
                if let id = editingID {
                    Section {
                        Button("部分买到…") { store.sheet = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { store.sheet = .partialBuy(id) } }
                        Button("从清单移除", role: .destructive) {
                            if store.commit("删除", toast: nil, { store.deleteShopping(id) }) { dismiss() }
                        }
                    }
                }
            }
            .paperBackground()
            .navigationTitle(editingID == nil ? L("加购物项（标题）") : L("编辑购物项"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).fontWeight(.semibold) }
            }
        }
        .presentationDetents([.medium, .large])
        // 打字停下来再查，别每个字都问一次服务器
        .task(id: draft.name) {
            guard editingID == nil else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let found = await store.shoppingDuplicates(for: draft.name)
            guard !Task.isCancelled else { return }
            withAnimation(Motion.snappy) { duplicates = found }
        }
        .sheet(isPresented: $showCapture) {
            // 复用录入的拍照界面
            PhotoCaptureView(title: L("备注图"), limit: PhotoStore.notePhotoLimit,
                             hint: L("要买特定品牌、特定那一款，文字说不清时拍给代买的人看"),
                             initial: photos) { imgs in
                photos = imgs
                photosChanged = true
            }
            .tint(store.palette.accent)
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let recovered {
                draft = recovered.draft
                serverPhotos = recovered.photos
                if let current = editingID.flatMap(store.shoppingItem).map(ShoppingDraft.init(item:)), let base = recovered.original {
                    // 没改过的字段显示最新值，改过的保留原来的基准（刷新可能还没完成）
                    draft = recovered.draft.rebased(from: base, onto: current)
                    original = base.rebased(from: recovered.draft, onto: current)
                }
                return
            }
            switch mode {
            case .add(let d): draft = d ?? ShoppingDraft(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { nameFocused = true }
            case .edit(let id):
                if let s = store.shoppingItem(id) {
                    draft = ShoppingDraft(item: s)
                    original = draft
                    photos = s.notePhotos.compactMap(PhotoStore.load)
                    if store.isServerMode && s.notePhotoCount > 0 {
                        serverPhotosLoading = true
                        Task {
                            if let loaded = await store.loadNotePhotos(id) { serverPhotos = NotePhotoEdits(loaded: loaded) }
                            serverPhotosLoading = false
                        }
                    }
                }
            }
        }
    }

    /// 备注里的传图入口：不强制、不提示，只是一个小入口；有图时显示缩略图
    @ViewBuilder
    private var notePhotosRow: some View {
        if photos.isEmpty {
            Button { showCapture = true } label: {
                HStack {
                    Text("备注图").foregroundStyle(Tone.ink)
                    Spacer()
                    Label("附图", systemImage: "camera").font(.subheadline).foregroundStyle(Tone.secondaryText)
                }
            }
            .accessibilityHint("可选：拍一张要买的那一款")
        } else {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack {
                    Text("备注图").foregroundStyle(Tone.ink)
                    Spacer()
                    Text("\(photos.count)/\(PhotoStore.notePhotoLimit)").font(.subheadline).monospacedDigit().foregroundStyle(Tone.secondaryText)
                }
                Button { showCapture = true } label: {
                    HStack(spacing: Space.xs) {
                        ForEach(Array(photos.enumerated()), id: \.offset) { _, img in
                            Image(uiImage: img).resizable().scaledToFill()
                                .frame(width: 72, height: 72)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        if photos.count < PhotoStore.notePhotoLimit {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])).foregroundStyle(Tone.inkFaint)
                                .frame(width: 72, height: 72)
                                .overlay(Image(systemName: "plus").foregroundStyle(Tone.secondaryText))
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("备注图 \(photos.count) 张，点开查看或修改")
            }
            .padding(.vertical, 4)
        }
    }

    /// 清单上已经有同一样东西：改那一条 / 还是新加一条 / 取消（右上角）
    private var duplicateNotice: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Label("清单上已经有了", systemImage: "exclamationmark.circle").font(.subheadline.weight(.semibold)).foregroundStyle(Tone.soon)
            ForEach(duplicates) { d in
                HStack(spacing: Space.xs) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(d.name).font(.body.weight(.medium)).foregroundStyle(Tone.ink)
                        Text(duplicateDetail(d)).font(.caption).foregroundStyle(Tone.secondaryText)
                    }
                    Spacer(minLength: 4)
                    if store.shoppingItem(d.id) != nil {
                        Button("改这条") {
                            store.sheet = nil
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { store.sheet = .editShopping(d.id) }
                        }
                        .buttonStyle(SmallPillButtonStyle())
                    }
                }
            }
            Button("还是新加一条") { withAnimation(Motion.snappy) { allowDuplicate = true; nameError = nil } }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }

    private func duplicateDetail(_ d: ShoppingItem) -> String {
        var parts: [String] = []
        if let q = d.quantity { parts.append(d.quantityText(q)) }
        if !d.note.isEmpty { parts.append(d.note) }
        parts.append("\(store.memberName(d.addedBy)) · \(d.addedAt.humanAgo)")
        return parts.joined(separator: " · ")
    }

    /// 保存时把备注图落到本地：有改动才重写（旧文件删掉，新的按这件的 ID 存）
    private func persistPhotos(for id: UUID, old: [String]) -> [String] {
        guard photosChanged else { return old }
        old.forEach(PhotoStore.delete)
        return PhotoStore.saveShoppingNote(photos, item: id)
    }

    @ViewBuilder
    private var quickPicks: some View {
        let low = store.items.filter { $0.quantity <= 0 || store.isLowStock($0) }.prefix(6)
        if !low.isEmpty && draft.name.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("快用完的").font(.caption).foregroundStyle(Tone.secondaryText)
                FlowLayout(spacing: 6) {
                    ForEach(Array(low)) { i in
                        Button { draft.name = i.name; draft.unit = i.unit; draft.linkedItemID = i.id; if let r = i.restockQty { draft.quantity = editableQuantity(r) } } label: {
                            Text(i.name).font(.footnote).padding(.horizontal, 10).padding(.vertical, 5).background(Tone.wash, in: Capsule()).foregroundStyle(Tone.ink)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func save() {
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { nameError = L("写一下要买什么"); return }
        var qty: Double?
        if !draft.quantity.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let q = parseNumber(draft.quantity), q > 0 else { qtyError = L("数量要填大于 0 的数字，或者留空"); return }
            qty = q
        }
        if editingID == nil {
            // 查重还没回来时，至少按本机的规则拦一下
            if duplicates.isEmpty { duplicates = store.pendingShoppingMatches(name) }
            if !duplicates.isEmpty && !allowDuplicate {
                nameError = L("清单里已经有了：改那一条，还是新加一条？")
                return
            }
        }
        if Self.saveValidated(draft, name: name, qty: qty, editingID: editingID, original: original, serverPhotos: serverPhotos,
                              store: store, persist: persistPhotos(for:old:)) { dismiss() }
    }

    @MainActor
    static func saveValidated(_ draft: ShoppingDraft, name: String, qty: Double?, editingID: UUID?, original: ShoppingDraft? = nil,
                              serverPhotos: NotePhotoEdits, store: AppStore,
                              persist: @escaping (UUID, [String]) -> [String]) -> Bool {
        if let id = editingID {
            let ok = store.commit("购物项", toast: nil, reedit: .recoverShopping(id, draft, serverPhotos, original: original)) {
                if let i = store.shopping.firstIndex(where: { $0.id == id }) {
                    // 只写改过的字段，表单打开期间别人的改动留着
                    if original?.name != draft.name, store.shopping[i].name != name {
                        store.shopping[i].sourceName = nil
                        store.shopping[i].name = name
                    }
                    if original?.quantity != draft.quantity || original?.unit != draft.unit {
                        store.shopping[i].quantity = qty
                        store.shopping[i].setUnit(draft.unit)
                    }
                    if original?.note != draft.note { store.shopping[i].note = draft.note }
                    if original == nil || original?.categoryID != draft.categoryID { store.shopping[i].categoryID = draft.categoryID }
                    store.shopping[i].notePhotos = persist(id, store.shopping[i].notePhotos)
                }
            }
            guard ok else { return false }
            store.pushNotePhotoEdits(serverPhotos, shoppingID: id, name: name, draft: draft, openedAs: original)
            store.showSaveToast(L("已保存"))
        } else {
            var item = ShoppingItem(name: name, quantity: qty, unit: draft.unit, source: draft.source, addedBy: store.meID, note: draft.note, linkedItemID: draft.linkedItemID)
            if case .recipeGap = draft.source { item.forToday = true }
            if draft.forToday { item.forToday = true }
            // 没选分类就按名字猜一个（猜不到留在未分类）
            item.categoryID = draft.categoryID ?? store.guessShoppingCategory(for: name)
            item.notePhotos = persist(item.id, [])
            let ok = store.commit("加购物项", toast: nil, reedit: .recoverShopping(nil, draft, serverPhotos, original: nil)) {
                store.shopping.insert(item, at: 0)
                store.log(L("把 \(name) 加入了购物清单"), symbol: "cart.badge.plus")
            }
            // 新加的：建好以后再传照片（同一条队，排在新建后面）
            guard ok else { return false }
            store.pushNotePhotoEdits(serverPhotos, shoppingID: item.id, name: name, draft: draft, openedAs: draft)
            store.showSaveToast(L("已加入购物清单"))
        }
        return true
    }
}

// MARK: - Partial purchase

struct PartialBuySheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let shoppingID: UUID
    @State private var qty = ""
    @State private var stockNow = true
    @State private var error: String?
    @State private var reviewedItem: ShoppingItem?

    var body: some View {
        NavigationStack {
            if let item = reviewedItem {
                Form {
                    Section {
                        LabeledContent(L("清单上"), value: item.quantity.map { item.quantityText($0) } ?? L("没写数量"))
                        if item.boughtQty > 0 { LabeledContent("之前已买", value: item.quantityText(item.boughtQty)) }
                        LabeledContent("这次买到") {
                            QtyStepper(text: $qty, unit: item.unit, unitSource: item.unitSource, context: .stock, title: L("这次买到"))
                        }
                        FieldError(text: error)
                    } header: {
                        Text(item.name).textCase(nil)
                    } footer: {
                        if let rem = item.remaining, let v = parseNumber(qty) {
                            Text(v >= rem ? L("买齐了，会自动勾掉。") : L("还剩 \(item.quantityText(rem - v)) 留在清单里。"))
                        }
                    }
                    Section { Toggle("买到的这部分现在入库", isOn: $stockNow) }
                }
                .paperBackground()
                .navigationTitle("部分买到")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            guard let v = parseNumber(qty), v > 0 else { error = L("填一个大于 0 的数字"); return }
                            let ok = Self.save(item, qty: v, stockNow: stockNow, store: store)
                            if ok { dismiss() }
                        }.fontWeight(.semibold)
                    }
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            // 默认值：剩下的一半（至少 1），再用加减号调
            if reviewedItem == nil, let it = store.shoppingItem(shoppingID) {
                reviewedItem = it
                qty = editableQuantity(max(1, ((it.remaining ?? 2) / 2).rounded(.down)))
            }
        }
    }

    static func save(_ item: ShoppingItem, qty: Double, stockNow: Bool, store: AppStore) -> Bool {
        let line = stockNow ? StockInSheet.reviewLine(item, store: store) : nil
        let missing = line?.needsCategory == true
        let message = missing ? L("已记下购买数量。请到核对入库选择分类后再入库。") : L("已记下买到 \(item.quantityText(qty))")
        return store.commit("部分购买", toast: message) {
            store.partialBuy(item.id, qty: qty)
            guard let line, !missing else { return }
            var entry = line.entry(qty: qty)
            if !store.isServerMode {
                entry.unit = item.unit
                entry.expiry = nil
            }
            _ = store.stockIn([entry])
        }
    }
}

// MARK: - 已买区「调数量」

struct AdjustBoughtSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let shoppingID: UUID
    @State private var qty = ""

    var body: some View {
        NavigationStack {
            if let item = store.shoppingItem(shoppingID) {
                Form {
                    Section {
                        LabeledContent("实际买到") {
                            QtyStepper(text: $qty, unit: item.unit, unitSource: item.unitSource, context: .stock, min: max(0.001, item.stockedQty), title: L("实际买到"))
                        }
                    } footer: {
                        Text(item.quantity.map { L("清单上是 \(item.quantityText($0))。少买的部分，入库时再决定要不要放回待买。") } ?? L("清单上没写数量。"))
                    }
                }
                .paperBackground()
                .navigationTitle(item.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            guard let v = parseNumber(qty), v > 0 else { return }
                            if store.commit("调整数量", toast: nil, { store.setBoughtQty(item.id, qty: v) }) { dismiss() }
                        }
                        .fontWeight(.semibold)
                        .disabled((parseNumber(qty) ?? 0) <= 0)
                    }
                }
                .onAppear { if qty.isEmpty { qty = editableQuantity(item.boughtQty) } }
            }
        }
        .presentationDetents([.height(260)])
    }
}

// MARK: - 入库审核（必须人工过一遍；防重复；数量对账在这一步）

struct StockInSheet: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let shoppingIDs: [UUID]

    enum Rest: Hashable { case keep, drop }

    struct Line: Identifiable {
        let id: UUID
        var include = true
        var name: String
        var qty: String
        var unit: String
        var location: String
        var hasExpiry = false
        var expiry = Date.day(7)
        var expiryHint: String?
        var merge: Bool
        var targetID: UUID?
        var alreadyStocked: Bool
        /// 清单原计划数量（还没入库的部分），用来对账
        var planned: Double?
        var rest: Rest?
        var needsCategory = false
        var stockCategoryID: UUID?
        var expectedRestock: RestockQuantityExpectation?

        var validQuantity: Double? {
            guard let value = parseNumber(qty), value > 0, value <= maxStockQuantity else { return nil }
            return value
        }

        var missingCategory: Bool { needsCategory && stockCategoryID == nil }

        func entry(qty: Double) -> AppStore.StockInEntry {
            .init(shoppingID: id, name: name, qty: qty, unit: unit, location: location,
                  expiry: hasExpiry ? expiry : nil, mergeTargetID: merge ? targetID : nil,
                  stockCategoryID: stockCategoryID, expectedRestock: expectedRestock,
                  remainingAction: rest.map { $0 == .keep ? "keep" : "drop" })
        }

        func shortfall() -> Double {
            guard let p = planned, let q = validQuantity else { return 0 }
            return max(0, p - q)
        }
    }
    @State private var lines: [Line] = []
    @State private var showErrors = false

    var body: some View {
        NavigationStack {
            Form {
                ForEach($lines) { $l in
                    Section {
                        if l.alreadyStocked {
                            Label("「\(l.name)」已经入过库了，不会重复添加", systemImage: "checkmark.seal").font(.subheadline).foregroundStyle(Tone.fresh)
                        } else {
                            Toggle(l.name, isOn: $l.include).font(.headline)
                            if l.include {
                                LabeledContent("数量") {
                                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading))
                                        : AnyLayout(HStackLayout())
                                    layout {
                                        QtyStepper(text: $l.qty, unit: "", context: .stock, title: L("入库数量"))
                                        if store.isServerMode, let unit = l.expectedRestock?.unit, !unit.isEmpty {
                                            Text(unit)
                                        } else {
                                            TextField("单位", text: $l.unit, axis: .vertical)
                                                .frame(width: typeSize.isAccessibilitySize ? nil : 52)
                                                .multilineTextAlignment(.center)
                                                .padding(.vertical, 4)
                                                .background(Tone.wash, in: RoundedRectangle(cornerRadius: 18))
                                        }
                                    }
                                }
                                if showErrors && l.validQuantity == nil {
                                    FieldError(text: L("入库数量必须大于 0 且不超过 999999999.999"))
                                }
                                if l.needsCategory {
                                    Picker(L("分类"), selection: $l.stockCategoryID) {
                                        Text(L("未分类")).tag(UUID?.none)
                                        ForEach(store.categories) { group in
                                            Section(group.name) {
                                                ForEach(group.subs) { sub in
                                                    Text(sub.name).tag(Optional(sub.id))
                                                }
                                            }
                                        }
                                    }
                                    if l.missingCategory {
                                        FieldError(text: L("无法确定库存分类，请先选择分类。"))
                                    }
                                }
                                shortfallRow($l)
                                LabeledContent("位置") { LocationPicker(selection: $l.location) }
                                Toggle("有过期日", isOn: $l.hasExpiry)
                                if l.hasExpiry {
                                    DatePicker("过期日", selection: $l.expiry, displayedComponents: .date)
                                    if let h = l.expiryHint { Text(h).font(.caption).foregroundStyle(Tone.secondaryText) }
                                }
                                if !store.isServerMode, let t = l.targetID, let existing = store.item(t) {
                                    Toggle(isOn: $l.merge) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("合并到已有库存")
                                            Text("已有 \(existing.name) \(qtyText(existing.quantity, existing.unit))").font(.caption).foregroundStyle(Tone.secondaryText)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .paperBackground()
            .navigationTitle("核对入库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("稍后") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("入库", action: confirm)
                        .fontWeight(.semibold)
                        .disabled(lines.allSatisfy { $0.alreadyStocked || !$0.include }
                                  || lines.contains { $0.include && !$0.alreadyStocked && $0.missingCategory })
                }
            }
        }
        .onAppear(perform: prefill)
    }

    /// 入库数量比清单少：问一句差额还要不要
    @ViewBuilder
    private func shortfallRow(_ l: Binding<Line>) -> some View {
        let gap = l.wrappedValue.shortfall()
        let item = store.shoppingItem(l.wrappedValue.id)
        let unitSource = item?.unit == l.wrappedValue.unit ? (item?.unitSource ?? .stored) : .stored
        if gap > 0 {
            VStack(alignment: .leading, spacing: 8) {
                Text("比清单少 \(qtyText(gap, l.wrappedValue.unit, source: unitSource))，还要吗？").font(.subheadline.weight(.semibold)).foregroundStyle(Tone.ink)
                HStack(spacing: Space.xs) {
                    SelectChip(text: L("要，放回待买"), selected: l.wrappedValue.rest == .keep) { l.wrappedValue.rest = .keep }
                    SelectChip(text: L("不要了"), selected: l.wrappedValue.rest == .drop) { l.wrappedValue.rest = .drop }
                }
                if showErrors && l.wrappedValue.rest == nil {
                    FieldError(text: L("选一下差额要不要"))
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func prefill() {
        guard lines.isEmpty else { return }
        lines = shoppingIDs.compactMap { store.shoppingItem($0) }.map { Self.reviewLine($0, store: store) }
    }

    static func reviewLine(_ s: ShoppingItem, store: AppStore) -> Line {
        let (target, category) = store.stockInDefaults(for: s)
        // 数量默认 = 已买数量（没入库的部分）
        let qty = s.unstockedQty > 0 ? s.unstockedQty : (s.quantity ?? 1)
        let est = store.estimatedExpiry(for: s.name, existing: target, subcategoryID: category)
        // 对账基数：清单原计划里还没入库的部分；已经对过账的不再问
        let planned = s.reconciled || (store.isServerMode && !s.isDone) ? nil : s.quantity.map { max(0, $0 - s.stockedQty) }
        return Line(id: s.id, name: s.name, qty: editableQuantity(qty), unit: s.unit.isEmpty ? (target?.unit ?? "") : s.unit,
                    location: target?.location ?? store.lastLocation, hasExpiry: est != nil, expiry: est?.date ?? .day(7),
                    expiryHint: est?.hint, merge: !store.isServerMode && target != nil, targetID: store.isServerMode ? nil : target?.id,
                    alreadyStocked: s.unstockedQty <= 0 && s.stockedQty > 0, planned: planned,
                    needsCategory: store.isServerMode && category == nil, stockCategoryID: category,
                    expectedRestock: s.restockExpectation)
    }

    private func confirm() {
        let active = lines.filter { $0.include && !$0.alreadyStocked }
        if active.contains(where: { $0.validQuantity == nil || ($0.shortfall() > 0 && $0.rest == nil) }) {
            withAnimation(Motion.snappy) { showErrors = true }
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return
        }
        if Self.submit(active, store: store) { dismiss() }
    }

    static func submit(_ active: [Line], store: AppStore) -> Bool {
        var entries: [AppStore.StockInEntry] = []
        for line in active {
            guard !line.missingCategory, let qty = line.validQuantity,
                  line.shortfall() == 0 || line.rest != nil else { return false }
            entries.append(line.entry(qty: qty))
        }
        var n = 0
        let ok = store.commit("入库", toast: nil) {
            n = store.stockIn(entries, reviewed: true)
            for l in active where l.planned != nil {
                let gap = l.shortfall()
                store.settleShortfall(l.id, keepRest: gap > 0 && l.rest == .keep, shortfall: gap)
            }
        }
        if ok {
            let back = active.filter { $0.shortfall() > 0 && $0.rest == .keep }.count
            store.showSaveToast(n > 0 ? L("已入库 \(n) 项") + (back > 0 ? L("，差额已放回待买") : "") : L("没有需要入库的"))
        }
        return ok
    }
}
