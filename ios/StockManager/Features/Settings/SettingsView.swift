import SwiftUI

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var confirmDelete1 = false
    @State private var showDeleteFinal = false
    @State private var confirmLogout = false

    var body: some View {
        @Bindable var store = store
        List {
            Section {
                NavigationLink(value: Route.account) {
                    HStack(spacing: 14) {
                        MemberAvatar(member: store.me, size: 54)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.isServerMode ? (store.signedInAccount?.displayName ?? "") : (store.me?.name ?? ""))
                                .font(.title(.title3)).foregroundStyle(Tone.ink)
                            Text(store.isServerMode ? L("账号 · \(store.signedInAccount?.email ?? "")")
                                 : (store.me?.hasPin == true ? L("我的资料 · 设了进入密码") : L("我的资料 · 进入密码未设")))
                                .font(.footnote).foregroundStyle(Tone.inkSoft)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section("家庭") {
                NavigationLink(value: Route.family) {
                    row(store.isServerMode ? "square.stack" : "house", store.isServerMode ? L("空间与成员") : L("家庭与成员"),
                        detail: L("\(store.family?.name ?? "") · \(store.familyMembers.count) 人"))
                }
                // 演示家庭：退出当前成员，回到成员选择页。连服务器时每人一个账号，在「账号」里切换
                if !store.isServerMode {
                    Button { store.switchMember() } label: { row("person.2", L("切换成员"), detail: L("回到选人页")) }
                }
                NavigationLink(value: Route.activity) { row("clock", L("家里动态"), detail: nil) }
                if store.hasTrash {
                    NavigationLink(value: Route.trash) { row("trash", L("最近删除"), detail: nil) }
                }
            }

            Section("厨房") {
                NavigationLink(value: Route.cookware) { row("frying.pan", L("我的厨具"), detail: store.cookware.isEmpty ? L("未设置") : L("\(store.cookware.count) 件")) }
                NavigationLink(value: Route.locations) { row("mappin.and.ellipse", L("存放位置"), detail: L("\(store.managedLocations.count) 处")) }
                NavigationLink(value: Route.categories) { row("square.grid.2x2", L("分类管理"), detail: L("\(store.categories.count) 个大类")) }
                if store.isServerMode && !store.notePhotoStorageOff {
                    NavigationLink(value: Route.notePhotos) { row("photo.on.rectangle", L("购物备注照片"), detail: nil) }
                }
            }

            Section("提醒与偏好") {
                NavigationLink(value: Route.reminders) { row("bell", L("提醒天数"), detail: L("提前 \(store.expiringDays) 天")) }
                NavigationLink(value: Route.timezone) { row("globe.asia.australia", L("时区"), detail: LD(store.timezoneCity)) }
                NavigationLink(value: Route.language) { row("globe", L("语言"), detail: store.language.title) }
                NavigationLink(value: Route.theme) { row("paintpalette", L("外观与配色"), detail: "\(store.palette.title) · \(store.appearance.title)") }
                NavigationLink(value: Route.aiSettings) { row("sparkles", L("AI 助手"), detail: store.aiReady ? L("已开启") : L("未开启")) }
            }

            Section("数据与隐私") {
                NavigationLink(value: Route.server) { row("server.rack", L("服务器连接"), detail: store.isServerMode ? L("已连接") : L("演示数据")) }
                NavigationLink(value: Route.privacy) { row("hand.raised", L("隐私说明"), detail: nil) }
                NavigationLink(value: Route.export) { row("square.and.arrow.up", L("导出数据"), detail: nil) }
                // 连服务器时不提供：清空全家服务器上的数据不该是手机上的一个按钮
                if !store.isServerMode {
                    Button(role: .destructive) { confirmDelete1 = true } label: {
                        Label("删除全部数据", systemImage: "trash").foregroundStyle(Tone.expired)
                    }
                }
            }

            if store.isDemoFamily {
            Section {
                Toggle(isOn: $store.simulateOffline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("模拟断网")
                    }
                }
                Button("恢复演示数据") { store.resetDemo() }
            } header: { Text("演示工具") }
            }

            Section {
                Button(store.isServerMode ? L("退出这个账号") : L("退出家庭账号"), role: .destructive) { confirmLogout = true }
            } footer: {
                Text("\(AppInfo.displayName) \(AppInfo.version)").frame(maxWidth: .infinity).padding(.top, 12)
            }
        }
        .paperBackground()
        .readableListWidth()
        .navigationTitle("设置")
        .confirmationDialog("删除全部数据？", isPresented: $confirmDelete1, titleVisibility: .visible) {
            Button("继续", role: .destructive) { showDeleteFinal = true }
        } message: {
            Text("会删除家庭的全部库存、购物清单、今日菜单、自建菜谱和厨具，所有家人都会受影响。")
        }
        .sheet(isPresented: $showDeleteFinal) { DeleteAllSheet() }
        .confirmationDialog(store.isServerMode ? L("退出这个账号？") : L("退出家庭账号？"), isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出", role: .destructive) { if store.isServerMode { Task { await store.signOut() } } else { store.logout() } }
        } message: {
            Text(store.isServerMode ? L("这台设备会忘记这个账号，再用要重新输入密码。服务器上的数据不受影响。")
                 : L("这台设备会回到登录页。家庭数据会保留，重新登录后还在。只想换个人用，点「切换成员」就行。"))
        }
    }

    private func row(_ symbol: String, _ title: String, detail: String?) -> some View {
        SettingsDetailRow(title, detail: detail, symbol: symbol)
    }
}

