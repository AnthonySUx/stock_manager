import SwiftUI

// 连服务器时的 AI 入库：识别走 /api/intake/parse-jobs，确认走 /api/intake/confirm。
// 页面和任务状态沿用 IntakeSession（不绑页面，切走也接着跑），只是把本地模拟换成真接口。
//
// 识别结果是一串「增量操作」（add / update / delete / clarify），作用在草稿上。
// 草稿每项按后端原样 JSON 存着（IntakeDraftBook），App 只把要给人看、给人改的字段拿出来做成 AICandidate；
// 确认时再把人改过的字段和原样字段（小票原文、店名、匹配到的待买项…）一起送回去。

/// 草稿：后端候选项的原样 JSON，按出现顺序
struct IntakeDraftBook: Codable {
    private(set) var items: [API.IntakeCandidateJSON] = []
    /// AI 要人确认的问题，按候选项
    private(set) var questions: [String: String] = [:]
    private(set) var unparsed: [String] = []

    mutating func apply(_ response: API.IntakeParseResponse) {
        for op in response.operations {
            switch op {
            case .add(let c):
                guard let id = c["temporary_id"]?.string else { continue }
                if let i = items.firstIndex(where: { $0["temporary_id"]?.string == id }) { items[i] = c } else { items.append(c) }
            case .update(let id, let changes):
                guard let i = items.firstIndex(where: { $0["temporary_id"]?.string == id }) else { continue }
                for (k, v) in changes { items[i][k] = v }
            case .delete(let id):
                items.removeAll { $0["temporary_id"]?.string == id }
                questions[id] = nil
            case .clarify(let ids, let question):
                for id in ids { questions[id] = question }
            case .unknown:
                continue
            }
        }
        for fragment in response.unparsed_fragments where !fragment.trimmingCharacters(in: .whitespaces).isEmpty {
            if !unparsed.contains(fragment) { unparsed.append(fragment) }
        }
    }

    mutating func carryReviewEdits(_ candidates: [AICandidate], from original: IntakeDraftBook) {
        for candidate in candidates where candidate.hasReviewEdits {
            guard let id = candidate.temporaryID, let previous = original.item(id) else { continue }
            let index = items.firstIndex { $0["temporary_id"]?.string == id }
            var item = index.map { items[$0] } ?? previous
            if candidate.edited.contains(.name) { item["name"] = .string(candidate.name) }
            if candidate.edited.contains(.quantity) {
                item["quantity_value"] = parseNumber(candidate.qty).flatMap { $0.isFinite && $0 > 0 ? .number($0) : nil } ?? .null
            }
            if candidate.edited.contains(.unit) { item["quantity_unit"] = .string(candidate.unit) }
            if candidate.edited.contains(.category) {
                item["category_id"] = candidate.subcategoryID.flatMap { RemoteID.backendID($0, as: .category) }.map { .number(Double($0)) } ?? .null
            }
            if candidate.edited.contains(.expiration) {
                item["unopened_expiration_date"] = .string(candidate.expiryDays.map { APIDate.formatter.string(from: .day($0)) } ?? "infinite")
                item["suggested_unopened_expiration_date"] = .null
                item["expiration_source"] = .string(candidate.expiryDays == nil ? "none" : "stated")
            }
            // Parse operations cannot discard a row someone has already edited or deselected.
            if let index {
                items[index] = item
            } else {
                items.insert(item, at: min(original.items.firstIndex { $0["temporary_id"]?.string == id } ?? items.count, items.count))
            }
        }
    }

    func item(_ temporaryID: String) -> API.IntakeCandidateJSON? {
        items.first { $0["temporary_id"]?.string == temporaryID }
    }
}

