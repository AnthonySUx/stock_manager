import SwiftUI

/// 「移到…」another space of this account (#208, part 3).
/// Quantity and location are required; category and owner are optional and belong to the target space.
struct MoveItemSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let itemID: UUID
    /// Called after a move; `true` when nothing is left here.
    var onMoved: (Bool) -> Void = { _ in }

    @State private var spaceID: Int?
    @State private var amount = MoveAmount.all
    @State private var location = ""
    @State private var categoryID: Int?
    @State private var ownerID: Int?
    @State private var options: MoveTargetOptions?
    @State private var loadError: String?
    @State private var error: String?
    @State private var moving = false
    @State private var formID = UUID()
    /// Kept so the sheet does not flash "gone" while it closes after a full move.
    @State private var snapshot: InventoryItem?

    var body: some View {
        NavigationStack {
            if let item = store.item(itemID) ?? snapshot {
                form(item)
            } else {
                EmptyStateView(art: .shelf, title: L("这件物品已经不在了"))
            }
        }
        .presentationDetents([.large])
        .disabled(store.isChangingServerContext)
        .interactiveDismissDisabled(moving || store.isChangingServerContext)
    }

    private func form(_ item: InventoryItem) -> some View {
        let request = Result { try amount.request(available: item.quantity) }
        let amountBinding = Binding<Double?>(
            get: { amount.displayed(available: item.quantity) },
            set: { value in
                if let value {
                    amount = .partial(value)
                    error = nil
                }
            }
        )
        let spaces = store.otherSpaces
        return Form {
            Section {
                HStack(spacing: 12) {
                    ItemGlyph(symbol: store.symbol(for: item), size: 44)
                    VStack(alignment: .leading) {
                        Text(item.name).font(.title(.headline))
                        Text(L("现有 \(moveQuantityText(item.quantity, item.unit))")).font(.footnote).foregroundStyle(Tone.inkSoft)
                    }
                }
            }
            Section("移到") {
                Picker("空间", selection: $spaceID) {
                    ForEach(spaces) { s in
                        Text(s.isPersonal ? L("\(s.name)（个人）") : s.name).tag(Optional(s.id))
                    }
                }
            }
            Section {
                LabeledContent("移走") {
                    QtyStepper(value: amountBinding, unit: item.unit, context: .use, max: item.quantity,
                               title: L("移走多少"), fractionDigits: 3, clampsTypedInput: false)
                }
                HStack {
                    Button("一半") {
                        amount = .half(of: item.quantity)
                        error = nil
                    }.buttonStyle(SmallPillButtonStyle())
                    Button("全部") {
                        amount = .all
                        error = nil
                    }.buttonStyle(SmallPillButtonStyle())
                }
                FieldError(text: error)
            } footer: {
                switch request {
                case .success(.none):
                    Text(L("全部移走后，这里只留一条购买记录"))
                case .success(.some(let value)):
                    Text(L("这里还剩 \(moveQuantityText(item.quantity - value, item.unit))"))
                case .failure:
                    EmptyView()
                }
            }
            Section("放在") {
                TextField("存放位置", text: $location)
                if let locations = options?.locations, !locations.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(locations.prefix(8), id: \.self) { l in
                                Button(l) { location = l }.buttonStyle(SmallPillButtonStyle())
                            }
                        }
                    }
                }
            }
            targetSection
        }
        .disabled(moving)
        .paperBackground()
        .navigationTitle("移到其他空间")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(moving) }
            ToolbarItem(placement: .confirmationAction) {
                if moving { ProgressView() } else {
                    Button("移动") { Task { await move() } }
                        .fontWeight(.semibold)
                        .disabled(spaceID == nil || location.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .onAppear {
            if snapshot == nil { snapshot = item }
            if spaceID == nil { spaceID = spaces.first?.id }
            if location.isEmpty { location = item.location }
        }
        .task(id: spaceID) { await loadOptions() }
    }

    /// Category and owner come from the target space, so they reset when the space changes.
    @ViewBuilder private var targetSection: some View {
        if let loadError {
            Section {
                Text(loadError).font(.footnote).foregroundStyle(Tone.inkSoft)
                Button("重试") { Task { await loadOptions() } }
            }
        } else if let options {
            Section {
                Picker("分类", selection: $categoryID) {
                    Text("按同名分类").tag(Int?.none)
                    ForEach(options.categories) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("归属", selection: $ownerID) {
                    Text("大家共用").tag(Int?.none)
                    ForEach(options.members) { Text($0.name).tag(Optional($0.id)) }
                }
            } footer: {
                Text("找不到同名分类时放进「未分类」")
            }
        } else {
            Section { HStack { ProgressView(); Text("正在读取那个空间…").foregroundStyle(Tone.inkSoft) } }
        }
    }

    @MainActor
    private func loadOptions() async {
        guard let spaceID else { return }
        options = nil; loadError = nil; categoryID = nil; ownerID = nil
        do {
            let loaded = try await store.moveTargetOptions(space: spaceID)
            guard spaceID == self.spaceID else { return }
            options = loaded
        } catch is CancellationError {
        } catch {
            guard spaceID == self.spaceID else { return }
            loadError = L("没能读取那个空间的分类和成员：\(error.localizedDescription)")
        }
    }

    @MainActor
    private func move() async {
        guard !moving, !store.isChangingServerContext, let item = store.item(itemID),
              let spaceID, let space = store.otherSpaces.first(where: { $0.id == spaceID }) else { return }
        let quantity: Double?
        do {
            quantity = try amount.request(available: item.quantity)
        } catch MoveAmount.ValidationError.aboveAvailable {
            self.error = L("最多只有 \(moveQuantityText(item.quantity, item.unit))")
            return
        } catch {
            self.error = L("填一个大于 0 的数字")
            return
        }
        error = nil
        moving = true
        defer { moving = false }
        do {
            let movedQuantity = try await store.moveItem(
                item.id, to: spaceID, quantity: quantity,
                location: location.trimmingCharacters(in: .whitespaces),
                categoryID: categoryID, ownerID: ownerID, formID: formID
            )
            let moved = moveQuantityText(movedQuantity, item.unit)
            store.showToast(L("已把 \(moved)「\(item.name)」移到「\(space.name)」"), symbol: "arrow.right.circle")
            dismiss()
            onMoved(quantity == nil)
        } catch APIError.sessionInvalid {
            dismiss()
        } catch is CancellationError {
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private func moveQuantityText(_ quantity: Double, _ unit: String) -> String {
    qtyText(quantity.formatted(.number.grouping(.never).precision(.fractionLength(0...3))), unit, value: quantity)
}

enum MoveAmount {
    case all
    case partial(Double)

    enum ValidationError: Error, Equatable {
        case invalid
        case aboveAvailable
    }

    static func half(of available: Double) -> Self {
        .partial(min(available, (available * 1000 / 2).rounded() / 1000))
    }

    func displayed(available: Double) -> Double {
        switch self {
        case .all: return available
        case .partial(let value): return value
        }
    }

    func request(available: Double) throws -> Double? {
        guard available.isFinite, available > 0 else { throw ValidationError.invalid }
        switch self {
        case .all: return nil
        case .partial(let raw):
            guard raw.isFinite, raw > 0 else { throw ValidationError.invalid }
            guard raw <= available else { throw ValidationError.aboveAvailable }
            let rounded = (raw * 1000).rounded() / 1000
            guard rounded > 0 else { throw ValidationError.invalid }
            return rounded >= available ? nil : rounded
        }
    }
}