/// Keep the setting name legible when its summary competes for space.
struct SettingsDetailRow: View {
    let title: String
    let detail: String?
    let symbol: String?

    init(_ title: String, detail: String?, symbol: String? = nil) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
    }

    var body: some View {
        HStack {
            Group {
                if let symbol {
                    Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(.tint) }
                } else {
                    Text(title)
                }
            }
            .foregroundStyle(Tone.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .layoutPriority(1)

            Spacer(minLength: 0)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Tone.inkSoft)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 删除全部（二次确认：输入“删除”）

private struct DeleteAllSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("这一步不能撤销", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Tone.expired).font(.headline)
                    Text("将删除：\(store.items.count) 件库存、\(store.shopping.count) 条购物项、\(store.recipes.filter { $0.source == .user }.count) 道自建菜谱、\(store.cookware.count) 件厨具和今日菜单。建议先导出备份。")
                        .font(.subheadline)
                }
                Section {
                    TextField("输入“删除”确认", text: $typed)
                } footer: { Text("请输入“删除”两个字") }
            }
            .paperBackground()
            .navigationTitle("最后确认")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .destructiveAction) {
                    Button("永久删除") {
                        if store.commit("删除全部数据", toast: L("已删除全部数据"), { store.deleteAllData() }) { dismiss() }
                    }
                    .foregroundStyle(Tone.expired)
                    .disabled(typed.trimmingCharacters(in: .whitespaces) != L("删除"))
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Account

struct AccountView: View {
    @Environment(AppStore.self) private var store
    @State private var name = ""
    @State private var color: UInt32 = 0
    @State private var error: String?
    @State private var pinMode: PinSetupSheet.Mode?

    var body: some View {
        Form {
            Section {
                HStack { Spacer(); MemberAvatar(member: preview, size: 84); Spacer() }.listRowBackground(Color.clear)
            }
            Section("头像颜色") {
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
                LabeledContent("名字") { TextField("家人怎么称呼你", text: $name).multilineTextAlignment(.trailing) }
                FieldError(text: error)
                SettingsDetailRow(L("家庭账号"), detail: store.account?.email ?? "")
                SettingsDetailRow(L("身份"), detail: store.isCreator ? L("家庭创建者") : L("家庭成员"))
            }
            Section {
                if store.me?.hasPin == true {
                    SettingsDetailRow(L("进入密码"), detail: L("已设（4 位数字）"))
                    Button("修改进入密码") { pinMode = .change }
                    Button("取消进入密码", role: .destructive) { pinMode = .remove }
                } else {
                    SettingsDetailRow(L("进入密码"), detail: L("没设"))
                    Button("设一个进入密码") { pinMode = .set }
                }
            } header: { Text("进入密码") } footer: {
                Text("设了以后，在成员选择页点你时要先输入密码。没设就直接进。只管这台设备上别人能不能用你的身份。")
            }
        }
        .paperBackground()
        .navigationTitle("我的资料")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    let n = name.trimmingCharacters(in: .whitespaces)
                    guard !n.isEmpty else { error = L("名字不能空着"); return }
                    store.commit("资料") {
                        if let i = store.members.firstIndex(where: { $0.id == store.meID }) { store.members[i].name = n; store.members[i].colorHex = color }
                    }
                }.fontWeight(.semibold)
            }
        }
        .onAppear { name = store.me?.name ?? ""; color = store.me?.colorHex ?? MemberColors.all[0] }
        .sheet(item: Binding(get: { pinMode.map(PinModeBox.init) }, set: { pinMode = $0?.mode })) { box in
            PinSetupSheet(mode: box.mode).environment(store).tint(store.palette.accent)
        }
    }

    private var preview: Member? {
        guard var m = store.me else { return nil }
        m.colorHex = color
        if !name.trimmingCharacters(in: .whitespaces).isEmpty { m.name = name }
        return m
    }
}

