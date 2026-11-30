import SwiftUI

struct CookwareListView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        List {
            if store.cookware.isEmpty {
                EmptyStateView(art: .pan, title: L("还没添加厨具"), actionTitle: L("添加厨具")) {
                    store.sheet = .addCookware
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(store.cookware) { c in
                        Button { store.sheet = .editCookware(c.id) } label: {
                            HStack(spacing: 12) {
                                ItemGlyph(symbol: "frying.pan", size: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 4) {
                                        Text(c.name).foregroundStyle(Tone.ink)
                                        if let q = c.quantity, q > 1 { Text("× \(q)").font(.subheadline).foregroundStyle(Tone.inkSoft) }
                                    }
                                    Text([c.note, L("\(store.memberName(c.addedBy)) 添加")].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(Tone.inkSoft)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Tone.inkFaint)
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                store.commit("删除厨具", toast: L("已删除 \(c.name)")) {
                                    store.cookware.removeAll { $0.id == c.id }
                                    store.log(L("删除了厨具：\(c.name)"), symbol: "frying.pan")
                                }
                            } label: { Label("删除", systemImage: "trash") }
                        }
                    }
                } header: {
                    Text("全家共用 · \(store.cookware.count) 件").textCase(nil)
                }
            }
        }
        .paperBackground()
        .navigationTitle("我的厨具")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { store.sheet = .addCookware } label: { Image(systemName: "plus") }.accessibilityLabel("添加厨具")
            }
        }
    }
}

struct AddCookwareSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<String> = []
    @State private var custom = ""
    @State private var quantity = ""
    @State private var note = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    FlowLayout(spacing: 8) {
                        ForEach(choices, id: \.self) { c in
                            if store.hasTool(c) {
                                HStack(spacing: 3) { Image(systemName: "checkmark"); Text(c) }
                                    .font(.subheadline).padding(.horizontal, 12).padding(.vertical, 7)
                                    .foregroundStyle(Tone.inkFaint)
                                    .background(Tone.wash.opacity(0.5), in: Capsule())
                                    .accessibilityLabel("\(c)，已经有了")
                            } else {
                                SelectChip(text: c, selected: picked.contains(c)) {
                                    if picked.contains(c) { picked.remove(c) } else { picked.insert(c) }
                                    error = nil
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                } header: { Text(store.isServerMode ? L("特殊厨具（可多选）") : L("常见厨具（可多选）")) } footer: {
                    if store.isServerMode { Text("炒锅、汤锅、平底锅这类基础锅具默认家家都有，不用添加。") }
                }
                // 连服务器时只能选服务器认识的特殊厨具：自定义的名字存不上
                if !store.isServerMode {
                    Section("自定义") {
                        LabeledContent("名称") { TextField("比如：章鱼小丸子锅", text: $custom).multilineTextAlignment(.trailing) }
                    }
                }
                Section {
                    LabeledContent("数量") { TextField("可选", text: $quantity).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
                    LabeledContent("备注") { TextField("可选", text: $note).multilineTextAlignment(.trailing) }
                } header: { Text("可选信息") }
                FieldError(text: error).listRowBackground(Color.clear)
            }
            .paperBackground()
            .navigationTitle("添加厨具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加\(count > 0 ? " \(count) 件" : "")") {
                        var names = Array(picked).sorted()
                        let c = custom.trimmingCharacters(in: .whitespaces)
                        if !c.isEmpty {
                            if store.hasTool(c) { error = L("已经有「\(c)」了"); return }
                            names.append(c)
                        }
                        guard !names.isEmpty else { error = L("点选一件，或者写一个名称"); return }
                        if !quantity.isEmpty && Int(quantity) == nil { error = L("数量填整数"); return }
                        let ok = store.commit("添加厨具", toast: L("已添加 \(names.count) 件厨具")) {
                            store.addCookware(names: names, quantity: Int(quantity), note: note)
                        }
                        if ok { dismiss() }
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private var count: Int { picked.count + (custom.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : 1) }
    private var choices: [String] { store.isServerMode ? EquipmentCatalog.names : Matcher.commonCookware }
}

struct EditCookwareSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let cookwareID: UUID
    @State private var name = ""
    @State private var quantity = ""
    @State private var note = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("名称") { TextField("名称", text: $name).multilineTextAlignment(.trailing) }
                    FieldError(text: error)
                    LabeledContent("数量") { TextField("可选", text: $quantity).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
                    LabeledContent("备注") { TextField("可选", text: $note).multilineTextAlignment(.trailing) }
                }
                Section {
                    Button("删除这件厨具", role: .destructive) {
                        if store.commit("删除厨具", toast: L("已删除"), { store.cookware.removeAll { $0.id == cookwareID } }) { dismiss() }
                    }
                }
            }
            .paperBackground()
            .navigationTitle("编辑厨具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let n = name.trimmingCharacters(in: .whitespaces)
                        guard !n.isEmpty else { error = L("名称不能空着"); return }
                        if !quantity.isEmpty && Int(quantity) == nil { error = L("数量填整数"); return }
                        let ok = store.commit("厨具") {
                            if let i = store.cookware.firstIndex(where: { $0.id == cookwareID }) {
                                store.cookware[i].name = n
                                store.cookware[i].quantity = Int(quantity)
                                store.cookware[i].note = note
                            }
                        }
                        if ok { dismiss() }
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            if let c = store.cookware.first(where: { $0.id == cookwareID }) {
                name = c.name; quantity = c.quantity.map(String.init) ?? ""; note = c.note
            }
        }
    }
}