extension AICandidate {
    /// 后端候选项 → 页面上可改的一行
    init(server c: API.IntakeCandidateJSON, question: String?, categoryExists: (UUID) -> Bool, today: Date = .now) {
        let name = (c["name"]?.string ?? c["raw_name"]?.string ?? "").trimmingCharacters(in: .whitespaces)
        let qty = c["quantity_value"]?.number
        let unit = c["quantity_unit"]?.string ?? ""
        let sub = c["category_id"]?.int.map { RemoteID.uuid(.category, $0) }.flatMap { categoryExists($0) ? $0 : nil }
        let dateText = c["unopened_expiration_date"]?.string ?? c["suggested_unopened_expiration_date"]?.string
        let days = APIDate.date(dateText).map {
            Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: today), to: Calendar.current.startOfDay(for: $0)).day ?? 0
        }

        var review: String? = question
        if review == nil {
            if name.isEmpty { review = L("没认出名称，请补上") }
            else if qty == nil { review = L("没认出数量，请补上") }
            else if unit.isEmpty { review = L("没认出单位，请补上") }
            else if sub == nil { review = L("选一个分类") }
            else if let conf = c["confidence"]?.number, conf < 0.6 { review = L("AI 不太确定，核对一下") }
        }
        self.init(name: name, qty: qty.map(editableQuantity) ?? "", unit: unit, subcategoryID: sub, expiryDays: days, needsReview: review)
        temporaryID = c["temporary_id"]?.string
        matchedRestockID = c["matched_restock_id"]?.int
        if let action = c["restock_action"]?.string, action != "none" { restockAction = action } else { restockAction = nil }
        // 后端没给日期 = 不会过期的东西（纸巾、洗洁精）：保持「不填」
    }
}

extension AppStore {

    var serverAIText: Bool { serverAI?.text ?? false }
    var serverAIVision: Bool { serverAI?.vision ?? false }
    var serverAISpeech: Bool { serverAI?.asr ?? false }

    private var intakeContext: API.IntakeContext {
        API.IntakeContext(timezone: TimezoneCity.iana[timezoneCity], purchase_date: APIDate.formatter.string(from: .now))
    }

    // MARK: 识别

    func startServerIntakeParse(_ client: APIClient) {
        let s = intake
        var steps: [IntakeParseStep] = []
        if serverAIText, !s.trimmedText.isEmpty { steps.append(.text) }
        if serverAIVision, !s.photos.isEmpty { steps.append(.photos) }
        guard !steps.isEmpty else { return }
        if let interruptedStep = s.interruptedStep, !steps.contains(interruptedStep) { return }
        do {
            try s.preparePhotos()
        } catch ImagePreparation.Failure.tooLarge {
            intakeFailed(L("有张照片太大，换一张试试"))
            return
        } catch {
            intakeFailed(L("有张照片读不出来，换一张试试"))
            return
        }

        s.round = s.interruptedRound ?? IntakeParseRound(steps: steps)
        s.interruptedRound = nil
        withAnimation(Motion.smooth) {
            s.phase = .parsing
            s.state = .running
            s.updatedAt = .now
            s.updateStepProgress()
        }
        persistIntake(client: client)
        intakeNotifier?.requestPermissionIfNeeded()
        resumeServerIntake(client)
    }

    func resumeServerIntake(_ client: APIClient) {
        let s = intake
        guard s.state.isRunning, s.round != nil, s.task == nil, !s.isCancelling else { return }
        guard intakeInForeground else {
            startIntakeDownload(s, client: client)
            return
        }
        let endBG = withBackgroundTime("ai-intake")
        s.task = Task { @MainActor [weak self] in
            defer {
                s.task = nil
                s.isCancelling = false
                endBG()
            }
            guard let self else { return }
            await self.runIntakeRound(session: s, client: client)
        }
    }