// MARK: - Reminders

struct RemindersView: View {
    @Environment(AppStore.self) private var store
    @State private var expiring = 2
    @State private var threshold = 3
    @State private var loaded = false

    var body: some View {
        LoadGate(key: "settings.reminders") {
            Form {
                Section {
                    Stepper(value: $expiring, in: 0...14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("即将过期：提前 \(expiring) 天").font(.headline)
                            Text(expiring == 0 ? L("只提醒当天到期的") : L("到期前 \(expiring) 天内的物品算“即将过期”")).font(.caption).foregroundStyle(Tone.inkSoft)
                        }
                    }
                }
                Section {
                    Stepper(value: $threshold, in: 1...30) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("补货阈值：默认 \(threshold) 天").font(.headline)
                        }
                    }
                }
            }
            .paperBackground()
            .onAppear {
                guard !loaded else { return }
                loaded = true
                expiring = store.expiringDays
                threshold = store.defaultThresholdDays
            }
        }
        .navigationTitle("提醒天数")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    store.commit("提醒设置") {
                        store.expiringDays = expiring
                        store.defaultThresholdDays = threshold
                    }
                }
                .fontWeight(.semibold)
                .disabled(!store.loadedKeys.contains("settings.reminders"))
            }
        }
    }
}

// MARK: - Timezone

struct TimezoneView: View {
    @Environment(AppStore.self) private var store
    @State private var search = ""
    static let cities: [(String, String)] = [
        ("北京", "UTC+8"), ("上海", "UTC+8"), ("广州", "UTC+8"), ("深圳", "UTC+8"), ("成都", "UTC+8"), ("重庆", "UTC+8"),
        ("杭州", "UTC+8"), ("武汉", "UTC+8"), ("西安", "UTC+8"), ("乌鲁木齐", L("UTC+8（当地习惯 UTC+6）")), ("拉萨", "UTC+8"),
        ("香港", "UTC+8"), ("澳门", "UTC+8"), ("台北", "UTC+8"), ("新加坡", "UTC+8"), ("吉隆坡", "UTC+8"),
        ("东京", "UTC+9"), ("首尔", "UTC+9"), ("曼谷", "UTC+7"), ("迪拜", "UTC+4"), ("莫斯科", "UTC+3"),
        ("伦敦", "UTC+0"), ("巴黎", "UTC+1"), ("柏林", "UTC+1"), ("纽约", "UTC−5"), ("多伦多", "UTC−5"),
        ("芝加哥", "UTC−6"), ("洛杉矶", "UTC−8"), ("温哥华", "UTC−8"), ("悉尼", "UTC+11"), ("墨尔本", "UTC+11"), ("奥克兰", "UTC+13"),
    ]

