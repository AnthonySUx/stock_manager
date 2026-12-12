import SwiftUI

// Sign in with a personal account (#208). Each person has their own account on the server;
// shared households are spaces. The household token, "我是谁" and profile PINs are gone.
// The offline demo household keeps its own local sign-in.

struct AuthFlowView: View {
    @Environment(AppStore.self) private var store
    enum Step: Hashable { case signIn, register, reset }
    @State private var path: [Step] = []

    var body: some View {
        NavigationStack(path: $path) {
            WelcomeView(path: $path)
                .navigationDestination(for: Step.self) { s in
                    switch s {
                    case .signIn: SignInView(path: $path)
                    case .register: RegisterAccountView()
                    case .reset: ResetPasswordView()
                    }
                }
        }
        // Session ended on the server: go straight to sign-in with that account filled in.
        .onAppear { if store.reloginAccount != nil, path.isEmpty { path = [.signIn] } }
        .onChange(of: store.reloginAccount) { _, a in if a != nil, path.isEmpty { path = [.signIn] } }
    }
}

private struct WelcomeView: View {
    @Environment(AppStore.self) private var store
    @Binding var path: [AuthFlowView.Step]
    @State private var opening: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Spacer(minLength: 40)
                ZStack {
                    Circle().fill(LinearGradient(colors: store.palette.glow, startPoint: .top, endPoint: .bottom)).frame(width: 180, height: 180)
                    Image(systemName: "cooktop").font(.system(size: 64, weight: .light)).foregroundStyle(.tint)
                    Image(systemName: "sparkle").font(.title2).foregroundStyle(.tint.opacity(0.6)).offset(x: 60, y: -58)
                }
                .accessibilityHidden(true)
                VStack(spacing: 10) {
                    Text(AppInfo.displayName).font(.title(.largeTitle)).foregroundStyle(Tone.ink)
                    Text("家里有什么、今天吃什么、\n还缺什么，一家人一起看。")
                        .font(.system(.title3))
                        .foregroundStyle(Tone.inkSoft)
                        .multilineTextAlignment(.center)
                }
                if !store.savedAccounts.isEmpty { accountList }
                VStack(spacing: 12) {
                    Button("登录") { path.append(.signIn) }.buttonStyle(PrimaryButtonStyle())
                    Button("注册新账号") { path.append(.register) }
                        .font(.body.weight(.medium))
                    Text("每人一个账号。和家人共用的库存、菜谱放在共享空间里。").font(.footnote).foregroundStyle(Tone.inkSoft)
                        .multilineTextAlignment(.center)
                    Button {
                        store.loginDemo()
                    } label: {
                        Label("先看看：进入演示家庭「\(MockData.Content(store.language).familyName)」", systemImage: "house")
                            .font(.subheadline)
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: 420)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .background(Tone.paper)
    }

    /// Accounts already signed in on this device: one tap to open, no password.
    private var accountList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("这台设备上的账号").font(.footnote.weight(.semibold)).foregroundStyle(Tone.inkSoft)
            ForEach(store.savedAccounts) { a in
                Button { open(a) } label: {
                    HStack(spacing: 12) {
                        AccountBadge(name: a.displayName)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a.displayName).font(.body.weight(.medium)).foregroundStyle(Tone.ink)
                            Text(a.hasSession ? a.email : L("\(a.email) · 需要重新登录")).font(.caption).foregroundStyle(Tone.inkSoft)
                        }
                        Spacer()
                        if opening == a.id { ProgressView() } else { Image(systemName: "chevron.right").foregroundStyle(Tone.inkFaint) }
                    }
                    .padding(12)
                    .background(Tone.card, in: RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
                }
                .buttonStyle(PressableStyle())
                .disabled(opening != nil)
            }
        }
        .frame(maxWidth: 420)
    }

    private func open(_ a: SavedAccount) {
        guard a.hasSession else { store.reloginAccount = a; path = [.signIn]; return }
        opening = a.id
        Task { @MainActor in
            defer { opening = nil }
            do { try await store.openAccount(a) }
            catch APIError.sessionInvalid { store.reloginAccount = a; path = [.signIn] }
            catch { store.showToast(error.localizedDescription, symbol: "wifi.exclamationmark", error: true) }
        }
    }
}