    @MainActor
    private func runIntakeRound(session: IntakeSession, client: APIClient) async {
        do {
            while let round = session.round {
                try Task.checkCancellation()
                guard intakeInForeground else {
                    startIntakeDownload(session, client: client)
                    return
                }

                let id: UUID
                if let active = session.activeJobID {
                    id = active
                } else {
                    let step = round.steps[round.nextIndex]
                    let images = session.photos.compactMap(\.preparedJPEG)
                    if step == .photos && images.isEmpty {
                        session.round = nil
                        finishServerIntake(session)
                        persistIntake(client: client)
                        return
                    }
                    var submissionDraft = session.draft
                    submissionDraft.carryReviewEdits(session.candidates, from: session.draft)
                    let draft = submissionDraft.items
                    let text = session.trimmedText
                    let context = intakeContext
                    // 取消时仍保留 POST，收到任务 ID 后才能删除服务器任务。
                    let submission = Task {
                        switch step {
                        case .text: try await client.submitIntakeJob(text: text, draft: draft, context: context)
                        case .photos: try await client.submitIntakeJob(images: images, draft: draft, context: context)
                        }
                    }
                    let accepted = try await submission.value
                    id = accepted.job_id
                    session.jobs.append(.init(id: id, roundID: round.id, stepNumber: round.nextIndex + 1))
                    session.activeJobID = id
                    try Task.checkCancellation()
                    if intake === session, usesServer(client) { persistIntake(client: client) }
                    guard intakeInForeground else {
                        startIntakeDownload(session, client: client)
                        return
                    }
                }

                let probe = session.needsRecoveryProbe
                let poll = Task {
                    if probe {
                        do {
                            let detail = try await client.intakeJob(id)
                            if !detail.summary.status.isActive { return detail }
                        } catch where Self.isRetryableIntakeWait(error) {
                            // 短暂断网时交给现有的长轮询退避。
                        }
                    }
                    return try await Self.waitForIntakeJob(id, client: client)
                }
                session.pollTask = poll
                do {
                    let detail = try await poll.value
                    try Task.checkCancellation()
                    session.needsRecoveryProbe = false
                    applyIntakeDetail(detail, jobID: id, session: session, client: client)
                } catch is CancellationError where !Task.isCancelled {
                    // 切到后台时，把同一个任务交给下载。如果已经回前台就继续等。
                }
                session.pollTask = nil
            }
        } catch {
            session.pollTask = nil
            if Task.isCancelled || error is CancellationError {
                if session.isCancelling {
                    await Task { await finishIntakeCancellation(session, client: client) }.value
                }
                return
            }
            guard intake === session, usesServer(client) else { return }
            finishIntakeWaitError(error, session: session, client: client)
        }
    }

    func stopServerIntake(_ session: IntakeSession) {
        guard let client = server, !session.isCancelling else { return }
        session.isCancelling = true
        if let id = session.activeJobID { intakeDownloads?.cancel(jobID: id) }
        session.pollTask?.cancel()
        if let task = session.task {
            task.cancel()
        } else {
            // 后台下载等待时可能没有前台任务，由独立任务完成取消。
            session.task = Task { @MainActor in
                defer { session.task = nil }
                await finishIntakeCancellation(session, client: client)
            }
        }
    }

    @MainActor
    private func finishIntakeCancellation(_ session: IntakeSession, client: APIClient) async {
        if let id = session.activeJobID { await deleteIntakeJob(id, client: client) }
        session.activeJobID = nil
        session.round = nil
        session.needsRecoveryProbe = false
        session.isCancelling = false
        guard intake === session, usesServer(client) else { return }
        resetIntakeAfterCancellation()
        persistIntake(client: client)
    }