    var body: some View {
        LoadGate(key: "settings.timezone") {
            List {
                Section {
                    ForEach(Self.cities.filter { search.isEmpty || $0.0.contains(search) || LD($0.0).localizedCaseInsensitiveContains(search) }, id: \.0) { c in
                        Button {
                            store.commit("时区", toast: L("时区已改为 \(LD(c.0))")) { store.timezoneCity = c.0 }
                        } label: {
                            HStack {
                                Text(LD(c.0)).foregroundStyle(Tone.ink)
                                Text(c.1).font(.caption).foregroundStyle(Tone.inkSoft)
                                Spacer()
                                if store.timezoneCity == c.0 { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                        }
                    }
                }
            }
            .paperBackground()
        }
        .searchable(text: $search, prompt: "搜索城市，比如：成都")
        .navigationTitle("时区")
    }
}

// MARK: - Language

struct LanguageView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        List {
            Section {
                ForEach(AppLanguage.allCases) { l in
                    Button {
                        guard store.language != l else { return }
                        store.language = l
                    } label: {
                        HStack {
                            Text(verbatim: l.title).foregroundStyle(Tone.ink)
                            Spacer()
                            if store.language == l { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                    .listRowBackground(Tone.card)
                    .accessibilityAddTraits(store.language == l ? .isSelected : [])
                }
            } footer: {
                Text("界面文字、AI 写的内容和服务器的提示都会用这个语言。自己输入的名字和 HowToCook 菜谱不翻译。")
            }
        }
        .paperBackground()
        .readableListWidth()
        .navigationTitle("语言")
    }
}

// MARK: - Theme

struct ThemeView: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        @Bindable var store = store
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                CapsuleSegment(selection: $store.appearance, options: AppearanceMode.allCases) { $0.title }
                VStack(spacing: Space.m) {
                    ForEach(Palette.allCases) { p in
                        Button {
                            guard store.palette != p else { return }
                            store.palette = p
                            store.showToast(L("已换成「\(p.title)」"))
                        } label: { PaletteSwatchCard(palette: p, selected: store.palette == p) }
                            .buttonStyle(PressableStyle())
                            .accessibilityLabel("\(p.title)：\(p.subtitle)")
                            .accessibilityAddTraits(store.palette == p ? .isSelected : [])
                    }
                }
            }
            .padding(Space.page)
            .readableWidth()
        }
        .background(Tone.paper)
        .navigationTitle("外观与配色")
    }
}

/// 一张色卡：用这套自己的颜色画出来（不受当前配色影响），一眼看到底色、卡片、文字、主色、辅助色、状态色
struct PaletteSwatchCard: View {
    let palette: Palette
    let selected: Bool

