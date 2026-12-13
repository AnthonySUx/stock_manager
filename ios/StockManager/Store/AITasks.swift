import SwiftUI

// AI 任务不绑页面：状态放在 AppStore 里，任务由 AppStore 跑。
// 切到别的页、关掉弹窗、退到后台，任务都不取消；回来能看到 进行中 / 完成了 / 失败了，
// 完成或失败用消息提示通知（人不在那一页时）。
// 演示家庭里识别和生成都是本地模拟的。连服务器时走真接口：AI 入库见 Store+Intake.swift，AI 探索见 Store+Explore.swift。

enum AITaskState: Codable, Equatable {
    case idle, running, done, failed(String)
    var isRunning: Bool { self == .running }
}

/// AI 入库：输入 → 识别中 → 待确认
struct PendingNotice { let text: String; let symbol: String; let error: Bool; let action: ToastAction? }

struct IntakePhoto: Identifiable {
    let id: UUID
    let image: UIImage
    var sample: DemoIntakeSample?
    var preparedJPEG: Data?

    init(id: UUID = UUID(), image: UIImage, sample: DemoIntakeSample? = nil, preparedJPEG: Data? = nil) {
        self.id = id
        self.image = image
        self.sample = sample
        self.preparedJPEG = preparedJPEG
    }
}

enum IntakeParseStep: String, Codable {
    case text, photos

    var title: String {
        switch self {
        case .text: L("识别文字")
        case .photos: L("识别照片")
        }
    }
}

struct IntakeParseRound: Codable {
    var id = UUID()
    let steps: [IntakeParseStep]
    var nextIndex = 0

    var isValid: Bool {
        (steps == [.text] || steps == [.photos] || steps == [.text, .photos]) && steps.indices.contains(nextIndex)
    }
}

struct IntakeJobRecord: Codable {
    let id: UUID
    let roundID: UUID
    let stepNumber: Int
}

@Observable
final class IntakeSession {
    static let photoLimit = 8

    let id: UUID

    init(id: UUID = UUID()) { self.id = id }

    var text = ""
    private(set) var photos: [IntakePhoto] = []
    var phase: AIIntakeView.Phase = .input
    var state: AITaskState = .idle
    var progress = 0.0
    var stage = ""
    var candidates: [AICandidate] = []
    var updatedAt: Date = .now
    @ObservationIgnored var task: Task<Void, Never>?
    // 连服务器时
    var draft = IntakeDraftBook()
    var jobs: [IntakeJobRecord] = []
    var activeJobID: UUID?
    var round: IntakeParseRound?
    @ObservationIgnored var pollTask: Task<API.JobDetail, Error>?
    @ObservationIgnored var needsRecoveryProbe = false
    @ObservationIgnored var didConfirm = false
    @ObservationIgnored var confirmWrite = FormWriteIdentity()
    @ObservationIgnored let confirmationID = UUID()
    var interruptedRound: IntakeParseRound?
    var isCancelling = false

    func preparePhotos() throws {
        for index in photos.indices where photos[index].preparedJPEG == nil {
            photos[index].preparedJPEG = try ImagePreparation.prepare(photos[index].image).jpeg
        }
    }

    func updateStepProgress() {
        if let round {
            stage = round.steps[round.nextIndex].title
            progress = Double(round.nextIndex) / Double(round.steps.count)
        } else {
            progress = phase == .review ? 1 : 0
        }
    }

    var interruptedStep: IntakeParseStep? {
        interruptedRound.map { $0.steps[$0.nextIndex] }
    }

    func consume(_ step: IntakeParseStep) {
        switch step {
        case .text: text = ""
        case .photos: photos = []
        }
    }
    let recorder = MainActor.assumeIsolated { VoiceRecorder() }
    var transcribing = false
    var voiceError: String?
    var voiceTask: Task<Void, Never>?

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var hasInput: Bool { !trimmedText.isEmpty || !photos.isEmpty }
    var isUnfinished: Bool { phase != .input || state != .idle || hasInput || !candidates.isEmpty }

    func appendTranscript(_ transcript: String) {
        let addition = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !addition.isEmpty else { return }
        if trimmedText.isEmpty {
            text = addition
        } else {
            text += text.hasSuffix("\n") ? addition : "\n" + addition
        }
        updatedAt = .now
    }

    func addPhotos(_ additions: [IntakePhoto]) {
        photos.append(contentsOf: additions.prefix(max(0, Self.photoLimit - photos.count)))
        updatedAt = .now
    }

    func removePhoto(_ id: UUID) {
        photos.removeAll { $0.id == id }
        updatedAt = .now
    }