    private func applyIntakeDetail(_ detail: API.JobDetail, jobID: UUID, session: IntakeSession, client: APIClient) {
        // 前台查询和后台下载共用此入口。只有当前步骤的任务 ID 能消费结果。
        guard intake === session, session.activeJobID == jobID, detail.summary.id == jobID,
              !session.isCancelling, var round = session.round else { return }
        if detail.summary.status.isActive {
            if !intakeInForeground { startIntakeDownload(session, client: client) }
            return
        }
        session.activeJobID = nil
        session.needsRecoveryProbe = false
        intakeDownloads?.cancel(jobID: jobID)
        session.round = nil

        switch detail.summary.status {
        case .failed:
            if detail.summary.error_code == "job_interrupted" { session.interruptedRound = round }
            intakeFailed(detail.summary.intakeFailureText)
        case .cancelled:
            resetIntakeAfterCancellation()
            persistIntake(client: client)
            return
        case .succeeded:
            guard let result = detail.result else {
                intakeFailed(APIError.invalidResponse.localizedDescription)
                break
            }
            let original = session.draft
            var book = original
            let previous = session.candidates
            book.carryReviewEdits(previous, from: original)
            book.apply(result)
            book.carryReviewEdits(previous, from: original)
            let candidates = intakeCandidates(from: book, preserving: previous)
            let step = round.steps[round.nextIndex]
            round.nextIndex += 1
            if candidates.isEmpty, round.nextIndex == round.steps.count {
                intakeFailed(emptyIntakeMessage(for: book))
                break
            }
            session.draft = book
            session.candidates = candidates
            session.consume(step)
            session.updatedAt = .now
            if round.nextIndex == round.steps.count {
                finishServerIntake(session)
            } else {
                session.round = round
                session.updateStepProgress()
            }
        case .queued, .running:
            return
        }
        persistIntake(client: client)
        notifyIntakeInBackground(session)
    }

    private func finishIntakeWaitError(_ error: Error, session: IntakeSession, client: APIClient) {
        if let id = session.activeJobID { intakeDownloads?.cancel(jobID: id) }
        if case APIError.server(status: 404, code: _, message: _) = error, session.activeJobID != nil {
            session.interruptedRound = session.round
            intakeFailed(L("识别结果已过期，请重新识别"))
        } else {
            intakeFailed(error.localizedDescription)
        }
        session.activeJobID = nil
        session.round = nil
        session.needsRecoveryProbe = false
        persistIntake(client: client)
        notifyIntakeInBackground(session)
    }

    // MARK: 后台下载与进度恢复

    func persistIntake(client: APIClient? = nil) {
        guard let persistence = intakePersistence, let client = client ?? server, !intake.didConfirm else { return }
        guard intake.isUnfinished else {
            if didRestoreIntake { persistence.clear() }
            return
        }
        do {
            try intake.preparePhotos()
            try persistence.save(intake, server: client.intakeStorageURL)
        } catch {
            // 保留上一次完整的快照。当前的识别仍可在前台继续。
        }
    }

    func clearSavedIntake(_ session: IntakeSession) {
        if let id = session.activeJobID { intakeDownloads?.cancel(jobID: id) }
        intakePersistence?.clear()
        intakeNotifier?.removeIntakeNotice(session.id)
        if pendingIntakeOpen == session.id { pendingIntakeOpen = nil }
    }

    func restoreSavedIntake(_ client: APIClient) {
        guard !didRestoreIntake, let persistence = intakePersistence else { return }
        didRestoreIntake = true
        guard !intake.isUnfinished, let saved = persistence.load(server: client.intakeStorageURL) else { return }
        intake = saved
        openIntakeNotificationIfReady()
    }

    func updateIntakeForeground(_ foreground: Bool) {
        intakeInForeground = foreground
        guard let client = server else { return }
        if foreground {
            if let id = intake.activeJobID { intakeDownloads?.cancel(jobID: id) }
            resumeServerIntake(client)
        } else {
            persistIntake(client: client)
            startIntakeDownload(intake, client: client)
            intake.pollTask?.cancel()
        }
    }

    private func startIntakeDownload(_ session: IntakeSession, client: APIClient) {
        guard !session.isCancelling, let id = session.activeJobID,
              let request = try? client.intakeResultDownload(id) else { return }
        intakeDownloads?.start(request, jobID: id)
    }

    func receiveIntakeDownload(_ jobID: UUID, data: Data, response: URLResponse, client: APIClient) {
        restoreSavedIntake(client)
        let s = intake
        guard s.activeJobID == jobID, !s.isCancelling else { return }
        do {
            let detail = try client.decodeIntakeResult(data, response: response)
            applyIntakeDetail(detail, jobID: jobID, session: s, client: client)
            if intakeInForeground, !detail.summary.status.isActive {
                s.pollTask?.cancel()
                if let connected = server { resumeServerIntake(connected) }
            }
        } catch where Self.isRetryableIntakeWait(error) {
            if !intakeInForeground { startIntakeDownload(s, client: client) }
        } catch {
            finishIntakeWaitError(error, session: s, client: client)
            s.pollTask?.cancel()
        }
    }

