import SwiftUI

struct AICandidate: Identifiable, Codable {
    struct ReviewEdits: OptionSet, Codable {
        let rawValue: Int
        static let name = Self(rawValue: 1 << 0)
        static let quantity = Self(rawValue: 1 << 1)
        static let unit = Self(rawValue: 1 << 2)
        static let category = Self(rawValue: 1 << 3)
        static let expiration = Self(rawValue: 1 << 4)
    }

    private(set) var id = UUID()
    var include = true
    var name: String { didSet { if name != oldValue { edited.insert(.name) } } }
    var qty: String {
        didSet {
            if qty != oldValue {
                edited.insert(.quantity)
                restockUnitMismatch = nil
            }
        }
    }
    var unit: String {
        didSet {
            if unit != oldValue {
                edited.insert(.unit)
                restockUnitMismatch = nil
            }
        }
    }
    var subcategoryID: UUID? { didSet { if subcategoryID != oldValue { edited.insert(.category) } } }
    var expiryDays: Int? { didSet { if expiryDays != oldValue { edited.insert(.expiration) } } }
    var needsReview: String?
    var restockUnitMismatch: String?
    var merge = true
    var temporaryID: String?
    var matchedRestockID: Int?
    var restockAction: String?
    private(set) var edited: ReviewEdits = []

    var hasReviewEdits: Bool { !edited.isEmpty || !include || !merge }

    mutating func keepReviewEdits(from previous: Self) {
        id = previous.id
        include = previous.include
        merge = previous.merge
        if previous.edited.contains(.name) { name = previous.name }
        if previous.edited.contains(.quantity) { qty = previous.qty }
        if previous.edited.contains(.unit) { unit = previous.unit }
        if previous.edited.contains(.category) { subcategoryID = previous.subcategoryID }
        if previous.edited.contains(.expiration) { expiryDays = previous.expiryDays }
        edited = previous.edited
    }

    mutating func addRecognizedQuantity(_ total: Double) {
        let reviewEdits = edited
        qty = editableQuantity(total)
        edited = reviewEdits
    }
}

struct AIIntakeView: View {
    enum Phase: String, Codable { case input, parsing, review }

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var recording = false
    @State private var showCapture = false
    @State private var confirmLeave = false
    @State private var confirming = false
    @FocusState private var writing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 状态都在 store.intake 里：关掉弹窗、切页、退后台都不丢，也不取消识别
    private var session: IntakeSession { store.intake }

    private var allowsText: Bool { !store.isServerMode || store.serverAIText }
    private var allowsSpeech: Bool { allowsText && (!store.isServerMode || store.serverAISpeech) }
    private var allowsPhotos: Bool { !store.isServerMode || store.serverAIVision }
    private var canRecognize: Bool { (allowsText && !session.trimmedText.isEmpty) || (allowsPhotos && !session.photos.isEmpty) }
    private var canStartRecognition: Bool {
        switch session.interruptedStep {
        case .text: allowsText && !session.trimmedText.isEmpty
        case .photos: allowsPhotos && !session.photos.isEmpty
        case nil: canRecognize
        }
    }
    private var includedCount: Int { session.candidates.filter(\.include).count }

