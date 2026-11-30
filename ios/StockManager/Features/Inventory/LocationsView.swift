import SwiftUI

// MARK: - 存放位置管理：增 / 删 / 改名 / 排序

struct LocationsView: View {
    @Environment(AppStore.self) private var store
    @State private var adding = false
    @State private var newName = ""
    @State private var renaming: String?
    @State private var renameText = ""
    @State private var deleting: String?
    @State private var confirmEmptyDelete: String?

    var body: some View {
        List {
            Section {
                ForEach(store.managedLocations, id: \.self) { l in
                    Button { startRename(l) } label: {
                        HStack(spacing: Space.s) {
                            ItemGlyph(symbol: symbol(for: l), size: 36)
                            Text(l).font(.body.weight(.medium)).foregroundStyle(Tone.ink)
                            Spacer()
                            let n = store.itemCount(at: l)
                            Text(n == 0 ? L("空") : L("\(n) 件")).font(.data(.subheadline, weight: .semibold))
                                .foregroundStyle(n == 0 ? Tone.inkFaint : Tone.inkSoft)
                            Image(systemName: "pencil").font(.caption.weight(.semibold)).foregroundStyle(Tone.inkFaint)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { requestDelete(l) } label: { Label("删除", systemImage: "trash") }
                        Button { startRename(l) } label: { Label("改名", systemImage: "pencil") }.tint(Tone.inkSoft)
                    }
                    .contextMenu {
                        Button { startRename(l) } label: { Label("改名", systemImage: "pencil") }
                        Button(role: .destructive) { requestDelete(l) } label: { Label("删除", systemImage: "trash") }
                    }
                    .listRowBackground(Tone.card)
                }
                .onMove { store.moveLocation(from: $0, to: $1) }
            }
            Section {
                Button { newName = ""; adding = true } label: { Label("新增位置", systemImage: "plus") }
                    .listRowBackground(Tone.card)
            }
        }
        .paperBackground()
        .navigationTitle("存放位置")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { EditButton() } }
        .alert("新增位置", isPresented: $adding) {
            TextField("比如：阳台储物柜", text: $newName)
            Button("取消", role: .cancel) {}
            Button("添加") {
                if let err = store.addLocation(newName) { store.showToast(err, symbol: "exclamationmark.circle", error: true) }
                else { store.showToast(L("已添加「\(newName.trimmingCharacters(in: .whitespaces))」")) }
            }
        }
        .alert("改名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("位置名", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("保存") {
                guard let old = renaming else { return }
                let t = renameText.trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty, t != old else { return }
                let n = store.itemCount(at: old)
                _ = store.commit("位置改名", toast: n > 0 ? L("已改名，\(n) 件物品跟着改了") : L("已改名")) {
                    _ = store.renameLocation(old, to: t)
                }
            }
        } message: {
            if let r = renaming, store.itemCount(at: r) > 0 { Text("用这个位置的 \(store.itemCount(at: r)) 件物品会一起改") }
        }
        .confirmationDialog("删除「\(confirmEmptyDelete ?? "")」？", isPresented: Binding(get: { confirmEmptyDelete != nil }, set: { if !$0 { confirmEmptyDelete = nil } }), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let l = confirmEmptyDelete { _ = store.commit("删除位置", toast: L("已删除")) { store.deleteLocation(l, moveTo: "") } }
            }
        }
        .sheet(item: Binding(get: { deleting.map(IdentifiedString.init) }, set: { deleting = $0?.value })) { d in
            LocationDeleteSheet(location: d.value)
        }
    }

    private func startRename(_ l: String) { renameText = l; renaming = l }

    private func requestDelete(_ l: String) {
        if store.itemCount(at: l) == 0 { confirmEmptyDelete = l } else { deleting = l }
    }

    private func symbol(for l: String) -> String {
        if l.contains("冷冻") { return "snowflake" }
        if l.contains("冰箱") || l.contains("冷藏") { return "refrigerator" }
        if l.contains("药") { return "cross.case" }
        if l.contains("卫生间") || l.contains("浴室") { return "shower" }
        if l.contains("调料") { return "takeoutbag.and.cup.and.straw" }
        if l.contains("玄关") || l.contains("门") { return "door.left.hand.open" }
        if l.contains("柜") || l.contains("储物") { return "cabinet" }
        return "mappin.and.ellipse"
    }
}

struct IdentifiedString: Identifiable { let value: String; var id: String { value } }

/// 删除一个还有物品的位置：必须先选好这些物品去哪
struct LocationDeleteSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let location: String
    @State private var target: String?

    var body: some View {
        let others = store.managedLocations.filter { $0 != location }
        let affected = store.items.filter { $0.location == location }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text("「\(location)」里还有 \(affected.count) 件").font(.title(.title3)).foregroundStyle(Tone.ink)
                        Text(affected.prefix(6).map(\.name).joined(separator: listSep) + (affected.count > 6 ? L(" 等") : ""))
                            .font(.subheadline).foregroundStyle(Tone.inkSoft)
                    }
                    VStack(alignment: .leading, spacing: Space.s) {
                        Text("把它们移到").eyebrow()
                        FlowLayout(spacing: Space.xs) {
                            ForEach(others, id: \.self) { o in
                                SelectChip(text: o, selected: target == o) { target = o }
                            }
                            SelectChip(text: L("清空位置"), selected: target == "") { target = "" }
                        }
                    }
                }
                .padding(Space.page)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Tone.paper)
            .navigationTitle("删除位置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("删除") {
                        guard let t = target else { return }
                        let msg = t.isEmpty ? L("已删除，\(affected.count) 件物品的位置已清空") : L("已删除，\(affected.count) 件物品移到了「\(t)」")
                        if store.commit("删除位置", toast: msg, { store.deleteLocation(location, moveTo: t) }) { dismiss() }
                    }
                    .fontWeight(.semibold)
                    .disabled(target == nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// 表单里的位置选择：从管理的位置里挑，也能顺手新建（新建即加入位置列表）
struct LocationPicker: View {
    @Environment(AppStore.self) private var store
    @Binding var selection: String
    @State private var creating = false
    @State private var newName = ""

    var body: some View {
        Menu {
            ForEach(store.locations, id: \.self) { l in
                Button { selection = l } label: {
                    if selection == l { Label(l, systemImage: "checkmark") } else { Text(l) }
                }
            }
            Divider()
            Button { newName = ""; creating = true } label: { Label("新建位置…", systemImage: "plus") }
            if !selection.isEmpty { Button("不填位置", role: .destructive) { selection = "" } }
        } label: {
            HStack(spacing: 4) {
                Text(selection.isEmpty ? L("选择") : selection).foregroundStyle(selection.isEmpty ? Tone.inkFaint : Tone.ink)
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(Tone.inkFaint)
            }
        }
        .alert("新建位置", isPresented: $creating) {
            TextField("比如：阳台储物柜", text: $newName)
            Button("取消", role: .cancel) {}
            Button("添加") {
                let n = newName.trimmingCharacters(in: .whitespaces)
                guard !n.isEmpty else { return }
                if !store.managedLocations.contains(n) { _ = store.addLocation(n) }
                selection = n
            }
        }
    }
}