    private func notifyIntakeInBackground(_ session: IntakeSession) {
        guard !intakeInForeground else { return }
        let body: String
        switch session.state {
        case .done: body = L("识别完成，打开 App 确认入库。")
        case .failed: body = L("识别未完成，打开 App 查看详情。")
        case .running: body = L("打开 App 继续识别剩余内容。")
        case .idle: return
        }
        intakeNotifier?.sendIntakeNotice(session.id, body: body)
    }

    func openIntakeNotificationIfReady() {
        guard let id = pendingIntakeOpen, id == intake.id, phase == .main else { return }
        pendingIntakeOpen = nil
        selectedTab = .home
        sheet = .aiIntake
    }

    private static func waitForIntakeJob(_ id: UUID, client: APIClient) async throws -> API.JobDetail {
        let clock = ContinuousClock()
        var retryDelay = 1
        while true {
            try Task.checkCancellation()
            let nextPoll = clock.now + .seconds(1)
            do {
                let detail = try await client.intakeJob(id, wait: 25)
                if !detail.summary.status.isActive { return detail }
                retryDelay = 1
            } catch where Self.isRetryableIntakeWait(error) {
                try await Task.sleep(for: .seconds(retryDelay))
                retryDelay = min(15, retryDelay * 2)
                continue
            }
            // The server normally holds the request for 25 seconds while the job is active.
            try await clock.sleep(until: nextPoll)
        }
    }

    private static func isRetryableIntakeWait(_ error: Error) -> Bool {
        if error is URLError { return true }
        switch error as? APIError {
        case .offline: return true
        case .server(let status, _, _): return status == 429 || (500...599).contains(status)
        default: return false
        }
    }

    private func intakeCandidates(from book: IntakeDraftBook, preserving previous: [AICandidate]) -> [AICandidate] {
        book.items.map { item in
            let id = item["temporary_id"]?.string
            var candidate = AICandidate(server: item, question: id.flatMap { book.questions[$0] },
                                        categoryExists: { self.categories.isEmpty || self.sub($0) != nil })
            if let old = previous.first(where: { $0.temporaryID == id }) {
                candidate.keepReviewEdits(from: old)
            }
            return candidate
        }
    }

    private func finishServerIntake(_ s: IntakeSession) {
        let candidates = s.candidates
        guard !candidates.isEmpty else {
            intakeFailed(emptyIntakeMessage(for: s.draft))
            return
        }
        withAnimation(Motion.smooth) {
            s.finishParsing(candidates, consumedText: false, consumedPhotos: false)
        }
        if !intakeVisible || UIApplication.shared.applicationState != .active {
            notifyTask(L("AI 识别好了：\(candidates.count) 项等你确认"),
                       action: ToastAction(label: L("查看")) { [weak self, weak s] in
                           guard let self, let s, self.intake === s, s.phase == .review else { return }
                           self.sheet = .aiIntake
                       })
        }
    }

    private func emptyIntakeMessage(for draft: IntakeDraftBook) -> String {
        guard !draft.unparsed.isEmpty else { return L("没认出要入库的东西") }
        return L("没认出要入库的东西（没看懂：\(draft.unparsed.prefix(3).joined(separator: listSep))）")
    }

    func intakeFailed(_ why: String) {
        let s = intake
        withAnimation(Motion.smooth) {
            s.state = .failed(why)
            s.phase = .input
        }
        s.updatedAt = .now
        notifyTask(L("AI 识别失败：\(why)"), symbol: "exclamationmark.triangle.fill", error: true,
                   action: ToastAction(label: s.interruptedRound == nil ? L("重试") : L("重新识别")) { [weak self, weak s] in
                       guard let self, let s, self.intake === s, s.state.isFailed else { return }
                       self.startIntakeParse()
                   })
    }