    var body: some View {
        let p = palette
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.title).font(.title(.title3)).foregroundStyle(p.inkColor)
                    Text(p.subtitle).font(.caption).foregroundStyle(p.inkSoftColor)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(selected ? p.accent : p.inkSoftColor.opacity(0.5))
            }
            // 一块缩小的“卡片”：主色按钮、辅助色进度、状态条
            HStack(spacing: Space.s) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Capsule().fill(p.accent).frame(width: 54, height: 18)
                        Capsule().fill(p.washColor).frame(width: 34, height: 18)
                    }
                    ZStack(alignment: .leading) {
                        Capsule().fill(p.washColor)
                        GeometryReader { g in Capsule().fill(p.accent2).frame(width: g.size.width * 0.62) }
                    }
                    .frame(height: 6)
                    HStack(spacing: 3) {
                        ForEach(Array(p.statusColors.enumerated()), id: \.offset) { _, c in Capsule().fill(c).frame(height: 6) }
                    }
                }
                .padding(Space.s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(p.cardColor, in: RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
            }
            // 色值样本
            HStack(spacing: 0) {
                swatch(p.paperColor, L("底色"), outline: true)
                swatch(p.cardColor, L("卡片"), outline: true)
                swatch(p.inkColor, L("文字"))
                swatch(p.accent, L("主色"))
                swatch(p.accent2, L("辅助"))
            }
            HStack(spacing: 0) {
                ForEach(Array(zip(p.statusColors, [L("已过期"), L("快过期"), L("留意"), L("良好"), L("待补货")])), id: \.1) { c, t in
                    VStack(spacing: 4) {
                        Circle().fill(c).frame(width: 14, height: 14)
                        Text(t).font(.caption2.weight(.medium)).foregroundStyle(p.inkSoftColor)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(Space.l)
        .background(p.paperColor, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(selected ? p.accent : Tone.hairline, lineWidth: selected ? 2 : 1)
        }
        .softShadow()
    }

    private func swatch(_ c: Color, _ label: String, outline: Bool = false) -> some View {
        VStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(c)
                .frame(width: 40, height: 40)
                .overlay {
                    if outline { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.inkSoftColor.opacity(0.25), lineWidth: 1) }
                }
            Text(label).font(.caption2.weight(.medium)).foregroundStyle(palette.inkSoftColor)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - AI settings

struct AISettingsView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let asSheet: Bool
    var body: some View {
        @Bindable var store = store
        Form {
            Section {
                Toggle("启用 AI 助手", isOn: $store.aiEnabled)
                Toggle(isOn: $store.aiConsent) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("同意数据处理说明")
                        Text("你输入的文字、语音和照片只用于本次解析，不保存、不用于训练").font(.caption).foregroundStyle(Tone.inkSoft)
                    }
                }
            }
            Section("AI 会帮你做") {
                Label("把一句话、小票、商品照片拆成入库清单", systemImage: "tray.and.arrow.down")
                Label("根据想法和库存流式生成菜谱灵感", systemImage: "sparkles")
                Label("生成时遵守“只用我有的厨具”", systemImage: "frying.pan")
            }
        }
        .paperBackground()
        .navigationTitle("AI 助手")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if asSheet {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.fontWeight(.semibold) }
            }
        }
    }
}

// MARK: - Privacy & export

struct PrivacyView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("我们怎么对待你家的数据").font(.title(.title2))
                ForEach([
                    ("house", L("只在家庭内共享"), L("库存、菜谱、购物清单、厨具和今日菜单只对你家庭的成员可见。没有社交、分享和评论。")),
                    ("sparkles", L("AI 只做解析"), L("开启 AI 后，你主动提交的文字、语音、照片只用于当次识别，不会被保存或用于训练。")),
                    ("square.and.arrow.up", L("随时带走"), L("在「导出数据」里可以导出全部家庭数据的文本副本。")),
                    ("trash", L("随时删除"), L("「删除全部数据」会清空家庭数据，需要二次确认。")),
                ], id: \.1) { item in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: item.0).foregroundStyle(.tint).font(.title3).frame(width: 28)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.1).font(.headline)
                            Text(item.2).font(.subheadline).foregroundStyle(Tone.inkSoft)
                        }
                    }
                }
                PhotoCredits().padding(.top, 8)
            }
            .padding(20)
            .readableWidth(640)
        }
        .background(Tone.paper)
        .navigationTitle("隐私说明")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 演示菜谱的照片来自 Wikimedia Commons（CC0 / CC BY / CC BY-SA），按授权要求在 App 内署名。完整链接见 ios/CREDITS.md