/// Round initial for an account row.
struct AccountBadge: View {
    let name: String
    var size: CGFloat = 40
    var body: some View {
        Text(String(name.prefix(1)))
            .font(.system(size: size * 0.42, weight: .bold))
            .foregroundStyle(.tint)
            .frame(width: size, height: size)
            .background(Circle().fill(.tint.opacity(0.14)))
            .accessibilityHidden(true)
    }
}

/// The server address field shared by sign-in, registration and password reset.
private struct ServerField: View {
    @Binding var text: String
    var body: some View {
        TextField("服务器地址", text: $text, prompt: Text(verbatim: "http://192.168.1.5:8000").foregroundStyle(Tone.inkFaint))
            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
    }
}

private struct EmailField: View {
    @Binding var text: String
    var body: some View {
        TextField("邮箱", text: $text)
            .keyboardType(.emailAddress).textContentType(.username)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
    }
}

private struct SubmitRow: View {
    let title: String
    let working: Bool
    let disabled: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack { Spacer(); if working { ProgressView() } else { Text(title).fontWeight(.semibold) }; Spacer() }
        }
        .disabled(working || disabled)
    }
}

private struct ErrorSection: View {
    let error: String?
    var body: some View {
        if let error {
            Section { Label(error, systemImage: "xmark.circle.fill").foregroundStyle(Tone.expired) }
        }
    }
}

private func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespaces).isEmpty }

// MARK: - Sign in