    func continueAdding() {
        interruptedRound = nil
        phase = .input
        state = .idle
        updatedAt = .now
    }

    func finishParsing(_ result: [AICandidate], consumedText: Bool, consumedPhotos: Bool) {
        if consumedText { text = "" }
        if consumedPhotos { photos = [] }
        voiceError = nil
        candidates = result
        phase = .review
        state = .done
        progress = 1
        updatedAt = .now
    }
}

/// AI 探索：流式生成灵感、展开成菜谱草稿
@Observable
final class ExploreSession {
    var idea = ""
    var selected: [String] = []
    var tasteText = ""
    var onlyMyTools = true

    var streamText = ""
    var ideas: [ExploreIdea] = []
    var ideaEnds: [Int] = []
    var streaming = false
    var stopped = false

    var draftText = ""
    var draft: Recipe?
    var draftStreaming = false
    var state: AITaskState = .idle
    /// 完成了但人还没回来看
    var unseen = false
    @ObservationIgnored var task: Task<Void, Never>?

    var tastes: [String] {
        tasteText.components(separatedBy: CharacterSet(charactersIn: "，,、 ;；")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

extension AppStore {

    // MARK: 完成/失败提示：人在前台直接提示；在后台就等回来再提示，免得错过

    func notifyTask(_ text: String, symbol: String = "sparkles", error: Bool = false, action: ToastAction?) {
        if UIApplication.shared.applicationState == .active {
            showToast(text, symbol: symbol, error: error, action: action)
        } else {
            pendingNotice = PendingNotice(text: text, symbol: symbol, error: error, action: action)
        }
    }

    func flushPendingNotice() {
        guard let n = pendingNotice else { return }
        pendingNotice = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.showToast(n.text, symbol: n.symbol, error: n.error, action: n.action)
        }
    }

    // MARK: 后台时间：退到后台时向系统要一点时间把任务跑完

    func withBackgroundTime(_ name: String) -> () -> Void {
        var id = UIBackgroundTaskIdentifier.invalid
        id = UIApplication.shared.beginBackgroundTask(withName: name) { UIApplication.shared.endBackgroundTask(id); id = .invalid }
        return { if id != .invalid { UIApplication.shared.endBackgroundTask(id); id = .invalid } }
    }

    // MARK: AI 入库

    func startIntakeParse(demoStepDuration: Duration = .milliseconds(120)) {
        guard intake.phase == .input, intake.hasInput, !intake.state.isRunning, intake.voiceTask == nil else { return }
        if let client = server {
            startServerIntakeParse(client)
            return
        }
        let s = intake
        let text = s.trimmedText
        let photos = s.photos
        let previous = s.candidates
        withAnimation(Motion.smooth) {
            s.phase = .parsing
            s.state = .running
            s.progress = 0
            s.updatedAt = .now
        }
        // 识别要一会儿：照片/小票比文字慢（真接口通常 30–60 秒）
        let steps = photos.isEmpty ? 24 : 120
        var stages: [String] = []
        if !text.isEmpty {
            stages += [L("读懂你写的内容"), L("拆出名称、数量、单位")]
        }
        if !photos.isEmpty {
            stages += [L("上传照片"), L("识别照片里的商品")]
        }
        stages += [L("对照家里的库存"), L("整理结果")]
        s.stage = stages[0]
        let endBG = withBackgroundTime("ai-intake")
        s.task = Task { @MainActor [weak self] in
            defer { endBG() }
            for i in 1...steps {
                try? await Task.sleep(for: demoStepDuration)
                if Task.isCancelled { return }
                withAnimation(.linear(duration: 0.12)) { s.progress = Double(i) / Double(steps) }
                s.stage = stages[min(stages.count - 1, (i - 1) * stages.count / steps)]
            }
            guard let self, !Task.isCancelled else { return }
            if self.simulateOffline {
                withAnimation(Motion.smooth) {
                    s.state = .failed(L("网络断了，识别没做完"))
                    s.phase = .input
                }
                s.updatedAt = .now
                self.notifyTask(L("AI 识别失败：网络断了"), symbol: "exclamationmark.triangle.fill", error: true,
                               action: ToastAction(label: L("重试")) { [weak self] in self?.startIntakeParse() })
                return
            }
            let result = AIParser.parseIntake(text: text, photos: photos, addingTo: previous, store: self)
            guard !result.isEmpty else {
                self.intakeFailed(L("没认出要入库的东西"))
                return
            }
            withAnimation(Motion.smooth) { s.finishParsing(result, consumedText: !text.isEmpty, consumedPhotos: !photos.isEmpty) }
            if !self.intakeVisible || UIApplication.shared.applicationState != .active {
                self.notifyTask(L("AI 识别好了：\(result.count) 项等你确认"),
                               action: ToastAction(label: L("查看")) { [weak self] in self?.sheet = .aiIntake })
            }
        }
    }

    func cancelIntakeParse() {
        if isServerMode {
            guard intake.state.isRunning, !intake.isCancelling else { return }
            stopServerIntake(intake)
            return
        }
        intake.task?.cancel()
        resetIntakeAfterCancellation()
    }

    func resetIntakeAfterCancellation() {
        withAnimation(Motion.smooth) {
            intake.phase = .input
            intake.state = .idle
            intake.progress = 0
        }
        intake.updatedAt = .now
    }

    /// 放弃整个 AI 入库（入口随之消失）
    func discardIntake() {
        let discarded = intake
        if isServerMode, discarded.state.isRunning {
            stopServerIntake(discarded)
        } else {
            discarded.pollTask?.cancel()
            discarded.task?.cancel()
        }
        discarded.voiceTask?.cancel()
        clearSavedIntake(discarded)
        intake = IntakeSession()
        if !discarded.jobs.isEmpty, isServerMode { Task { await refreshIntakeJobs() } }
    }

    // MARK: AI 探索

    func startExploreIdeas() {
        if let client = server {
            startServerExplore(client)
            return
        }
        let s = explore
        s.task?.cancel()
        s.stopped = false
        s.draft = nil; s.draftText = ""
        let tools = s.onlyMyTools && cookwareConfigured
        let made = IdeaEngine.ideas(idea: s.idea, ingredients: s.selected, tastes: s.tastes, store: self, onlyMyTools: tools)
        s.ideas = made
        var text = IdeaEngine.preface(ingredients: s.selected, tastes: s.tastes, tools: tools ? cookware.map(\.name) : [])
        var ends: [Int] = []
        for (i, it) in made.enumerated() {
            text += "\n\n\(i + 1). \(it.title)\n\(it.pitch)"
            ends.append(text.count)
        }
        s.ideaEnds = ends
        s.streamText = ""
        s.streaming = true
        s.state = .running
        s.unseen = false
        let full = Array(text)
        let endBG = withBackgroundTime("ai-explore")
        s.task = Task { @MainActor [weak self] in
            defer { endBG() }
            var i = 0
            while i < full.count {
                if Task.isCancelled { return }
                let n = min(full.count, i + 2)
                s.streamText += String(full[i..<n])
                i = n
                try? await Task.sleep(nanoseconds: 28_000_000)
            }
            s.streaming = false
            s.state = .done
            self?.exploreFinished(L("AI 灵感写好了"))
        }
    }

    func expandExploreIdea(_ i: ExploreIdea) {
        if let client = server {
            expandServerIdea(i, client: client)
            return
        }
        let s = explore
        s.task?.cancel()
        s.stopped = false
        let recipe = IdeaEngine.draft(from: i, store: self, tastes: s.tastes)
        let text = IdeaEngine.draftText(recipe)
        s.draft = nil
        s.draftText = ""
        s.draftStreaming = true
        s.state = .running
        s.unseen = false
        let full = Array(text)
        let endBG = withBackgroundTime("ai-explore-draft")
        s.task = Task { @MainActor [weak self] in
            defer { endBG() }
            var k = 0
            while k < full.count {
                if Task.isCancelled { return }
                let n = min(full.count, k + 3)
                s.draftText += String(full[k..<n])
                k = n
                try? await Task.sleep(nanoseconds: 22_000_000)
            }
            s.draft = recipe
            s.draftStreaming = false
            s.state = .done
            self?.exploreFinished(L("菜谱草稿写好了"))
        }
    }

    func stopExplore() {
        explore.task?.cancel()
        explore.streaming = false
        explore.draftStreaming = false
        explore.stopped = true
        explore.state = .idle
    }

    func exploreFinished(_ text: String) {
        let away = UIApplication.shared.applicationState != .active
        guard !exploreVisible || away else { return }
        explore.unseen = true
        notifyTask(text, action: ToastAction(label: L("查看")) { [weak self] in self?.openExplore() })
    }

    func openExplore() {
        sheet = nil
        selectedTab = .recipes
        recipeSegment = .explore
        recipesPath = []
        explore.unseen = false
    }

    func discardExploreDraft() {
        explore.draft = nil
        explore.draftText = ""
        explore.unseen = false
    }
}