private struct PhotoCredits: View {
    private let credits: [(dish: String, author: String, licence: String)] = [
        ("番茄炒蛋", "Huangdan2060", "CC BY 3.0"),
        ("清炒菠菜", "NeoBatfreak", "CC BY-SA 4.0"),
        ("蒜蓉西兰花", "Fumikas Sagisavas", "CC0"),
        ("青椒肉丝", "pelican from Tokyo, Japan", "CC BY-SA 2.0"),
        ("鱼香肉丝", "Guilhem Vellut from Paris, France", "CC BY 2.0"),
        ("回锅肉", "Alpha from Melbourne, Australia", "CC BY-SA 2.0"),
        ("红烧肉", "Valenzuela400", "CC BY-SA 4.0"),
        ("肉末茄子", "midnightbreakfastcafe", "CC BY 2.0"),
        ("麻婆豆腐", "Sichuanfoodlover", "CC BY-SA 4.0"),
        ("可乐鸡翅", "Alpha from Melbourne, Australia", "CC BY-SA 2.0"),
        ("烤箱蜜汁鸡翅", "jeffreyw", "CC BY 2.0"),
        ("酸辣土豆丝", "Ewan Munro from London, UK", "CC BY-SA 2.0"),
        ("西红柿鸡蛋汤", "NNU-10-HanRongrong", "CC BY 3.0"),
        ("蛋炒饭", "Gaurav Dhwaj Khadka", "CC BY-SA 4.0"),
        ("葱油拌面", "bryan... from Taipei, Taiwan", "CC BY-SA 2.0"),
        ("鸡蛋羹", "tak.wing", "CC BY-SA 2.0"),
        ("虾仁滑蛋", "Stefan Magdalinski", "CC BY 2.0"),
        ("空气炸锅薯条", "Horacio Cambeiro", "CC BY-SA 3.0"),
        ("妈妈的酸菜鱼", "ONWPY WHHCALIO 50028", "CC BY 4.0"),
        ("法式吐司", "Ocdp", "CC0"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("图片来源").font(.headline)
            Text("演示菜谱的照片来自 Wikimedia Commons，已裁成 4:3。").font(.subheadline).foregroundStyle(Tone.inkSoft)
            ForEach(credits, id: \.dish) { c in
                Text("\(c.dish)：\(c.author)，\(c.licence)").font(.footnote).foregroundStyle(Tone.inkSoft)
            }
        }
    }
}

struct ExportView: View {
    @Environment(AppStore.self) private var store
    @State private var fileURL: URL?
    @State private var working = false
    @State private var failed = false

    var body: some View {
        Form {
            Section {
                SettingsDetailRow(L("库存"), detail: L("\(store.items.count) 件"))
                SettingsDetailRow(L("菜谱"), detail: L("\(store.recipes.count) 道"))
                SettingsDetailRow(L("购物清单"), detail: L("\(store.shopping.count) 条"))
                SettingsDetailRow(L("厨具"), detail: L("\(store.cookware.count) 件"))
            } header: { Text("将导出") }
            Section {
                if let fileURL {
                    ShareLink(item: fileURL) { Label("存储或打开导出文件", systemImage: "square.and.arrow.up") }
                } else {
                    Button {
                        working = true
                        failed = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            working = false
                            if store.simulateOffline { failed = true; return }
                            let url = FileManager.default.temporaryDirectory.appendingPathComponent(L("\(AppInfo.displayName)导出-\(Date().monthDay).txt"))
                            do { try store.exportText().write(to: url, atomically: true, encoding: .utf8); fileURL = url; store.showToast(L("导出文件已生成")) }
                            catch { failed = true }
                        }
                    } label: {
                        HStack { Label("生成导出文件", systemImage: "doc.badge.arrow.up"); if working { Spacer(); ProgressView() } }
                    }
                    .disabled(working)
                }
                if failed { FieldError(text: L("没能生成文件：网络连接不上。恢复后再点一次。")) }
            }
        }
        .paperBackground()
        .navigationTitle("导出数据")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PinModeBox: Identifiable {
    let mode: PinSetupSheet.Mode
    var id: String { "\(mode)" }
}