private struct SignInView: View {
    @Environment(AppStore.self) private var store
    @Binding var path: [AuthFlowView.Step]
    @State private var server = SavedAccounts.lastServerText
    @State private var email = ""
    @State private var password = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        Form {
            if let a = store.reloginAccount {
                Section {
                    Label("\(a.displayName) 在这台设备上的登录已失效，请重新输入密码。", systemImage: "person.crop.circle.badge.exclamationmark")
                        .font(.subheadline).foregroundStyle(Tone.inkSoft)
                }
            }
            Section {
                ServerField(text: $server)
                EmailField(text: $email)
                SecureField("密码", text: $password).textContentType(.password)
            } footer: {
                Text("服务器地址填运行后端的电脑，只写主机和端口也行。密码只在这台设备上用来算出登录密钥，不会发给服务器。")
            }
            ErrorSection(error: error)
            Section {
                SubmitRow(title: L("登录"), working: working, disabled: blank(server) || blank(email) || password.isEmpty) {
                    Task { await submit() }
                }
            }
            Section {
                Button("忘记密码") { path.append(.reset) }
            }
        }
        .paperBackground()
        .navigationTitle("登录")
        .onAppear {
            if let a = store.reloginAccount {
                server = a.serverURL
                email = a.email
            }
        }
    }

    @MainActor
    private func submit() async {
        working = true
        error = nil
        defer { working = false }
        do {
            let saved = try await AccountSignIn.signIn(serverText: server, email: email, password: password)
            password = ""
            try await store.openAccount(saved)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Register

private struct RegisterAccountView: View {
    @Environment(AppStore.self) private var store
    @State private var server = SavedAccounts.lastServerText
    @State private var email = ""
    @State private var name = ""
    @State private var password = ""
    @State private var code = ""
    @State private var codeSent = false
    @State private var sending = false
    @State private var working = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                ServerField(text: $server)
                EmailField(text: $email)
                TextField("名字（家人怎么称呼你）", text: $name).textContentType(.nickname)
                SecureField(L("密码（至少 \(AccountSignIn.minPasswordLength) 位）"), text: $password).textContentType(.newPassword)
            } footer: {
                Text("注册后会有一个只有你自己的个人空间。和家人共用时，再建一个共享空间邀请他们。")
            }
            Section {
                HStack {
                    TextField("邮箱验证码", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                    Button(sending ? L("发送中…") : (codeSent ? L("重新发送") : L("发送验证码"))) { Task { await sendCode() } }
                        .disabled(sending || blank(email) || blank(server))
                        .buttonStyle(.borderless)
                }
            } footer: {
                Text(codeSent ? L("验证码已发到邮箱，10 分钟内有效。") : L("服务器没开邮件时不用填验证码。"))
            }
            ErrorSection(error: error)
            Section {
                SubmitRow(title: L("注册并进入"), working: working, disabled: blank(server) || blank(email) || blank(name) || password.isEmpty) {
                    Task { await submit() }
                }
            }
        }
        .paperBackground()
        .navigationTitle("注册账号")
    }

    @MainActor
    private func sendCode() async {
        sending = true
        error = nil
        defer { sending = false }
        do {
            let (url, e) = try AccountSignIn.validate(serverText: server, email: email)
            try await APIClient(baseURL: url, token: "").requestEmailCode(email: e, purpose: "register")
            codeSent = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    @MainActor
    private func submit() async {
        working = true
        error = nil
        defer { working = false }
        do {
            let saved = try await AccountSignIn.register(serverText: server, email: email, displayName: name,
                                                         password: password, emailCode: code)
            password = ""
            try await store.openAccount(saved)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Forgot password

private struct ResetPasswordView: View {
    @Environment(AppStore.self) private var store
    @State private var server = SavedAccounts.lastServerText
    @State private var email = ""
    @State private var code = ""
    @State private var password = ""
    @State private var codeSent = false
    @State private var working = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                ServerField(text: $server)
                EmailField(text: $email)
                Button(codeSent ? L("重新发送验证码") : L("发送验证码")) { Task { await sendCode() } }
                    .disabled(working || blank(email) || blank(server))
            } footer: {
                Text("邮箱注册过的话，会收到一个 6 位验证码。")
            }
            if codeSent {
                Section {
                    TextField("验证码", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                    SecureField(L("新密码（至少 \(AccountSignIn.minPasswordLength) 位）"), text: $password).textContentType(.newPassword)
                } footer: {
                    Text("重设后，这个账号在其他设备上都会退出登录。")
                }
            }
            ErrorSection(error: error)
            if codeSent {
                Section {
                    SubmitRow(title: L("重设密码并登录"), working: working, disabled: blank(code) || password.isEmpty) {
                        Task { await submit() }
                    }
                }
            }
        }
        .paperBackground()
        .navigationTitle("忘记密码")
        .onAppear { if let a = store.reloginAccount { server = a.serverURL; email = a.email } }
    }

    @MainActor
    private func sendCode() async {
        working = true
        error = nil
        defer { working = false }
        do {
            let (url, e) = try AccountSignIn.validate(serverText: server, email: email)
            try await APIClient(baseURL: url, token: "").requestEmailCode(email: e, purpose: "reset")
            codeSent = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    @MainActor
    private func submit() async {
        working = true
        error = nil
        defer { working = false }
        do {
            let saved = try await AccountSignIn.resetPassword(serverText: server, email: email, code: code, newPassword: password)
            password = ""
            try await store.openAccount(saved)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - 建一个家（演示家庭）

/// 演示家庭账号下没有家庭时（例如解散后）：重新建一个
struct FamilySetupView: View {
    @Environment(AppStore.self) private var store
    @State private var familyName = ""
    @State private var withSamples = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("家庭名称") { TextField("比如：小周的家", text: $familyName).multilineTextAlignment(.trailing) }
                    Toggle("先放一些示例库存和菜谱", isOn: $withSamples)
                } footer: { Text("家庭账号 \(store.account?.email ?? "")") }
                Section {
                    Button { store.createFamily(name: familyName.trimmingCharacters(in: .whitespaces), withSamples: withSamples) } label: {
                        HStack { Spacer(); Text("创建并进入").fontWeight(.semibold); Spacer() }
                    }
                }
                Section {
                    Button("退出家庭账号", role: .destructive) { store.logout() }
                }
            }
            .paperBackground()
            .navigationTitle("建一个家")
        }
    }
}
