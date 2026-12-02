import SwiftUI

/// 设置 → 服务器连接：填地址和家庭令牌，测试连接，只读预览后端数据。
/// 演示模式下：测试连接 + 只读预览；已连服务器时：看状态、刷新、断开。
struct ServerConnectionView: View {
    @Environment(AppStore.self) private var store
    @State private var conn = ServerConnection()
    @State private var url = ""
    @State private var token = ""
    @FocusState private var focus: Field?
    private enum Field { case url, token }

    var body: some View {
        if store.isServerMode { connectedBody } else { setupBody }
    }

    /// 已经连着服务器：看状态、刷新、断开
    private var connectedBody: some View {
        Form {
            Section {
                SettingsDetailRow(L("服务器"), detail: store.server?.baseURL.absoluteString ?? "")
                SettingsDetailRow(L("上次同步"), detail: store.lastSync.map { $0.formatted(date: .omitted, time: .shortened) } ?? L("还没有"))
                SettingsDetailRow(L("数据"), detail: L("库存 \(store.items.count) · 购物 \(store.shopping.count) · 菜谱 \(store.recipes.count)"))
                SettingsDetailRow(L("菜谱详情"), detail: L("\(store.recipeDetailsLoaded.count)/\(store.recipes.count) 道已加载"))
            } footer: {
                Text("库存、购物清单、菜谱、分类、成员和设置来自服务器。修改写回服务器的功能还在接入；今日菜单、做饭进度和购物分类暂时只存在这台设备上。")
            }
            Section {
                Button {
                    Task { await store.refreshFromServer() }
                } label: {
                    HStack {
                        Text("立即刷新")
                        Spacer()
                        if store.syncing { ProgressView() }
                    }
                }
                .disabled(store.syncing)
                Button("断开服务器", role: .destructive) { store.disconnectServer() }
            }
        }
        .paperBackground()
        .navigationTitle("服务器连接")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var setupBody: some View {
        Form {
            Section {
                // 占位符写成 URL 会被系统染成链接蓝，显式给灰色
                TextField("服务器地址", text: $url, prompt: Text(verbatim: "http://192.168.1.5:8000").foregroundStyle(Tone.inkFaint))
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focus, equals: .url)
                SecureField(conn.hasSavedToken ? L("已保存（不改就留空）") : L("家庭令牌"), text: $token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focus, equals: .token)
            } header: {
                Text("服务器")
            } footer: {
                Text("地址填运行 stock_manager 后端的电脑，只写主机和端口也行，会自动补上 /api。令牌是后端 .env 里的 API_TOKEN，只存在这台设备的钥匙串里。")
            }

            Section {
                Button {
                    focus = nil
                    Task { await conn.connect(urlText: url, token: token); token = "" }
                } label: {
                    HStack {
                        Text("测试连接")
                        Spacer()
                        if conn.state == .checking { ProgressView() }
                    }
                }
                .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty || conn.state == .checking)
                statusRow
            }

            if case .connected = conn.state {
                Section {
                    Button {
                        Task { await conn.loadPreview(members: store.familyMembers, me: store.meID) }
                    } label: {
                        HStack {
                            Text("预览服务器上的数据")
                            Spacer()
                            if conn.previewing { ProgressView() }
                        }
                    }
                    .disabled(conn.previewing)
                    if let e = conn.previewError {
                        Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(Tone.expired).font(.subheadline)
                    }
                    if let p = conn.preview { previewRows(p) }
                } header: {
                    Text("只读预览")
                } footer: {
                    Text("只读取、不写入。要用服务器上的数据，先在设置底部退出演示家庭，再在欢迎页选「连接家里的服务器」。")
                }
            }

            if conn.hasSavedToken || !conn.urlText.isEmpty {
                Section {
                    Button("断开并清除令牌", role: .destructive) { conn.disconnect(); url = "" }
                }
            }
        }
        .paperBackground()
        .navigationTitle("服务器连接")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if url.isEmpty { url = conn.urlText } }
    }

    @ViewBuilder private var statusRow: some View {
        switch conn.state {
        case .notConfigured:
            Text("还没连接").foregroundStyle(Tone.inkSoft)
        case .checking:
            Text("正在连接…").foregroundStyle(Tone.inkSoft)
        case .connected(let version, let text, let vision, let speech):
            VStack(alignment: .leading, spacing: 4) {
                Label("已连上 · 后端 \(version)", systemImage: "checkmark.circle.fill").foregroundStyle(Tone.fresh)
                Text("AI：文字\(text ? "可用" : "未开") · 识图\(vision ? "可用" : "未开") · 语音\(speech ? "可用" : "未开")")
                    .font(.footnote).foregroundStyle(Tone.inkSoft)
            }
        case .failed(let why):
            Label(why, systemImage: "xmark.circle.fill").foregroundStyle(Tone.expired)
        }
    }

    @ViewBuilder private func previewRows(_ p: RemotePreview) -> some View {
        SettingsDetailRow(L("库存"), detail: L("\(p.items) 件 · 过期 \(p.expired) · 快过期 \(p.expiringSoon)"))
        SettingsDetailRow(L("购物（补货）"), detail: L("待买 \(p.restockPending) · 已勾 \(p.restockChecked)"))
        SettingsDetailRow(L("菜谱"), detail: L("\(p.recipes) 道 · 收藏 \(p.favorites)"))
        SettingsDetailRow(L("分类"), detail: L("\(p.categoryGroups) 个大类"))
        SettingsDetailRow(L("厨具"), detail: p.cookware.isEmpty ? L("未设置") : p.cookware.joined(separator: listSep))
        SettingsDetailRow(L("提醒天数"), detail: L("提前 \(p.reminderDays) 天"))
        if !p.sampleItems.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("库存示例").font(.footnote).foregroundStyle(Tone.inkSoft)
                Text(p.sampleItems.joined(separator: listSep)).font(.subheadline)
            }
        }
        if !p.sampleRecipes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("菜谱示例").font(.footnote).foregroundStyle(Tone.inkSoft)
                Text(p.sampleRecipes.joined(separator: listSep)).font(.subheadline)
            }
        }
        ForEach(p.mismatches, id: \.self) { m in
            Label(m, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(Tone.urgent)
        }
    }
}
