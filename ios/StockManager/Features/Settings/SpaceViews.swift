import SwiftUI

// Spaces in account mode (#208, part 2). The demo household keeps FamilyView.
// Members are read-only here: people join with an invitation code and leave themselves;
// only the member with `can_remove` can remove someone, with the password.

/// Settings → 家庭与成员 (demo) or 空间与成员 (account).
struct FamilyOrSpaceView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        if store.isServerMode { SpaceView() } else { FamilyView() }
    }
}

struct SpaceView: View {
    @Environment(AppStore.self) private var store
    @State private var renaming = false
    @State private var newName = ""
    @State private var removing: Member?
    @State private var confirmLeave = false
    @State private var showInvite = false
    @State private var creating = false
    @State private var joining = false
    @State private var working = false

    private var space: API.Space? { store.currentSpace }
    private var isShared: Bool { space.map { !$0.isPersonal } ?? false }

    var body: some View {
        LoadGate(key: "family") {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: -10) {
                            ForEach(store.familyMembers) { m in MemberAvatar(member: m, size: 44) }
                        }
                        HStack(spacing: 8) {
                            Text(space?.name ?? store.family?.name ?? "").font(.title(.title2))
                            Button { newName = space?.name ?? ""; renaming = true } label: { Image(systemName: "pencil") }
                                .buttonStyle(.borderless).accessibilityLabel("修改空间名称")
                            Spacer(minLength: 0)
                            StatusBadge(text: isShared ? L("共享空间") : L("个人空间"), tone: Tone.fresh,
                                        symbol: isShared ? "person.2.fill" : "person.fill")
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section {
                    ForEach(store.familyMembers) { m in
                        HStack(spacing: 12) {
                            MemberAvatar(member: m, size: 40)
                            Text(m.name).font(.body.weight(.medium)).lineLimit(1)
                            if m.id == store.meID { Text("我").font(.caption2.weight(.bold)).foregroundStyle(.tint) }
                            Spacer(minLength: 0)
                        }
                        .swipeActions(edge: .trailing) {
                            if space?.canRemove == true && isShared && m.id != store.meID {
                                // Not role: .destructive, which hides the row before the password is confirmed
                                Button { removing = m } label: { Label("移除", systemImage: "person.badge.minus") }
                                    .tint(Tone.expired)
                            }
                        }
                    }
                    if isShared {
                        Button { showInvite = true } label: { Label("邀请别人加入", systemImage: "person.badge.plus") }
                    }
                } header: { Text("成员 · \(store.familyMembers.count)") } footer: {
                    if isShared {
                        Text(space?.canRemove == true && store.familyMembers.count > 1
                             ? L("别人用邀请码加入，也可以自己离开。你可以把成员移出这个空间（向左滑）。")
                             : L("别人用邀请码加入，也可以自己离开。"))
                    } else {
                        Text("个人空间只有你自己，不能邀请别人。想和家人一起用，就新建一个共享空间。")
                    }
                }

                Section {
                    ForEach(store.orderedSpaces) { s in
                        SpaceRow(space: s, isCurrent: s.id == space?.id) {
                            Task { await store.switchSpace(to: s.id) }
                        }
                    }
                    Button { creating = true } label: { Label("新建共享空间", systemImage: "plus.circle") }
                    Button { joining = true } label: { Label("用邀请码加入", systemImage: "ticket") }
                } header: { Text("我的空间") } footer: { Text("每个空间的库存、购物清单和菜谱都是分开的。") }

                Section("最近动态") {
                    ForEach(store.activities.prefix(5)) { a in ActivityRow(activity: a) }
                    NavigationLink("查看全部", value: Route.activity)
                }

                if isShared {
                    Section {
                        Button("离开这个空间", role: .destructive) { confirmLeave = true }
                    }
                }
            }
            .paperBackground()
            .disabled(working || store.switchingSpace)
            .overlay { if store.switchingSpace { ProgressView().controlSize(.large) } }
        }
        .navigationTitle("空间与成员")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.refreshSpaces() }
        .refreshable { await store.refreshSpaces(); await store.refreshFromServer() }
        .alert("空间名称", isPresented: $renaming) {
            TextField("空间名称", text: $newName)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let n = newName.trimmingCharacters(in: .whitespaces)
                guard !n.isEmpty, n != space?.name else { return }
                run(L("已改名")) { try await store.renameCurrentSpace(n) }
            }
        }
        .confirmationDialog(L("离开「\(space?.name ?? "")」？"), isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("离开", role: .destructive) { run(nil) { try await store.leaveCurrentSpace() } }
        } message: {
            Text(space?.memberCount ?? 0 <= 1
                 ? L("你是最后一个成员，离开后这个空间和里面的数据会被删除。")
                 : L("离开后你看不到这个空间的数据了，可以用新的邀请码再加入。"))
        }
        .sheet(item: $removing) { m in
            PasswordConfirmSheet(title: L("移除成员"),
                                 message: L("把 \(m.name) 移出「\(space?.name ?? "")」？对方会看不到这个空间的数据，之前的记录会保留。"),
                                 actionTitle: L("移除"), destructive: true) { keys in
                try await store.removeSpaceMember(m, keys: keys)
                store.showToast(L("已移除 \(m.name)"))
            }
        }
        .sheet(isPresented: $showInvite) { InviteSheet() }
        .sheet(isPresented: $creating) { NewSpaceSheet() }
        .sheet(isPresented: $joining) { JoinSpaceSheet() }
    }

    private func run(_ toast: String?, _ op: @escaping @MainActor () async throws -> Void) {
        working = true
        Task { @MainActor in
            defer { working = false }
            do {
                try await op()
                if let toast { store.showToast(toast) }
            } catch {
                store.showToast(error.localizedDescription, symbol: "exclamationmark.triangle", error: true)
            }
        }
    }
}

