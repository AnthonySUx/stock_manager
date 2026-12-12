import SwiftUI

/// 设置 → 服务器连接。连着服务器时：看状态、立即刷新。
/// 演示家庭：说明怎么登录服务器上的账号（#208 起不再用家庭令牌）。
struct ServerConnectionView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Form {
            if store.isServerMode {
                Section {
                    SettingsDetailRow(L("服务器"), detail: store.signedInAccount?.serverHost ?? store.server?.baseURL.absoluteString ?? "")
                    SettingsDetailRow(L("账号"), detail: store.signedInAccount?.email ?? "")
                    SettingsDetailRow(L("空间"), detail: store.family?.name ?? "")
                    SettingsDetailRow(L("上次同步"), detail: store.lastSync.map { $0.formatted(date: .omitted, time: .shortened) } ?? L("还没有"))
                    SettingsDetailRow(L("数据"), detail: L("库存 \(store.items.count) · 购物 \(store.shopping.count) · 菜谱 \(store.recipes.count)"))
                    SettingsDetailRow(L("菜谱详情"), detail: L("\(store.recipeDetailsLoaded.count)/\(store.recipes.count) 道已加载"))
                } footer: {
                    Text("库存、购物清单、菜谱、分类、成员和设置来自服务器。今日菜单、做饭进度和购物分类暂时只存在这台设备上。")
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
                } footer: {
                    Text("退出或切换账号在「设置 › 账号」里。")
                }
            } else {
                Section {
                    Label("现在用的是演示数据", systemImage: "house")
                } footer: {
                    Text("要用服务器上的数据，先在设置底部退出演示家庭，再在欢迎页用自己的账号登录或注册。")
                }
            }
        }
        .paperBackground()
        .navigationTitle("服务器连接")
        .navigationBarTitleDisplayMode(.inline)
    }
}