    var body: some View {
        NavigationStack {
            Group {
                switch session.phase {
                case .input:
                    if store.aiReady && (allowsText || allowsPhotos) {
                        inputView
                    } else {
                        ScrollView { AIOffCard().padding(16) }.background(Tone.paper)
                    }
                case .parsing: parsingView
                case .review: reviewView
                }
            }
            .navigationTitle("AI 入库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    switch session.phase {
                    case .review:
                        // 补录用列表里的「继续添加」。这里只关掉弹窗，草稿留在首页「查看」
                        Button("关闭") { dismiss() }.disabled(confirming)
                    case .parsing:
                        // 识别继续在后台跑。「收起」的译文是折叠的意思，关弹窗用「关闭」
                        Button("关闭") { dismiss() }
                    case .input:
                        Button("取消") {
                            if session.isUnfinished { confirmLeave = true }
                            else { store.discardIntake(); dismiss() }
                        }
                    }
                }
            }
            .confirmationDialog("刚填的内容怎么办？", isPresented: $confirmLeave, titleVisibility: .visible) {
                Button("留着，稍后在首页继续") { dismiss() }
                Button("放弃", role: .destructive) { store.discardIntake(); dismiss() }
                Button("接着填", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(confirming)
        .sheet(isPresented: $showCapture) {
            PhotoCaptureView(title: L("小票或商品照片"), limit: IntakeSession.photoLimit - session.photos.count) { images in
                session.addPhotos(images.map { IntakePhoto(image: $0) })
            }
            .tint(store.palette.accent)
        }
        .onAppear {
            store.intakeVisible = true
            if !store.isServerMode, ProcessInfo.processInfo.arguments.contains("-autoparse"),
               !session.isUnfinished {
                session.text = DemoIntakeSample.text.input
                store.startIntakeParse()
            }
        }
        .onDisappear { store.intakeVisible = false }
    }

    // MARK: Input

    private var inputView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if case .failed(let why) = session.state {
                    Label("上次识别没成功：\(why)。内容都还在，可以再试一次。", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(Tone.expired)
                        .padding(Space.s)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Tone.expired.opacity(0.08), in: RoundedRectangle(cornerRadius: Radius.inner))
                }
                if store.isServerMode && (!allowsSpeech || !allowsPhotos || !allowsText) {
                    Text(serverMissingNote).font(.caption).foregroundStyle(Tone.inkFaint)
                }
                if allowsText { Card { textInput } }
                if allowsPhotos { Card { photoInput } }

                Button {
                    writing = false
                    store.startIntakeParse()
                } label: {
                    Label(recognitionActionTitle, systemImage: "sparkles")
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!canStartRecognition || recording || session.voiceTask != nil)

                if !session.candidates.isEmpty && (!canRecognize || (store.isServerMode && session.state.isFailed)) {
                    Button("返回确认") { withAnimation(Motion.smooth) { session.phase = .review; session.state = .done } }
                        .buttonStyle(SoftButtonStyle(fullWidth: true))
                        .disabled(recording || session.voiceTask != nil)
                }
            }
            .padding(16)
            .readableWidth(640)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Tone.paper)
    }

    private var recognitionActionTitle: String {
        if session.interruptedStep != nil { return L("重新识别") }
        return session.state.isFailed ? L("再试一次") : L("开始识别")
    }

    private var serverMissingNote: String {
        var missing: [String] = []
        var available: [String] = []
        if allowsText { available.append(L("文字")) } else { missing.append(L("文字")) }
        if allowsSpeech { available.append(L("语音")) } else { missing.append(L("语音")) }
        if allowsPhotos { available.append(L("拍照识别")) } else { missing.append(L("拍照识别")) }
        return L("服务器还没开\(missing.joined(separator: L("和")))，现在只能用\(available.joined(separator: listSep))。")
    }

    private var textInput: some View {
        @Bindable var session = store.intake
        return VStack(alignment: .leading, spacing: 10) {
            Text(allowsSpeech ? L("写一写或说一说") : L("买了什么，随便写")).font(.headline)
            TextField(store.isServerMode ? L("比如：鸡蛋30个、牛奶2盒、西兰花1颗，还有一提抽纸") : DemoIntakeSample.text.input,
                      text: $session.text, axis: .vertical)
                .lineLimit(3...8)
                .focused($writing)
                .accessibilityIdentifier("intake-text")
                .padding(12)
                .background(Tone.wash, in: RoundedRectangle(cornerRadius: 12))
            HStack {
                if allowsSpeech { voiceControl }
                Spacer()
                if !store.isServerMode {
                    Button("填入示例") { session.text = DemoIntakeSample.text.input }
                        .buttonStyle(SmallPillButtonStyle(tone: Tone.inkSoft))
                }
            }
            if let error = session.voiceError, allowsSpeech {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Tone.expired)
            }
        }
    }

    private var voiceControl: some View {
        let active = store.isServerMode ? session.recorder.isRecording : recording
        return HStack(spacing: 8) {
            if session.transcribing {
                ProgressView().controlSize(.small)
                Text("正在转成文字…").font(.caption).foregroundStyle(Tone.inkSoft)
            } else {
                Button {
                    writing = false
                    if let client = store.server {
                        if active { store.stopIntakeVoice() } else { store.recordIntakeVoice(client) }
                    } else {
                        recording.toggle()
                        if !recording { session.appendTranscript(DemoIntakeSample.voice.input) }
                    }
                } label: {
                    Image(systemName: active ? "stop.fill" : "mic.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .foregroundStyle(active ? Tone.expired : store.palette.accent)
                        .background(Tone.wash, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(session.voiceTask != nil && !active)
                .accessibilityLabel(active ? L("停止录音") : L("开始录音"))
                .accessibilityIdentifier("intake-mic")
                if active {
                    if store.isServerMode {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("正在听…还剩 \(session.recorder.remainingSeconds) 秒").font(.caption)
                            waveform(level: CGFloat(session.recorder.level))
                        }
                    } else if reduceMotion {
                        Text("正在听…").font(.caption)
                    } else {
                        TimelineView(.animation) { context in
                            waveform(level: 0.55 + 0.35 * sin(context.date.timeIntervalSinceReferenceDate * 16))
                        }
                        .accessibilityHidden(true)
                    }
                } else {
                    Text(store.isServerMode ? L("点一下，说出买了什么") : L("模拟语音"))
                        .font(.caption).foregroundStyle(Tone.inkSoft)
                }
            }
        }
    }

    private func waveform(level: CGFloat) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<9) { i in
                Capsule().fill(.tint)
                    .frame(width: 3, height: max(4, level * CGFloat([10, 20, 30, 16, 24][i % 5])))
            }
        }
        .frame(height: 30)
    }

    private var photoInput: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("小票或商品照片").font(.headline)
                Spacer()
                Text("\(session.photos.count)/\(IntakeSession.photoLimit)")
                    .font(.caption.monospacedDigit()).foregroundStyle(Tone.inkSoft)
            }
            if !session.photos.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(session.photos) { photo in
                            thumbnail(photo.image, size: 64)
                                .accessibilityLabel(photo.sample?.label ?? L("商品照片"))
                                .overlay(alignment: .topTrailing) {
                                    Button {
                                        session.removePhoto(photo.id)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, .black.opacity(0.72))
                                            .font(.system(size: 20))
                                            .frame(width: 32, height: 32)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(L("删除照片"))
                                }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            Button {
                writing = false
                showCapture = true
            } label: {
                Label("拍照或从相册选", systemImage: "camera")
            }
            .buttonStyle(SoftButtonStyle(fullWidth: true))
            .disabled(session.photos.count >= IntakeSession.photoLimit)
            if !store.isServerMode {
                FlowLayout(spacing: 6) {
                    ForEach(DemoIntakeSample.photoSamples, id: \.self) { sample in
                        sampleChip(sample)
                    }
                }
            }
        }
    }

    private func sampleChip(_ sample: DemoIntakeSample) -> some View {
        let existing = session.photos.first { $0.sample == sample }
        let selected = existing != nil
        return Button {
            writing = false
            if let existing {
                session.removePhoto(existing.id)
            } else if let image = sample.previewImage {
                session.addPhotos([IntakePhoto(image: image, sample: sample)])
            }
        } label: {
            HStack(spacing: 6) {
                DemoIntakePhoto(sample: sample)
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .accessibilityHidden(true)
                Text(sample.label).font(.caption).foregroundStyle(Tone.ink)
                if selected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
                }
            }
            .padding(4)
            .padding(.trailing, 5)
            .background(selected ? store.palette.accent.opacity(0.13) : Tone.wash, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("intake-sample-\(sample)")
        .disabled(!selected && session.photos.count >= IntakeSession.photoLimit)
    }

    private func thumbnail(_ image: UIImage, size: CGFloat) -> some View {
        Image(uiImage: image).resizable().scaledToFill()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 9))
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
            Text("AI 正在识别").font(.title(.title3)).foregroundStyle(Tone.ink)
            Text(parsingStageTitle).font(.subheadline).foregroundStyle(Tone.inkSoft)
                .contentTransition(.opacity)
                .animation(Motion.snappy, value: session.stage)
            Text("可以先去干别的，识别会在后台接着跑，好了会提醒你。").font(.footnote).foregroundStyle(Tone.inkFaint)
                .multilineTextAlignment(.center)
            VStack(spacing: Space.xs) {
                Button { dismiss() } label: { Label("收起，好了叫我", systemImage: "arrow.down.right.and.arrow.up.left") }
                    .buttonStyle(SoftButtonStyle(fullWidth: true))
                Button("取消识别") { store.cancelIntakeParse() }
                    .font(.subheadline).foregroundStyle(Tone.inkSoft)
                    .disabled(session.isCancelling)
            }
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Tone.paper)
    }

    private var parsingStageTitle: String {
        if session.isCancelling { return L("正在取消识别…") }
        return session.stage.isEmpty ? L("准备中…") : "\(session.stage)…"
    }

    // MARK: Review

    private var reviewView: some View {
        @Bindable var session = store.intake
        return List {
            Section {
                Button("继续添加", action: continueAdding)
                    .disabled(confirming)
                    .accessibilityIdentifier("intake-continue")
            }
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
                    .disabled(confirming)
            } footer: {
                Text("关掉也没关系，首页会留一个「查看」入口，回来再确认。")
            }
        }
        .paperBackground()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button(action: confirm) {
                Text("入库 \(includedCount) 项").frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("intake-confirm")
            .disabled(includedCount == 0 || confirming)
            .padding(.horizontal, Space.page)
            .padding(.vertical, Space.s)
            .readableWidth(640)
            .frame(maxWidth: .infinity)
            .background(Tone.paper)
        }
    }

    private func continueAdding() {
        withAnimation(Motion.smooth) { session.continueAdding() }
        store.persistIntake()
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
                Label(r, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Tone.warningText)
            }
            LabeledContent("名称") { TextField("名称", text: $candidate.name).multilineTextAlignment(.trailing) }
            LabeledContent("数量") {
                HStack {
                    QtyStepper(text: $candidate.qty, unit: "", context: .stock, title: L("数量"))
                    TextField("单位", text: $candidate.unit).frame(width: 52).multilineTextAlignment(.center)
                        .padding(.vertical, 4).background(Tone.wash, in: Capsule())
                }
            }
            if let mismatch = candidate.restockUnitMismatch {
                Label(mismatch, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(Tone.warningText)
                    .accessibilityIdentifier("intake-restock-unit-mismatch")
            }
            Picker("分类", selection: $candidate.subcategoryID) {
                Text("未分类").tag(UUID?.none)
                ForEach(store.categories) { g in
                    Section(g.name) { ForEach(g.subs) { s in Text(s.name).tag(Optional(s.id)) } }
                }
            }
            Picker("保质期至", selection: $candidate.expiryDays) {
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
