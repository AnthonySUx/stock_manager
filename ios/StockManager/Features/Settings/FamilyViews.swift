import SwiftUI

struct FamilyView: View {
    @Environment(AppStore.self) private var store
    @State private var removing: Member?
    @State private var confirmLeave = false
    @State private var showTransfer = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var addingMember = false
    @State private var newMember = ""

    var body: some View {
        LoadGate(key: "family") {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: -10) {
                            ForEach(store.familyMembers) { m in MemberAvatar(member: m, size: 44) }
                        }
                        HStack {
                            Text(store.family?.name ?? "").font(.title(.title2))
                            if store.isCreator {
                                Button { newName = store.family?.name ?? ""; renaming = true } label: { Image(systemName: "pencil") }
                                    .buttonStyle(.borderless).accessibilityLabel("修改家庭名称")
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section {
                    ForEach(store.familyMembers) { m in
                        HStack(spacing: 12) {
                            MemberAvatar(member: m, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(m.name).font(.body.weight(.medium)).lineLimit(1)
                                    if m.id == store.meID { Text("我").font(.caption2.weight(.bold)).foregroundStyle(.tint) }
                                }
                                Text(m.hasPin ? L("设了进入密码") : L("没设进入密码"))
                                    .font(.caption)
                                    .foregroundStyle(Tone.inkSoft)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .layoutPriority(1)
                            Spacer(minLength: 0)
                            if store.family?.creatorID == m.id && !store.isServerMode {
                                StatusBadge(text: L("创建者"), tone: Tone.soon, symbol: "crown.fill")
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            if store.isCreator && m.id != store.meID {
                                Button(role: .destructive) { removing = m } label: { Label("移除", systemImage: "person.badge.minus") }
                            }
                        }
                    }
                } header: { Text("成员 · \(store.familyMembers.count)") }

                Section {
                    SettingsDetailRow(store.isServerMode ? L("服务器") : L("家庭账号"), detail: store.account?.email ?? "")
                    Button { newMember = ""; addingMember = true } label: { Label("添加成员", systemImage: "person.badge.plus") }
                } header: { Text("账号") } footer: {
                    Text("全家用同一个家庭账号登录，进来后在成员选择页点自己。每个人可以在「我的资料」里给自己设进入密码。")
                }

                Section("最近动态") {
                    ForEach(store.activities.prefix(5)) { a in ActivityRow(activity: a) }
                    NavigationLink("查看全部", value: Route.activity)
                }

                // 连服务器时没有「创建者 / 管理权」：所有成员一样，家庭本身不能在 App 里解散
                if store.isCreator && !store.isServerMode {
                    Section {
                        if store.familyMembers.count > 1 {
                            Button("转让管理权") { showTransfer = true }
                        } else {
                            Button("解散家庭", role: .destructive) { confirmLeave = true }
                        }
                    }
                }
            }
            .paperBackground()
        }
        .navigationTitle("家庭与成员")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("把 \(removing?.name ?? "") 移出家庭？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { m in
            Button(L("移除"), role: .destructive) { store.commit("移除成员", toast: L("已移除 \(m.name)")) { store.removeMember(m.id) } }
        } message: { _ in Text("对方将看不到家庭的库存和菜单，TA 之前的操作记录会保留。") }
        .confirmationDialog(leaveTitle, isPresented: $confirmLeave, titleVisibility: .visible) {
            if store.isCreator && store.familyMembers.count > 1 {
                Button("先转让管理权") { showTransfer = true }
            } else {
                Button(store.familyMembers.count <= 1 ? L("解散") : L("退出"), role: .destructive) {
                    store.commit("退出家庭", toast: nil) { store.leaveFamily() }
                }
            }
        } message: { Text(store.familyMembers.count <= 1 ? L("你是唯一成员，解散后家庭数据会被清空。") : L("退出后你将看不到这个家庭的数据，可以用邀请码重新加入。")) }
        .sheet(isPresented: $showTransfer) { TransferSheet() }
        .alert("添加成员", isPresented: $addingMember) {
            TextField("名字，比如：奶奶", text: $newMember)
            Button("取消", role: .cancel) {}
            Button("添加") {
                let n = newMember.trimmingCharacters(in: .whitespaces)
                guard !n.isEmpty else { return }
                let c = MemberColors.all[store.familyMembers.count % MemberColors.all.count]
                store.commit("添加成员", toast: L("已添加 \(n)")) { store.addMember(name: n, colorHex: c) }
            }
        } message: { Text("家人用同一个家庭账号登录，进来后选自己") }
        .alert("家庭名称", isPresented: $renaming) {
            TextField("家庭名称", text: $newName)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let n = newName.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { store.commit("家庭名称") { store.family?.name = n } }
            }
        }
    }

