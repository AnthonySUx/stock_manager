import SwiftUI

/// Settings → Account when signed in to a server (#208): name, email language, password, email,
/// other devices, delete the account, and the accounts on this device.
struct AccountSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var name = ""
    @State private var locale = "zh-CN"
    @State private var loaded = false
    @State private var saving = false
    @State private var error: String?
    @State private var sheet: AccountSheet?
    @State private var confirmSignOut = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    AccountBadge(name: store.signedInAccount?.displayName ?? "", size: 54)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(store.signedInAccount?.displayName ?? "").font(.title(.title3)).foregroundStyle(Tone.ink)
                        Text(store.signedInAccount?.email ?? "").font(.footnote).foregroundStyle(Tone.inkSoft)
                        Text(store.signedInAccount?.serverHost ?? "").font(.caption).foregroundStyle(Tone.inkFaint)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                LabeledContent("名字") {
                    TextField("家人怎么称呼你", text: $name).multilineTextAlignment(.trailing)
                        .onSubmit { Task { await saveName() } }
                }
                Picker("邮件语言", selection: $locale) {
                    Text(verbatim: "简体中文").tag("zh-CN")
                    Text(verbatim: "English").tag("en")
                }
                .disabled(!loaded)
                .onChange(of: locale) { old, new in if loaded, old != new { Task { await saveLocale(new) } } }
                FieldError(text: error)
            } header: { Text("资料") } footer: {
                Text("名字会显示在你加入的空间里。邮件语言用于验证码和安全提醒，App 的界面语言在「设置 › 语言」里改。")
            }

            Section("安全") {
                Button("修改密码") { sheet = .password }
                Button("修改邮箱") { sheet = .email }
                Button("退出其他设备") { sheet = .revokeOthers }
            }

            Section {
                ForEach(store.savedAccounts) { a in
                    AccountRow(account: a, isCurrent: a.id == store.signedInAccount?.id) {
                        Task { await store.switchAccount(to: a) }
                    }
                    .swipeActions(edge: .trailing) {
                        if a.id != store.signedInAccount?.id {
                            Button(role: .destructive) { store.forgetAccount(a) } label: { Label("移除", systemImage: "minus.circle") }
                        }
                    }
                }
                Button { Task { await store.addAnotherAccount() } } label: { Label("添加另一个账号", systemImage: "person.badge.plus") }
            } header: { Text("这台设备上的账号") } footer: {
                Text("点一下就切换，不用输密码。适合全家共用的 iPad。")
            }

            Section {
                Button("退出这个账号", role: .destructive) { confirmSignOut = true }
                Button("删除账号", role: .destructive) { sheet = .delete }
            }
        }
        .paperBackground()
        .navigationTitle("账号")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if saving { ProgressView() } else if nameChanged { Button("保存") { Task { await saveName() } }.fontWeight(.semibold) }
            }
        }
        .task {
            name = store.signedInAccount?.displayName ?? ""
            guard let client = store.server, let info = try? await client.account() else { loaded = true; return }
            name = info.displayName
            locale = info.uiLocale
            if info.displayName != store.signedInAccount?.displayName { store.accountRenamed(info.displayName) }
            loaded = true
        }
        .sheet(item: $sheet) { s in
            Group {
                switch s {
                case .password: ChangePasswordSheet()
                case .email: ChangeEmailSheet()
                case .revokeOthers:
                    PasswordConfirmSheet(title: L("退出其他设备"), message: L("这个账号在其他手机、平板上的登录都会失效，这台设备不受影响。"),
                                         actionTitle: L("退出其他设备"), destructive: false) { keys in
                        try await store.server?.revokeOtherSessions(authKey: keys.authKeyText)
                        store.showToast(L("其他设备已退出"))
                    }
                case .delete:
                    PasswordConfirmSheet(title: L("删除账号"),
                                         message: L("会删除你的个人空间和里面的全部数据，并退出你加入的共享空间。共享空间里的数据留给其他成员。这一步不能撤销。"),
                                         actionTitle: L("永久删除账号"), destructive: true) { keys in
                        try await store.server?.deleteAccount(authKey: keys.authKeyText)
                        await store.accountDeleted()
                        store.showToast(L("账号已删除"))
                    }
                }
            }
            .environment(store)
            .tint(store.palette.accent)
        }
        .confirmationDialog("退出这个账号？", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("退出", role: .destructive) { Task { await store.signOut() } }
        } message: {
            Text("这台设备会忘记这个账号，再用要重新输入密码。服务器上的数据不受影响。")
        }
    }

    private var nameChanged: Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        return !n.isEmpty && n != store.signedInAccount?.displayName
    }

    @MainActor
    private func saveName() async {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { error = L("名字不能空着"); return }
        guard n.count <= 30 else { error = L("名字最多 30 个字"); return }
        guard nameChanged, let client = store.server else { return }
        saving = true
        defer { saving = false }
        do {
            let info = try await client.updateAccount(API.AccountPatch(displayName: n))
            store.accountRenamed(info.displayName)
            error = nil
            store.showToast(L("已保存"))
        } catch {
            self.error = error.localizedDescription
        }
    }

    @MainActor
    private func saveLocale(_ value: String) async {
        guard let client = store.server else { return }
        do {
            _ = try await client.updateAccount(API.AccountPatch(uiLocale: value))
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private enum AccountSheet: String, Identifiable {
    case password, email, revokeOthers, delete
    var id: String { rawValue }
}

struct AccountRow: View {
    let account: SavedAccount
    let isCurrent: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                AccountBadge(name: account.displayName, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.displayName).foregroundStyle(Tone.ink)
                    Text(account.hasSession ? account.email : L("\(account.email) · 需要重新登录"))
                        .font(.caption).foregroundStyle(Tone.inkSoft)
                }
                Spacer()
                if isCurrent { Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityLabel("当前账号") }
            }
        }
        .disabled(isCurrent)
    }
}

