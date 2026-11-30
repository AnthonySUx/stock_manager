import SwiftUI

/// 选分类：现有分类 + 未分类 + 新建分类…
struct ShoppingCategoryPicker: View {
    @Environment(AppStore.self) private var store
    @Binding var selection: UUID?
    @State private var creating = false
    @State private var newName = ""

    var body: some View {
        Menu {
            ForEach(store.shoppingCategories) { c in
                Button { selection = c.id } label: {
                    if selection == c.id { Label(c.name, systemImage: "checkmark") } else { Text(c.name) }
                }
            }
            Button { selection = nil } label: {
                if selection == nil { Label("未分类", systemImage: "checkmark") } else { Text("未分类") }
            }
            Divider()
            Button { newName = ""; creating = true } label: { Label("新建分类…", systemImage: "folder.badge.plus") }
        } label: {
            HStack(spacing: 4) {
                Text(store.shoppingCategory(selection)?.name ?? L("未分类")).foregroundStyle(Tone.ink)
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(Tone.inkFaint)
            }
        }
        .alert("新建分类", isPresented: $creating) {
            TextField("比如：菜市场、超市、药店", text: $newName)
            Button("取消", role: .cancel) {}
            Button("新建") {
                let n = newName.trimmingCharacters(in: .whitespaces)
                guard !n.isEmpty else { return }
                var id: UUID?
                store.commit("新建分类", toast: nil) { id = store.addShoppingCategory(n) }
                selection = id
            }
        }
    }
}

/// 管理购物分类：新建 / 改名 / 删除 / 拖动排序。删分类时物品不删，落回「未分类」
struct ShoppingCategoriesSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var editing: ShoppingCategory?
    @State private var name = ""
    @State private var creating = false
    @State private var deleting: ShoppingCategory?
    @State private var editMode: EditMode = .inactive

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            List {
                Section {
                    ForEach(store.shoppingCategories) { c in
                        let n = store.laterShopping.filter { $0.categoryID == c.id }.count
                        HStack {
                            Label(c.name, systemImage: "folder").foregroundStyle(Tone.ink)
                            Spacer()
                            Text(n > 0 ? L("\(n) 件待买") : L("空")).font(.subheadline).foregroundStyle(Tone.inkSoft)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { name = c.name; editing = c }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { deleting = c } label: { Label("删除", systemImage: "trash") }
                            Button { name = c.name; editing = c } label: { Label("改名", systemImage: "pencil") }.tint(store.palette.accent)
                        }
                    }
                    .onMove { store.shoppingCategories.move(fromOffsets: $0, toOffset: $1) }
                    Button { name = ""; creating = true } label: { Label("新建分类", systemImage: "plus") }
                } footer: {
                    Text("可以按品类分（蔬菜、肉、日用品），也可以按店分（菜市场、超市）。「现在就要买」和「已买」不受分类影响。点一行改名，左滑删除，点「排序」拖动调整顺序。")
                }
            }
            .paperBackground()
            .environment(\.editMode, $editMode)
            .navigationTitle("购物分类")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(editMode.isEditing ? L("排好了") : L("排序")) { withAnimation { editMode = editMode.isEditing ? .inactive : .active } }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.fontWeight(.semibold) }
            }
            .alert("改名", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
                TextField("分类名", text: $name)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    let n = name.trimmingCharacters(in: .whitespaces)
                    if let c = editing, !n.isEmpty { store.commit("改名", toast: nil) { store.renameShoppingCategory(c.id, to: n) } }
                }
            }
            .alert("新建分类", isPresented: $creating) {
                TextField("比如：菜市场", text: $name)
                Button("取消", role: .cancel) {}
                Button("新建") {
                    let n = name.trimmingCharacters(in: .whitespaces)
                    if !n.isEmpty { store.commit("新建分类", toast: nil) { _ = store.addShoppingCategory(n) } }
                }
            }
            .confirmationDialog("删除「\(deleting?.name ?? "")」？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { c in
                Button(L("删除分类"), role: .destructive) { store.commit("删除分类", toast: L("已删除「\(c.name)」，里面的东西放到了未分类")) { store.deleteShoppingCategory(c.id) } }
            } message: { _ in Text("里面的东西不会删，会放到「未分类」。") }
        }
    }
}