    private var leaveTitle: String {
        if store.isCreator && store.familyMembers.count > 1 { return L("你是创建者") }
        return store.familyMembers.count <= 1 ? L("解散家庭？") : L("退出「\(store.family?.name ?? "")」？")
    }
}

private struct TransferSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List(store.familyMembers.filter { $0.id != store.meID }) { m in
                Button {
                    if store.commit("转让管理权", toast: L("管理权已交给 \(m.name)"), { store.transferCreator(to: m.id) }) { dismiss() }
                } label: {
                    HStack { MemberAvatar(member: m, size: 36); Text(m.name).foregroundStyle(Tone.ink) }
                }
            }
            .paperBackground()
            .navigationTitle("交给谁管理？")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - 谁在用这个 App？（像 Netflix 的成员选择）

struct ProfilePickerView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let isOnboarding: Bool
    @State private var verifying: Member?

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 6) {
                    Text(store.family?.name ?? "").font(.subheadline).foregroundStyle(Tone.inkSoft)
                    Text("谁在用\(AppInfo.displayName)？").font(.title(.largeTitle)).foregroundStyle(Tone.ink)
                    if isOnboarding, let a = store.account {
                        Text(store.isServerMode ? L("已连接 \(a.email)") : L("家庭账号 \(a.email)")).font(.caption).foregroundStyle(Tone.inkFaint)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 20, alignment: .top)], alignment: .center, spacing: 28) {
                    ForEach(store.familyMembers) { m in
                        Button { pick(m) } label: {
                            VStack(spacing: 10) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 30, style: .continuous).fill(m.color.opacity(0.16))
                                    Text(m.monogram).font(.system(size: 46, weight: .heavy)).foregroundStyle(m.color)
                                }
                                .frame(width: 104, height: 104)
                                .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(store.meID == m.id && !isOnboarding ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 3))
                                .overlay(alignment: .bottomTrailing) {
                                    // 设了进入密码的成员：右下角一个小锁
                                    if m.hasPin {
                                        Image(systemName: "lock.fill").font(.caption.weight(.bold)).foregroundStyle(Tone.inkSoft)
                                            .frame(width: 30, height: 30)
                                            .background(Tone.card, in: Circle())
                                            .shadow(color: Tone.shadow.opacity(0.12), radius: 3, y: 1)
                                            .offset(x: 6, y: 6)
                                    }
                                }
                                Text(m.name).font(.headline).foregroundStyle(Tone.ink)
                                Text(store.family?.creatorID == m.id && !store.isServerMode ? L("创建者") : " ").font(.caption2).foregroundStyle(Tone.inkSoft)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("以 \(m.name) 的身份使用\(m.hasPin ? "，需要密码" : "")")
                    }
                }
                // 连服务器、服务器上还没有成员：先建一个
                if store.isServerMode && store.familyMembers.isEmpty {
                    FirstServerMember()
                }
                if isOnboarding {
                    Button(store.isServerMode ? L("断开服务器") : L("退出家庭账号")) {
                        if store.isServerMode { store.disconnectServer() } else { store.logout() }
                    }
                        .font(.footnote).foregroundStyle(Tone.inkSoft)
                        .padding(.top, Space.s)
                }
            }
            .padding(24)
            .padding(.top, isOnboarding ? 40 : 0)
            .readableWidth(600)
        }
        .background(Tone.paper)
        .toolbar {
            if !isOnboarding { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .sheet(item: $verifying) { m in
            PinEntrySheet(member: m) { enter(m) }
                .environment(store)
                .tint(store.palette.accent)
        }
    }

    /// 设了密码先验；没设直接进；当前就是这个人也直接进
    private func pick(_ m: Member) {
        if m.hasPin && !(m.id == store.currentMemberID) { verifying = m } else { enter(m) }
    }

    private func enter(_ m: Member) {
        store.chooseMember(m.id)
        if !isOnboarding { store.showToast(L("现在是 \(m.name)"), symbol: "person.crop.circle.badge.checkmark"); dismiss() }
    }
}

/// 服务器上一个成员都没有时：填名字建第一个成员
private struct FirstServerMember: View {
    @Environment(AppStore.self) private var store
    @State private var name = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: Space.s) {
            Text("服务器上还没有家庭成员，先添加你自己").font(.subheadline).foregroundStyle(Tone.inkSoft)
            TextField("名字", text: $name)
                .textFieldStyle(.roundedBorder).frame(maxWidth: 260)
            if let error { Text(error).font(.footnote).foregroundStyle(Tone.expired) }
            Button(working ? L("正在添加…") : L("添加")) {
                Task { @MainActor in
                    working = true
                    defer { working = false }
                    do { try await store.createServerMember(name: name.trimmingCharacters(in: .whitespaces), colorHex: 0xC0532E) }
                    catch { self.error = error.localizedDescription }
                }
            }
            .buttonStyle(PrimaryButtonStyle(fullWidth: false))
            .disabled(working || name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }
}