    // MARK: Historical jobs

    var historicalIntakeJobs: [API.JobSummary] {
        guard isServerMode else { return [] }
        let currentIDs = Set(intake.jobs.map(\.id))
        return intakeJobs.filter { !currentIDs.contains($0.id) }
    }

    @MainActor
    func refreshIntakeJobs() async {
        guard let client = server else { return }
        let revision = UUID()
        intakeJobsRevision = revision
        guard let jobs = try? await client.listAIJobs(), !Task.isCancelled,
              intakeJobsRevision == revision, usesServer(client) else { return }
        intakeJobs = jobs.filter { $0.kind == "intake_parse" }
    }

    @MainActor
    func removeHistoricalIntakeJob(_ job: API.JobSummary) async {
        guard let client = server, historicalIntakeJobs.contains(where: { $0.id == job.id }) else { return }
        await deleteIntakeJob(job.id, client: client)
    }

    @MainActor
    private func deleteIntakeJob(_ id: UUID, client: APIClient) async {
        guard usesServer(client), intakeJobDeletions.insert(id).inserted else { return }
        defer { intakeJobDeletions.remove(id) }
        do {
            try await client.deleteAIJob(id)
        } catch APIError.server(status: 404, code: _, message: _) {
            // The job may have expired or already been deleted on another device.
        } catch {
            guard usesServer(client) else { return }
            notifyTask(error.localizedDescription, symbol: "exclamationmark.triangle.fill", error: true,
                       action: ToastAction(label: L("重试")) { [weak self] in
                           Task { await self?.deleteIntakeJob(id, client: client) }
                       })
            return
        }
        guard usesServer(client) else { return }
        // Invalidate an older list response so it cannot restore a deleted row.
        intakeJobsRevision = UUID()
        intakeJobs.removeAll { $0.id == id }
        await refreshIntakeJobs()
    }

    // MARK: 语音：录完就转文字，转好的话显示出来，再按「开始识别」

    @MainActor
    func recordIntakeVoice(_ client: APIClient) {
        let s = intake
        guard s.voiceTask == nil else { return }
        s.voiceError = nil
        s.voiceTask = Task { @MainActor in
            defer { s.voiceTask = nil }
            do {
                let url = try await s.recorder.record()
                defer { try? FileManager.default.removeItem(at: url) }
                s.transcribing = true
                defer { s.transcribing = false }
                let wav = try Data(contentsOf: url)
                let result = try await client.transcribe(wav: wav, feature: "stock_intake")
                let text = result.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                try Task.checkCancellation()
                if text.isEmpty { s.voiceError = L("没听清，再说一次") }
                else { s.appendTranscript(text) }
            } catch is CancellationError {
                return
            } catch {
                s.voiceError = error.localizedDescription
            }
        }
    }

    @MainActor
    func stopIntakeVoice() { intake.recorder.stop() }

    // MARK: 确认