struct SpaceRow: View {
    let space: API.Space
    let isCurrent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: space.isPersonal ? "person.crop.circle" : "person.2.circle")
                    .font(.title2).foregroundStyle(.tint).frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(space.name).font(.body.weight(.medium)).foregroundStyle(Tone.ink).lineLimit(1)
                    Text(space.isPersonal ? L("个人空间") : L("共享空间 · \(space.memberCount) 人"))
                        .font(.caption).foregroundStyle(Tone.inkSoft)
                }
                Spacer(minLength: 0)
                if isCurrent { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!isCurrent)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// Create a code, then copy or share it. A code works once and for seven days.
private struct InviteSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var code: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let code {
                    Text("把邀请码发给对方").font(.headline)
                    Text(code)
                        .font(.system(size: 40, weight: .bold, design: .monospaced))
                        .kerning(4)
                        .textSelection(.enabled)
                        .accessibilityLabel(code.map(String.init).joined(separator: " "))
                    HStack(spacing: 12) {
                        Button {
                            UIPasteboard.general.string = code
                            store.showToast(L("已复制邀请码"))
                        } label: { Label("复制", systemImage: "doc.on.doc") }
                            .buttonStyle(.bordered)
                        ShareLink(item: shareText(code)) { Label("分享", systemImage: "square.and.arrow.up") }
                            .buttonStyle(.borderedProminent)
                    }
                    Text("对方登录自己的账号后，在「设置 › 空间与成员 › 用邀请码加入」输入。这个码 7 天内有效，只能用一次。")
                        .font(.footnote).foregroundStyle(Tone.inkSoft).multilineTextAlignment(.center)
                } else if let error {
                    Label(error, systemImage: "xmark.circle.fill").foregroundStyle(Tone.expired)
                    Button("重试") { Task { await load() } }
                } else {
                    ProgressView()
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .paperBackground()
            .navigationTitle("邀请别人加入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium])
        .task { await load() }
    }

    private func shareText(_ code: String) -> String {
        L("一起用「\(store.currentSpace?.name ?? "")」管理家里的东西吧。打开 \(AppInfo.displayName)，在「设置 › 空间与成员 › 用邀请码加入」输入 \(code)（7 天内有效）。")
    }

    @MainActor
    private func load() async {
        error = nil
        do { code = try await store.inviteCode() } catch { self.error = error.localizedDescription }
    }
}

private struct NewSpaceSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var working = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称，比如：我们家", text: $name)
                        .focused($focused)
                        .onAppear { focused = true }
                } footer: { Text("新空间是空的。建好后可以邀请家人加入，库存、购物清单和菜谱大家一起用。") }
                if let error { Section { Label(error, systemImage: "xmark.circle.fill").foregroundStyle(Tone.expired) } }
            }
            .paperBackground()
            .navigationTitle("新建共享空间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView() } else {
                        Button("新建") { Task { await create() } }
                            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    @MainActor
    private func create() async {
        working = true
        error = nil
        defer { working = false }
        do {
            try await store.createSpace(name: name.trimmingCharacters(in: .whitespaces))
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private struct JoinSpaceSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var working = false
    @State private var error: String?
    @FocusState private var focused: Bool

    private var cleaned: String { code.filter { !$0.isWhitespace }.uppercased() }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("8 位邀请码", text: $code)
                        .focused($focused)
                        .onAppear { focused = true }
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                } footer: { Text("邀请码由空间里的成员在「邀请别人加入」生成，7 天内有效，只能用一次。") }
                if let error { Section { Label(error, systemImage: "xmark.circle.fill").foregroundStyle(Tone.expired) } }
            }
            .paperBackground()
            .navigationTitle("用邀请码加入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView() } else {
                        Button("加入") { Task { await join() } }.disabled(cleaned.count != 8)
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    @MainActor
    private func join() async {
        working = true
        error = nil
        defer { working = false }
        do {
            try await store.joinSpace(code: cleaned)
            dismiss()
            store.showToast(L("已加入「\(store.currentSpace?.name ?? "")」"))
        } catch { self.error = error.localizedDescription }
    }
}