// MARK: - Categories（两级、拖动排序、是否进菜谱）

struct CategoriesView: View {
    @Environment(AppStore.self) private var store
    @State private var adding: CategoryGroup?
    @State private var newSub = ""
    @State private var addingGroup = false
    @State private var newGroup = ""
    /// 进页面时的分类：连服务器时保存要和它比，发增删改
    @State private var original: [CategoryGroup] = []


    /// 默认保质期的可选天数；服务器上设了别的天数也放进去
    static func shelfChoices(_ current: Int?) -> [Int] {
        var all = [3, 7, 14, 30, 90, 180, 365, 730]
        if let c = current, !all.contains(c) { all.append(c); all.sort() }
        return all
    }
    static func shelfText(_ d: Int) -> String {
        if d >= 365 && d % 365 == 0 { return L("\(d / 365) 年") }
        if d >= 30 && d % 30 == 0 { return L("\(d / 30) 个月") }
        return L("\(d) 天")
    }

    var body: some View {
        @Bindable var store = store
        List {
            Section {
                Text("打开「进菜谱」的分类才参与菜谱匹配")
                    .font(.footnote).foregroundStyle(Tone.inkSoft)
            }
            Section("大类") {
                ForEach(store.categories) { g in
                    HStack {
                        Text(g.name)
                        Spacer()
                        Text(g.entersRecipes ? L("进菜谱") : L("仅库存")).font(.caption).foregroundStyle(g.entersRecipes ? Tone.fresh : Tone.inkSoft)
                    }
                }
                .onMove { store.categories.move(fromOffsets: $0, toOffset: $1) }
                Button { addingGroup = true } label: { Label("新建大类", systemImage: "plus") }
            }
            ForEach($store.categories) { $g in
                Section {
                    ForEach($g.subs) { $s in
                        Toggle(isOn: $s.entersRecipes) {
                            VStack(alignment: .leading, spacing: 2) {
                                Label(s.name, systemImage: s.symbol)
                                // 默认保质期：新增这类库存时按它预填过期日
                                Menu {
                                    Picker("默认保质期", selection: $s.shelfDays) {
                                        Text("不设").tag(Int?.none)
                                        ForEach(Self.shelfChoices(s.shelfDays), id: \.self) { d in Text(Self.shelfText(d)).tag(Optional(d)) }
                                    }
                                } label: {
                                    Text(s.shelfDays.map { L("默认保质期 \(Self.shelfText($0))") } ?? L("默认保质期：不设"))
                                        .font(.caption).foregroundStyle(.tint)
                                }
                                .accessibilityLabel("\(s.name) 的默认保质期")
                            }
                        }
                    }
                    .onMove { g.subs.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { g.subs.remove(atOffsets: $0) }
                    Button { adding = g; newSub = "" } label: { Label("加子分类", systemImage: "plus") }
                } header: {
                    HStack {
                        Text(g.name)
                        Spacer()
                        Text("进菜谱").font(.caption2)
                    }
                }
            }
        }
        .paperBackground()
        .environment(\.editMode, .constant(.active))
            .tint(store.palette.accent)
        .navigationTitle("分类管理")
        .onAppear { if original.isEmpty { original = store.categories } }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    if store.isServerMode {
                        if let problem = store.pushCategoryChanges(from: original) {
                            store.banner = NetworkBanner(message: problem, retry: nil)
                            store.categories = original
                        } else {
                            store.showToast(L("已保存"))
                            original = store.categories
                        }
                    } else {
                        store.commit("分类") {}
                    }
                }.fontWeight(.semibold)
            }
        }
        .alert("新子分类", isPresented: Binding(get: { adding != nil }, set: { if !$0 { adding = nil } })) {
            TextField("名称", text: $newSub)
            Button("取消", role: .cancel) {}
            Button("添加") {
                let n = newSub.trimmingCharacters(in: .whitespaces)
                if let g = adding, !n.isEmpty, let i = store.categories.firstIndex(where: { $0.id == g.id }) {
                    store.categories[i].subs.append(Subcategory(name: n, emoji: "", entersRecipes: g.name == "食品"))
                }
            }
        }
        .alert("新建大类", isPresented: $addingGroup) {
            TextField("名称", text: $newGroup)
            Button("取消", role: .cancel) {}
            Button("添加") {
                let n = newGroup.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { store.categories.append(CategoryGroup(name: n, emoji: "", subs: [Subcategory(name: n, emoji: "", entersRecipes: false)])) }
                newGroup = ""
            }
        }
    }
}
