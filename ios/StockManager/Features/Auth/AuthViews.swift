import SwiftUI

struct AuthFlowView: View {
    @Environment(AppStore.self) private var store
    enum Step: Hashable { case login, register, server }
    @State private var path: [Step] = []

    var body: some View {
        NavigationStack(path: $path) {
            WelcomeView(path: $path)
                .navigationDestination(for: Step.self) { s in
                    switch s {
                    case .login: LoginView()
                    case .register: RegisterView()
                    case .server: ServerLoginView()
                    }
                }
        }
    }
}

private struct WelcomeView: View {
    @Environment(AppStore.self) private var store
    @Binding var path: [AuthFlowView.Step]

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
                VStack(spacing: 12) {
                    // 一个家庭一个账号 = 家里服务器的地址 + 家庭令牌（GitHub #117）
                    Button("连接家里的服务器") { path.append(.server) }.buttonStyle(PrimaryButtonStyle())
                    Text("一个家庭一个令牌，连上后再选自己是谁").font(.footnote).foregroundStyle(Tone.inkSoft)
                    Button {
                        store.loginDemo()
                    } label: {
                        Label("先看看：进入演示家庭「\(MockData.Content(store.language).familyName)」", systemImage: "house")
                            .font(.subheadline)
                    }
                    .padding(.top, 4)
                    HStack(spacing: Space.m) {
                        Button("登录本地家庭") { path.append(.login) }
                        Button("注册本地家庭") { path.append(.register) }
                    }
                    .font(.footnote)
                }
                .frame(maxWidth: 420)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .background(Tone.paper)
    }
}

private struct LoginView: View {
    @Environment(AppStore.self) private var store
    @State private var email = ""
    @State private var password = ""
    @State private var error: AuthError?
    @State private var working = false

    var body: some View {
        Form {
            Section {
                LabeledContent("家庭账号") {
                    TextField("邮箱或手机号", text: $email).multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never).keyboardType(.emailAddress).autocorrectionDisabled()
                }
                if error?.field == .email { FieldError(text: error?.message) }
                LabeledContent("密码") { SecureField("至少 6 位", text: $password).multilineTextAlignment(.trailing) }
                if error?.field == .password { FieldError(text: error?.message) }
            } footer: {
                Text("登录后选自己是谁。演示家庭账号：\(MockData.demoEmail) / \(MockData.demoPassword)")
            }
            Section {
                Button {
                    submit()
                } label: {
                    HStack { Spacer(); if working { ProgressView() } else { Text("登录").fontWeight(.semibold) }; Spacer() }
                }
                .disabled(working)
                Button("填入演示家庭账号") { email = MockData.demoEmail; password = MockData.demoPassword }.font(.footnote)
            }
        }
        .paperBackground()
        .navigationTitle("家庭账号登录")
    }

    private func submit() {
        if store.simulateOffline { error = AuthError(field: .email, message: L("网络连接不上，没法登录。检查网络后再试一次。")); return }
        working = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            working = false
            do { try store.login(email: email, password: password) }
            catch let e as AuthError { error = e }
            catch {}
        }
    }
}

private struct RegisterView: View {
    @Environment(AppStore.self) private var store
    @State private var familyName = ""
    @State private var name = ""
    @State private var email = ""
    @State private var password = ""
    @State private var withSamples = true
    @State private var color: UInt32 = MemberColors.all[0]
    @State private var error: AuthError?

    var body: some View {
        Form {
            Section {
                LabeledContent("家庭名称") { TextField("比如：小周的家", text: $familyName).multilineTextAlignment(.trailing) }
                LabeledContent("家庭账号") {
                    TextField("邮箱或手机号", text: $email).multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never).keyboardType(.emailAddress).autocorrectionDisabled()
                }
                if error?.field == .email { FieldError(text: error?.message) }
                LabeledContent("密码") { SecureField("至少 6 位", text: $password).multilineTextAlignment(.trailing) }
                if error?.field == .password { FieldError(text: error?.message) }
            } header: { Text("家庭账号") } footer: {
                Text("全家共用这一个账号登录，进来后各自选自己。")
            }
            Section("你自己") {
                HStack(spacing: Space.m) {
                    MemberAvatar(member: Member(name: name.isEmpty ? "  " : (name.count == 1 ? " " + name : name), emoji: "", colorHex: color, email: ""), size: 56)
                    TextField("家人怎么叫你", text: $name)
                }
                if error?.field == .name { FieldError(text: error?.message) }
                FlowLayout(spacing: 10) {
                    ForEach(MemberColors.all, id: \.self) { c in
                        let on = color == c
                        Button { withAnimation(Motion.snappy) { color = c } } label: {
                            Circle().fill(Color(uiColor: UIColor(hex: c)))
                                .frame(width: 34, height: 34)
                                .overlay(Circle().strokeBorder(on ? Tone.ink : .clear, lineWidth: 2).padding(-4))
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityLabel("头像颜色")
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.vertical, 6)
            }
            Section {
                Toggle("先放一些示例库存和菜谱", isOn: $withSamples)
            } footer: { Text("其他家人进来后，在「设置 › 家庭与成员」里添加。") }
            Section {
                Button {
                    do { try store.registerFamily(familyName: familyName, email: email, password: password, myName: name, colorHex: color, withSamples: withSamples) }
                    catch let e as AuthError { error = e } catch {}
                } label: { HStack { Spacer(); Text("注册并进入").fontWeight(.semibold); Spacer() } }
            }
        }
        .paperBackground()
        .navigationTitle("注册家庭账号")
    }
}

// MARK: - 创建或加入家庭

/// 家庭账号下没有家庭时（例如解散后）：重新建一个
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


/// 连接家里的服务器：地址 + 家庭令牌。验证通过后拉数据，进入选成员页
private struct ServerLoginView: View {
    @Environment(AppStore.self) private var store
    @State private var conn = ServerConnection()
    @State private var url = ""
    @State private var token = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                TextField("服务器地址", text: $url, prompt: Text(verbatim: "http://192.168.1.5:8000").foregroundStyle(Tone.inkFaint))
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("家庭令牌", text: $token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } footer: {
                Text("地址填运行后端的电脑，只写主机和端口也行。令牌是后端 .env 里的 API_TOKEN，只存在这台设备的钥匙串里。")
            }
            if let error {
                Section { Label(error, systemImage: "xmark.circle.fill").foregroundStyle(Tone.expired) }
            }
            Section {
                Button {
                    Task { await connect() }
                } label: {
                    HStack {
                        Text(working ? L("正在连接…") : L("连接"))
                        Spacer()
                        if working { ProgressView() }
                    }
                }
                .disabled(working || url.trimmingCharacters(in: .whitespaces).isEmpty || token.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .paperBackground()
        .navigationTitle("连接服务器")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if url.isEmpty { url = conn.urlText } }
    }

    @MainActor
    private func connect() async {
        working = true
        error = nil
        defer { working = false }
        await conn.connect(urlText: url, token: token)
        switch conn.state {
        case .connected:
            guard let client = conn.client else { error = L("令牌没存进钥匙串，请再试一次"); return }
            do { try await store.connectServer(client) }
            catch { self.error = L("连上了，但读取数据失败：\(error.localizedDescription)") }
        case .failed(let why): error = why
        default: break
        }
    }
}