    /// 一次 /intake/confirm 建好所有新库存（匹配到的待买项一起勾掉）；选了「合并到已有库存」的走普通修改。
    @MainActor
    func confirmServerIntake(_ chosen: [AICandidate], client: APIClient) async -> Bool {
        let session = intake
        let book = session.draft
        let merges = chosen.filter { c in c.merge && c.matchedRestockID == nil && existingItem(named: c.name, unit: c.unit) != nil }
        let creates = chosen.filter { c in !merges.contains { $0.id == c.id } }

        if let bad = creates.first(where: { $0.subcategoryID.flatMap { RemoteID.backendID($0, as: .category) } == nil }) {
            banner = NetworkBanner(message: L("「\(bad.name)」还没选分类，服务器需要分类才能入库"), retry: nil)
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return false
        }

        if !merges.isEmpty {
            let ok = commit("合并库存", toast: nil) {
                for c in merges {
                    guard let existing = self.existingItem(named: c.name, unit: c.unit) else { continue }
                    self.mergeInto(existing.id, qty: parseNumber(c.qty) ?? 1, expiry: c.expiryDays.map { Date.day($0) })
                }
            }
            guard ok else { return false }
        }

        if !creates.isEmpty {
            let items = creates.enumerated().map { i, c in
                Self.confirmItem(c, original: c.temporaryID.flatMap { book.item($0) }, fallbackID: String(format: "cand_%08x", i))
            }
            let defaults = API.IntakeConfirmDefaults(owner_member_id: RemoteID.backendID(meID, as: .member),
                                                     location: lastLocation.isEmpty ? "未指定" : lastLocation)
            do {
                await waitForPendingWrites()
                guard usesServer(client), intake === session else { return false }
                let body = API.IntakeConfirmRequest(defaults: defaults, items: items)
                let writer = try session.confirmWrite.client(for: body, form: session.confirmationID, using: client)
                do {
                    _ = try await writer.confirmIntake(body)
                } catch APIError.server(409, "request_already_applied", _) {
                    // 已写入但没有响应，下面刷新后按成功收尾。
                }
                session.confirmWrite = FormWriteIdentity()
                guard usesServer(client), intake === session else { return false }
            } catch is CancellationError {
                return false
            } catch {
                guard usesServer(client), intake === session else { return false }
                if let mismatch = error as? API.IntakeRestockUnitMismatch {
                    if creates.indices.contains(mismatch.index),
                       items[mismatch.index].temporary_id == mismatch.temporary_id,
                       let row = session.candidates.firstIndex(where: { $0.id == creates[mismatch.index].id }) {
                        session.candidates[row].restockUnitMismatch = mismatch.reviewMessage
                    } else {
                        banner = NetworkBanner(message: mismatch.reviewMessage, retry: nil)
                    }
                } else {
                    banner = NetworkBanner(message: L("入库没成功：\(error.localizedDescription)"), retry: nil)
                }
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                return false
            }
        }

        if intake === session {
            session.didConfirm = true
            clearSavedIntake(session)
        }
        await refreshFromServer()
        showToast(L("已入库 \(chosen.count) 项"))
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        return true
    }

    /// 人改过的字段用页面上的值，其余（小票原文、店名、位置、备注、匹配的待买项）照后端草稿原样带回
    static func confirmItem(_ c: AICandidate, original o: API.IntakeCandidateJSON?, fallbackID: String) -> API.IntakeConfirmItem {
        let expiry: String = c.expiryDays.map { APIDate.formatter.string(from: Date.day($0)) } ?? "infinite"
        let location = o?["location"]?.string.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        return API.IntakeConfirmItem(
            temporary_id: c.temporaryID ?? fallbackID,
            name: c.name.trimmingCharacters(in: .whitespaces),
            category_id: c.subcategoryID.flatMap { RemoteID.backendID($0, as: .category) },
            quantity_value: parseNumber(c.qty) ?? 1,
            quantity_unit: c.unit.trimmingCharacters(in: .whitespaces).isEmpty ? "个" : c.unit,
            purchase_date: o?["purchase_date"]?.string,
            unopened_expiration_date: expiry,
            location: location,
            notes: o?["notes"]?.string,
            raw_name: o?["raw_name"]?.string,
            store_name: o?["store_name"]?.string,
            specificity: o?["specificity"]?.string,
            matched_restock_id: c.matchedRestockID,
            restock_action: c.matchedRestockID == nil ? nil : c.restockAction)
    }
}

extension API.JobSummary {
    var intakeFailureText: String {
        APIErrorText.text(code: error_code, status: 500, fallback: L("AI 识别没成功"))
    }
}

private extension APIClient {
    var intakeStorageURL: URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.user = nil
        components?.password = nil
        components?.query = nil
        components?.fragment = nil
        var url = components?.url ?? URL(fileURLWithPath: "/")
        // 同一台服务器上可能有几个账号、几个空间：没做完的识别只在同一个账号和空间里恢复（#208）
        if let accountID { url.appendPathComponent("account-\(accountID)") }
        if let spaceID { url.appendPathComponent("space-\(spaceID)") }
        return url
    }
}
