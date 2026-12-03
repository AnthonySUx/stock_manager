import SwiftUI

struct AICandidate: Identifiable {
    let id = UUID()
    var include = true
    var name: String
    var qty: String
    var unit: String
    var subcategoryID: UUID?
    var expiryDays: Int?
    var needsReview: String?
    var merge = true
    // 连服务器时：后端草稿里的 id、匹配到的待买项（确认时一起勾掉）
    var temporaryID: String?
    var matchedRestockID: Int?
    var restockAction: String?
}

struct AIIntakeView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case text = "文字", voice = "语音", receipt = "小票", photo = "商品照片"
    var title: String { LD(rawValue) }
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .text: return "text.cursor"
            case .voice: return "waveform"
            case .receipt: return "doc.text.viewfinder"
            case .photo: return "camera.viewfinder"
            }
        }
    }
    enum Phase { case input, parsing, review }

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var recording = false
    @State private var showCapture = false
    @State private var confirmLeave = false
    @State private var confirming = false

    /// 状态都在 store.intake 里：关掉弹窗、切页、退后台都不丢，也不取消识别
    private var session: IntakeSession { store.intake }

    var body: some View {
        @Bindable var session = store.intake
        NavigationStack {
            Group {
                if !store.aiReady || (store.isServerMode && !store.serverAIText) {
                    ScrollView { AIOffCard().padding(16) }.background(Tone.paper)
                } else {
                    switch session.phase {
                    case .input: inputView
                    case .parsing: parsingView
                    case .review: reviewView
                    }
                }
            }
            .navigationTitle("AI 入库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    switch session.phase {
                    case .review: Button("返回修改") { withAnimation(Motion.smooth) { session.phase = .input; session.state = .idle } }
                    case .parsing: Button("收起") { dismiss() }   // 识别继续在后台跑
                    case .input: Button("取消") { if session.hasInput { confirmLeave = true } else { store.discardIntake(); dismiss() } }
                    }
                }
                if session.phase == .review {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("入库 \(session.candidates.filter(\.include).count) 项", action: confirm)
                            .fontWeight(.semibold)
                            .disabled(session.candidates.filter(\.include).isEmpty || confirming)
                    }
                }
            }
            .confirmationDialog("刚填的内容怎么办？", isPresented: $confirmLeave, titleVisibility: .visible) {
                Button("留着，稍后在首页继续") { dismiss() }
                Button("放弃", role: .destructive) { store.discardIntake(); dismiss() }
                Button("接着填", role: .cancel) {}
            }
        }
        .sheet(isPresented: $showCapture) {
            // 录入用的拍照界面：拍和传可以混着来
            PhotoCaptureView(title: session.mode == .receipt ? L("拍小票") : L("拍商品"), limit: 6, initial: session.photos) { imgs in
                session.photos = imgs
                if !imgs.isEmpty { session.pickedSample = nil }
            }
            .tint(store.palette.accent)
        }
        .onAppear {
            store.intakeVisible = true
            if ProcessInfo.processInfo.arguments.contains("-autoparse"), session.phase == .input, !session.hasInput {
                session.text = "土鸡蛋30个，纯牛奶2盒、西兰花1颗，五花肉2斤，抽纸1提，猫砂2袋"
                store.startIntakeParse()
            }
        }
        .onDisappear { store.intakeVisible = false }
    }

    // MARK: Input

    private var inputView: some View {
        @Bindable var session = store.intake
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if case .failed(let why) = session.state {
                    Label("上次识别没成功：\(why)。内容都还在，可以再试一次。", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(Tone.expired)
                        .padding(Space.s)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Tone.expired.opacity(0.08), in: RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
                }
                Picker("方式", selection: $session.mode) {
                    ForEach(modes) { m in Label(m.title, systemImage: m.symbol).tag(m) }
                }
                .pickerStyle(.segmented)
                if store.isServerMode && modes.count < Mode.allCases.count {
                    Text(serverMissingNote).font(.caption).foregroundStyle(Tone.inkFaint)
                }

                Card {
                    switch session.mode {
                    case .text: textInput
                    case .voice: voiceInput
                    case .receipt: photoInput(title: L("拍一张购物小票"), samples: ["盒马小票 · 11月26日", "社区超市小票 · 11月24日"])
                    case .photo: photoInput(title: L("拍下刚买的商品"), samples: ["一箱可乐", "冰箱里一层的照片"])
                    }
                }

                Button { store.startIntakeParse() } label: {
                    Label(session.state.isFailed ? L("再试一次") : L("开始识别"), systemImage: "sparkles")
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!session.hasInput || !modes.contains(session.mode) || session.recorder.isRecording || session.transcribing)

            }
            .padding(16)
            .readableWidth(640)
        }
        .background(Tone.paper)
    }

    /// 连服务器时只给服务器开了的方式：看图要 vision，语音要 asr
    private var modes: [Mode] {
        guard store.isServerMode else { return Mode.allCases }
        return Mode.allCases.filter { m in
            switch m {
            case .text: return true
            case .voice: return store.serverAISpeech
            case .receipt, .photo: return store.serverAIVision
            }
        }
    }

    private var serverMissingNote: String {
        var missing: [String] = []
        if !store.serverAISpeech { missing.append(L("语音")) }
        if !store.serverAIVision { missing.append(L("拍照识别")) }
        return L("服务器还没开\(missing.joined(separator: L("和")))，现在只能用\(modes.map(\.title).joined(separator: listSep))。")
    }

    private var textInput: some View {
        @Bindable var session = store.intake
        return VStack(alignment: .leading, spacing: 10) {
            Text("买了什么，随便写").font(.headline)
            TextField("比如：鸡蛋30个、牛奶2盒、西兰花1颗，还有一提抽纸", text: $session.text, axis: .vertical)
                .lineLimit(4...8)
                .padding(12)
                .background(Tone.wash, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Button("填入示例") { session.text = "土鸡蛋30个，纯牛奶2盒、西兰花1颗，五花肉500g，抽纸1提，猫砂2袋" }
                .buttonStyle(SmallPillButtonStyle(tone: Tone.inkSoft))
        }
    }

    @ViewBuilder private var voiceInput: some View {
        if store.isServerMode { serverVoiceInput } else { demoVoiceInput }
    }

    /// 真录音：录完上传转文字，转好的话显示出来
    private var serverVoiceInput: some View {
        let rec = session.recorder
        return VStack(spacing: 14) {
            Text(rec.isRecording ? L("正在听…还剩 \(rec.remainingSeconds) 秒") : session.transcribing ? L("正在转成文字…") : (session.transcript.isEmpty ? L("点一下，说出买了什么") : L("听到的话")))
                .font(.headline)
            if !session.transcript.isEmpty {
                Text("“\(session.transcript)”").font(.body).foregroundStyle(Tone.ink).multilineTextAlignment(.center)
            }
            if let e = session.voiceError {
                Label(e, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Tone.expired)
            }
            HStack(spacing: 4) {
                ForEach(0..<18, id: \.self) { i in
                    Capsule().fill(.tint.opacity(rec.isRecording ? 0.8 : 0.25))
                        .frame(width: 4, height: rec.isRecording ? max(8, CGFloat(rec.level) * CGFloat([22, 34, 28, 36, 18, 30][i % 6])) : 8)
                }
            }
            .frame(height: 36)
            .animation(.easeOut(duration: 0.1), value: rec.level)
            if session.transcribing {
                ProgressView()
            } else {
                Button {
                    if rec.isRecording { store.stopIntakeVoice() }
                    else if let client = store.server { store.recordIntakeVoice(client) }
                } label: {
                    Image(systemName: rec.isRecording ? "stop.fill" : "mic.fill")
                        .font(.title)
                        .foregroundStyle(.white)
                        .frame(width: 72, height: 72)
                        .background(rec.isRecording ? AnyShapeStyle(Tone.expired) : AnyShapeStyle(.tint), in: Circle())
                }
                .accessibilityLabel(rec.isRecording ? L("停止录音") : L("开始录音"))
            }
            Text("最长 2 分钟。录音只用来转文字。").font(.caption).foregroundStyle(Tone.inkFaint)
        }
        .frame(maxWidth: .infinity)
    }

    private var demoVoiceInput: some View {
        VStack(spacing: 14) {
            Text(recording ? L("正在听…") : (session.transcript.isEmpty ? L("按住说出买了什么") : L("识别到的话"))).font(.headline)
            if !session.transcript.isEmpty {
                Text("“\(session.transcript)”").font(.body).foregroundStyle(Tone.ink).multilineTextAlignment(.center)
            }
            HStack(spacing: 4) {
                ForEach(0..<18, id: \.self) { i in
                    Capsule().fill(.tint.opacity(recording ? 0.8 : 0.25))
                        .frame(width: 4, height: recording ? CGFloat([10, 22, 34, 18, 28, 12][i % 6]) : 8)
                }
            }
            .frame(height: 36)
            .animation(.easeInOut(duration: 0.3).repeatForever(autoreverses: true), value: recording)
            Button {
                if recording {
                    recording = false
                    session.transcript = "买了两斤五花肉，一把小葱，还有一盒老豆腐和六罐可乐"
                } else {
                    session.transcript = ""
                    recording = true
                }
            } label: {
                Image(systemName: recording ? "stop.fill" : "mic.fill")
                    .font(.title)
                    .foregroundStyle(.white)
                    .frame(width: 72, height: 72)
                    .background(recording ? AnyShapeStyle(Tone.expired) : AnyShapeStyle(.tint), in: Circle())
            }
            .accessibilityLabel(recording ? L("停止录音") : L("开始录音"))
            Text("模拟语音").font(.caption).foregroundStyle(Tone.inkFaint)
        }
        .frame(maxWidth: .infinity)
    }

    /// 拍照 / 传图：打开录入拍照界面；拍好的图在这里排成一行
    private func photoInput(title: String, samples: [String]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            if session.photos.isEmpty {
                Button { showCapture = true } label: {
                    VStack(spacing: 8) {
                        Image(systemName: "camera.viewfinder").font(.system(size: 34, weight: .light))
                        Text("拍照或从相册选").font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.tint)
                    .frame(maxWidth: .infinity).frame(height: 120)
                    .background(Tone.wash, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(PressableStyle())
            } else {
                Button { showCapture = true } label: {
                    HStack(spacing: Space.xs) {
                        ForEach(Array(session.photos.enumerated()), id: \.offset) { _, img in
                            Image(uiImage: img).resizable().scaledToFill().frame(width: 64, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        Spacer(minLength: 0)
                        Text("改").font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("已选 \(session.photos.count) 张照片，点开修改")
            }
            if session.photos.isEmpty && !store.isServerMode {
                VStack(alignment: .leading, spacing: 6) {
                    Text("没有现成照片？用示例试试：").font(.footnote).foregroundStyle(Tone.inkSoft)
                    FlowLayout(spacing: 6) {
                        ForEach(samples, id: \.self) { s in
                            SelectChip(text: s, selected: session.pickedSample == s) { session.pickedSample = s }
                        }
                    }
                }
            }
        }
    }

    // MARK: Parsing：明确告诉人它在算；可以收起去干别的

    private var parsingView: some View {
        VStack(spacing: 22) {
            Spacer()
            ZStack {
                Circle().stroke(Tone.wash, lineWidth: 6)
                Circle().trim(from: 0, to: session.progress).stroke(.tint, style: StrokeStyle(lineWidth: 6, lineCap: .round)).rotationEffect(.degrees(-90))
                Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(.tint)
                    .symbolEffect(.pulse, options: .repeating)
            }
            .frame(width: 96, height: 96)
            Text(parsingLabel).font(.title(.title3)).foregroundStyle(Tone.ink)
            Text(session.stage.isEmpty ? L("准备中…") : "\(session.stage)…").font(.subheadline).foregroundStyle(Tone.inkSoft)
                .contentTransition(.opacity)
                .animation(Motion.snappy, value: session.stage)
            Text("可以先去干别的，识别会在后台接着跑，好了会提醒你。").font(.footnote).foregroundStyle(Tone.inkFaint)
                .multilineTextAlignment(.center)
            VStack(spacing: Space.xs) {
                Button { dismiss() } label: { Label("收起，好了叫我", systemImage: "arrow.down.right.and.arrow.up.left") }
                    .buttonStyle(SoftButtonStyle(fullWidth: true))
                Button("取消识别") { store.cancelIntakeParse() }
                    .font(.subheadline).foregroundStyle(Tone.inkSoft)
            }
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Tone.paper)
    }

    private var parsingLabel: String {
        switch session.mode {
        case .text: return L("正在理解你写的内容")
        case .voice: return L("正在整理你说的话")
        case .receipt: return L("正在识别小票")
        case .photo: return L("正在识别商品")
        }
    }

    // MARK: Review

    private var reviewView: some View {
        @Bindable var session = store.intake
        return List {
            ForEach($session.candidates) { $c in
                Section {
                    CandidateEditor(candidate: $c)
                }
            }
            if store.isServerMode && !session.draft.unparsed.isEmpty {
                Section("没看懂的部分") {
                    ForEach(session.draft.unparsed, id: \.self) { Text($0).font(.subheadline).foregroundStyle(Tone.inkSoft) }
                }
            }
            Section {
                Button("这批都不要了", role: .destructive) { store.discardIntake(); dismiss() }
            } footer: {
                Text("关掉也没关系，首页会留一个「查看」入口，回来再确认。")
            }
        }
        .paperBackground()
    }

    // MARK: Actions

    private func confirm() {
        let s = session
        let chosen = s.candidates.filter(\.include)
        var bad = false
        for i in s.candidates.indices where s.candidates[i].include {
            if s.candidates[i].name.trimmingCharacters(in: .whitespaces).isEmpty || parseNumber(s.candidates[i].qty) == nil {
                s.candidates[i].needsReview = L("名称和数量要填好")
                bad = true
            }
        }
        guard !bad else { UINotificationFeedbackGenerator().notificationOccurred(.error); return }
        if let client = store.server {
            guard !confirming else { return }
            confirming = true
            Task {
                defer { confirming = false }
                if await store.confirmServerIntake(chosen, client: client) { store.discardIntake(); dismiss() }
            }
            return
        }
        let ok = store.commit("AI 入库", toast: L("已入库 \(chosen.count) 项")) {
            for c in chosen {
                let qty = parseNumber(c.qty) ?? 1
                if c.merge, let existing = store.existingItem(named: c.name, unit: c.unit) {
                    store.mergeInto(existing.id, qty: qty, expiry: c.expiryDays.map { Date.day($0) })
                } else {
                    store.addItem(InventoryItem(name: c.name, quantity: qty, unit: c.unit, subcategoryID: c.subcategoryID,
                                                expiry: c.expiryDays.map { Date.day($0) }, location: store.lastLocation, createdBy: store.meID))
                }
            }
        }
        if ok { store.discardIntake(); dismiss() }
    }
}

extension AITaskState {
    var isFailed: Bool { if case .failed = self { return true } else { return false } }
}

private struct CandidateEditor: View {
    @Environment(AppStore.self) private var store
    @Binding var candidate: AICandidate

    /// 固定几档；AI 读到印刷日期时可能是别的天数，也放进去
    private var expiryChoices: [Int] {
        var all = [2, 3, 7, 14, 30, 90, 180, 365]
        if let d = candidate.expiryDays, !all.contains(d) { all.append(d); all.sort() }
        return all
    }
    private func expiryLabel(_ d: Int) -> String {
        if d < 0 { return L("已过期 \(-d) 天") }
        if d == 0 { return L("今天") }
        if d >= 30 && d % 30 == 0 || [90, 180, 365].contains(d) { return L("约\(d / 30)个月后") }
        return L("\(d)天后")
    }

    var body: some View {
        Toggle(isOn: $candidate.include) {
            HStack(spacing: 8) {
                Image(systemName: Glyphs.symbol(forSub: store.sub(candidate.subcategoryID)?.sub.name)).foregroundStyle(Tone.inkSoft)
                Text(candidate.name.isEmpty ? L("未命名") : candidate.name).font(.headline)
            }
        }
        if candidate.include {
            if let r = candidate.needsReview {
                Label(r, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Tone.soon)
            }
            LabeledContent("名称") { TextField("名称", text: $candidate.name).multilineTextAlignment(.trailing) }
            LabeledContent("数量") {
                HStack {
                    QtyStepper(text: $candidate.qty, unit: "", context: .stock, title: L("数量"))
                    TextField("单位", text: $candidate.unit).frame(width: 52).multilineTextAlignment(.center)
                        .padding(.vertical, 4).background(Tone.wash, in: Capsule())
                }
            }
            Picker("分类", selection: $candidate.subcategoryID) {
                Text("未分类").tag(UUID?.none)
                ForEach(store.categories) { g in
                    Section(g.name) { ForEach(g.subs) { s in Text(s.name).tag(Optional(s.id)) } }
                }
            }
            Picker("过期", selection: $candidate.expiryDays) {
                Text("不填").tag(Int?.none)
                ForEach(expiryChoices, id: \.self) { d in Text(expiryLabel(d)).tag(Optional(d)) }
            }
            if let rid = candidate.matchedRestockID, candidate.restockAction != nil,
               let item = store.shopping.first(where: { $0.id == RemoteID.uuid(.restock, rid) }) {
                Label("会顺手勾掉购物清单里的「\(item.name)」", systemImage: "checklist.checked")
                    .font(.footnote).foregroundStyle(Tone.inkSoft)
            }
            if candidate.matchedRestockID == nil, let existing = store.existingItem(named: candidate.name, unit: candidate.unit) {
                Toggle(isOn: $candidate.merge) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("合并到已有库存")
                        Text("已有「\(existing.name) \(qtyText(existing.quantity, existing.unit))」，避免重复").font(.caption).foregroundStyle(Tone.inkSoft)
                    }
                }
            }
        }
    }
}

/// 模拟 AI 解析：中文顿号/逗号/空格分隔，提取数量和单位
enum AIParser {
    static func parse(_ raw: String, store: AppStore) -> [AICandidate] {
        let cnNums: [String: String] = ["一": "1", "两": "2", "二": "2", "三": "3", "四": "4", "五": "5", "六": "6", "七": "7", "八": "8", "九": "9", "十": "10"]
        var s = raw
        for w in ["买了", "还有", "和", "以及", "另外"] { s = s.replacingOccurrences(of: w, with: "，") }
        let parts = s.components(separatedBy: CharacterSet(charactersIn: "，,、;；\n 。")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let units = (Matcher.commonUnits + ["枚", "颗", "斤", "份", "杯", "支", "听", "只"]).sorted { $0.count > $1.count }
        return parts.map { p in
            var t = p
            for (k, v) in cnNums { for u in units { t = t.replacingOccurrences(of: k + u, with: v + u) } }
            var qty = "1", unit = "", name = t, review: String?
            let scanner = t
            if let r = scanner.range(of: "[0-9]+(\\.[0-9]+)?", options: .regularExpression) {
                qty = String(scanner[r])
                let before = String(scanner[..<r.lowerBound])
                let after = String(scanner[r.upperBound...])
                if let u = units.first(where: { after.hasPrefix($0) }) {
                    unit = u
                    let rest = String(after.dropFirst(u.count))
                    name = before.isEmpty ? rest : before
                } else if let u = units.first(where: { before.hasSuffix($0) }) {
                    unit = u
                    name = after
                } else {
                    name = before.isEmpty ? after : before
                    review = L("没认出单位，请补上")
                }
            } else {
                review = L("没写数量，先按 1 处理")
            }
            if unit == L("斤") { review = L("单位是“斤”，不会自动换算成克") }
            name = name.trimmingCharacters(in: .whitespaces)
            if name.contains(L("三文鱼")) { review = L("小票上这行有点模糊，核对一下数量") }
            let sub = store.guessSubcategory(for: name)
            let isFood = sub.flatMap { store.sub($0)?.sub.entersRecipes } ?? false
            let days: Int? = isFood ? defaultDays(name) : nil
            return AICandidate(name: name, qty: qty, unit: unit.isEmpty ? "个" : unit, subcategoryID: sub, expiryDays: days, needsReview: review)
        }
    }

    static func defaultDays(_ name: String) -> Int? {
        let s = Matcher.guessSubcategoryName(name)
        switch s {
        case "蔬菜": return 3
        case "水果": return 7
        case "肉禽", "水产": return 2
        case "蛋奶": return name.contains("蛋") ? 14 : 7
        case "主食": return 90
        case "调味": return 365
        default: return nil
        }
    }
}

/// AI 没开启时：说明缺什么 + 一次点击到达开启位置
struct AIOffCard: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        if store.isServerMode && store.aiReady { serverOff } else { appOff }
    }

    /// 连着服务器、App 里也开了，但服务器没配 AI
    private var serverOff: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Label("家里的服务器还没开 AI", systemImage: "sparkles").font(.title(.title3)).foregroundStyle(Tone.ink)
                Text("AI 入库和 AI 探索由服务器调用 AI 服务。请管理服务器的人配置好 AI 密钥，然后在「设置 → 家里的服务器」里点刷新。")
                    .font(.subheadline).foregroundStyle(Tone.inkSoft)
            }
        }
    }

    private var appOff: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Label("AI 助手还没开启", systemImage: "sparkles").font(.title(.title3)).foregroundStyle(Tone.ink)
                Text("要用 AI 入库和 AI 探索，还差：").font(.subheadline).foregroundStyle(Tone.inkSoft)
                VStack(alignment: .leading, spacing: 6) {
                    requirement(L("打开「AI 助手」开关"), done: store.aiEnabled)
                    requirement(L("同意数据处理说明（只用于解析，不做训练）"), done: store.aiConsent)
                }
                Button { store.sheet = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { store.sheet = .enableAI } } label: {
                    Label("去开启", systemImage: "arrow.right.circle.fill")
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
    }
    private func requirement(_ t: String, done: Bool) -> some View {
        Label(t, systemImage: done ? "checkmark.circle.fill" : "circle")
            .font(.subheadline)
            .foregroundStyle(done ? Tone.fresh : Tone.ink)
    }
}