/// Confirm an action with the account password. The password only derives the key on this device.
struct PasswordConfirmSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let title: String
    let message: String
    let actionTitle: String
    let destructive: Bool
    let action: (AuthKeys.Derived) async throws -> Void
    @State private var password = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section { Text(message).font(.subheadline) }
                Section {
                    SecureField("密码", text: $password).textContentType(.password)
                } footer: { Text("输入这个账号的密码确认。") }
                if let error { Section { Label(error, systemImage: "xmark.circle.fill").foregroundStyle(Tone.expired) } }
                Section {
                    Button(role: destructive ? .destructive : nil) { Task { await run() } } label: {
                        HStack { Spacer(); if working { ProgressView() } else { Text(actionTitle).fontWeight(.semibold) }; Spacer() }
                    }
                    .disabled(working || password.isEmpty)
                }
            }
            .paperBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    @MainActor
    private func run() async {
        guard let client = store.server, let email = store.signedInAccount?.email else { return }
        working = true
        error = nil
        defer { working = false }
        do {
            let keys = try await AccountSignIn.keysForExisting(client, email: email, password: password)
            try await action(keys)
            password = ""
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct ChangePasswordSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var again = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("现在的密码", text: $current).textContentType(.password)
                }
                Section {
                    SecureField(L("新密码（至少 \(AccountSignIn.minPasswordLength) 位）"), text: $new).textContentType(.newPassword)
                    SecureField("再输一遍新密码", text: $again).textContentType(.newPassword)
                } footer: { Text("改好后，其他设备上的登录会失效，这台设备保持登录。") }
                if let error { Section { Label(error, systemImage: "xmark.circle.fill").foregroundStyle(Tone.expired) } }
                Section {
                    Button { Task { await run() } } label: {
                        HStack { Spacer(); if working { ProgressView() } else { Text("修改密码").fontWeight(.semibold) }; Spacer() }
                    }
                    .disabled(working || current.isEmpty || new.isEmpty || again.isEmpty)
                }
            }
            .paperBackground()
            .navigationTitle("修改密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }

    @MainActor
    private func run() async {
        guard new == again else { error = L("两次输入的新密码不一样"); return }
        guard let client = store.server, let email = store.signedInAccount?.email else { return }
        working = true
        error = nil
        defer { working = false }
        do {
            try await AccountSignIn.changePassword(client: client, email: email, current: current, new: new)
            store.showToast(L("密码已修改"))
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Two steps: new address + password → a code sent to the new address → confirm.
private struct ChangeEmailSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var code = ""
    @State private var codeSent = false
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("新邮箱", text: $email)
                        .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .disabled(codeSent)
                    if !codeSent { SecureField("密码", text: $password).textContentType(.password) }
                } footer: {
                    Text(codeSent ? L("验证码已发到 \(email)，10 分钟内有效。") : L("会给新邮箱发一个验证码。改好后旧邮箱会收到提醒。"))
                }
                if codeSent {
                    Section { TextField("验证码", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode) }
                }
                if let error { Section { Label(error, systemImage: "xmark.circle.fill").foregroundStyle(Tone.expired) } }
                Section {
                    Button { Task { codeSent ? await confirm() : await request() } } label: {
                        HStack { Spacer(); if working { ProgressView() } else { Text(codeSent ? L("确认修改") : L("发送验证码")).fontWeight(.semibold) }; Spacer() }
                    }
                    .disabled(working || email.isEmpty || (codeSent ? code.isEmpty : password.isEmpty))
                }
            }
            .paperBackground()
            .navigationTitle("修改邮箱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }

    @MainActor
    private func request() async {
        guard let client = store.server, let current = store.signedInAccount?.email else { return }
        working = true
        error = nil
        defer { working = false }
        do {
            let (_, newEmail) = try AccountSignIn.validate(serverText: client.baseURL.absoluteString, email: email)
            let keys = try await AccountSignIn.keysForExisting(client, email: current, password: password)
            try await client.requestEmailChange(email: newEmail, authKey: keys.authKeyText)
            email = newEmail
            password = ""
            codeSent = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    @MainActor
    private func confirm() async {
        guard let client = store.server else { return }
        working = true
        error = nil
        defer { working = false }
        do {
            try await client.confirmEmailChange(code: code.trimmingCharacters(in: .whitespaces))
            store.accountEmailChanged(email)
            store.showToast(L("邮箱已修改"))
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Settings → 我的资料 / 账号: account settings on a server, the local profile in the demo household.
struct AccountRouteView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        if store.isServerMode { AccountSettingsView() } else { AccountView() }
    }
}

/// The avatar on Home: switch account on a server, switch member in the demo household.
struct MemberOrAccountPicker: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if store.isServerMode {
            List {
                Section {
                    ForEach(store.orderedSpaces) { s in
                        SpaceRow(space: s, isCurrent: s.id == store.server?.spaceID) {
                            dismiss()
                            Task { await store.switchSpace(to: s.id) }
                        }
                    }
                    Button {
                        dismiss()
                        store.selectedTab = .settings
                        store.settingsPath = [.family]
                    } label: { Label("管理空间", systemImage: "square.stack") }
                } header: { Text("空间") }
                Section {
                    ForEach(store.savedAccounts) { a in
                        AccountRow(account: a, isCurrent: a.id == store.signedInAccount?.id) {
                            dismiss()
                            Task { await store.switchAccount(to: a) }
                        }
                    }
                } header: { Text("这台设备上的账号") } footer: { Text("点一下就切换，不用输密码。") }
                Section {
                    Button { dismiss(); Task { await store.addAnotherAccount() } } label: { Label("添加另一个账号", systemImage: "person.badge.plus") }
                    Button {
                        dismiss()
                        store.selectedTab = .settings
                        store.settingsPath = [.account]
                    } label: { Label("账号设置", systemImage: "person.crop.circle") }
                }
            }
            .paperBackground()
            .navigationTitle("切换空间或账号")
            .task { await store.refreshSpaces() }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        } else {
            ProfilePickerView(isOnboarding: false)
        }
    }
}
