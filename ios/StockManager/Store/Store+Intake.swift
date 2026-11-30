import SwiftUI

// 连服务器时的 AI 入库：识别走 /api/intake/parse，确认走 /api/intake/confirm。
// 页面和任务状态沿用 IntakeSession（不绑页面，切走也接着跑），只是把本地模拟换成真接口。
//
// 识别结果是一串「增量操作」（add / update / delete / clarify），作用在草稿上。
// 草稿每项按后端原样 JSON 存着（IntakeDraftBook），App 只把要给人看、给人改的字段拿出来做成 AICandidate；
// 确认时再把人改过的字段和原样字段（小票原文、店名、匹配到的待买项…）一起送回去。

/// 草稿：后端候选项的原样 JSON，按出现顺序
struct IntakeDraftBook {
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
        unparsed += response.unparsed_fragments.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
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
        self.init(name: name, qty: qty.map(fmt) ?? "", unit: unit, subcategoryID: sub, expiryDays: days, needsReview: review)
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
        s.task?.cancel()
        let mode = s.mode
        let text = (mode == .voice ? s.transcript : s.text).trimmingCharacters(in: .whitespacesAndNewlines)
        let photos = s.photos
        withAnimation(Motion.smooth) {
            s.phase = .parsing
            s.state = .running
            s.progress = 0
            s.updatedAt = .now
        }
        let byPhoto = mode == .receipt || mode == .photo
        s.stage = byPhoto ? L("压缩照片") : L("读懂你写的内容")
        let endBG = withBackgroundTime("ai-intake")
        s.task = Task { @MainActor [weak self] in
            defer { endBG() }
            // 后端不报进度：进度条慢慢走到 90%，真结果回来再走满
            let ticker = Task { @MainActor in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    withAnimation(.linear(duration: 0.3)) { s.progress += (0.9 - s.progress) * (byPhoto ? 0.02 : 0.06) }
                }
            }
            defer { ticker.cancel() }
            do {
                var book = IntakeDraftBook()
                if byPhoto {
                    let prepared = try photos.map { try ImagePreparation.prepare($0).jpeg }
                    let batches = stride(from: 0, to: prepared.count, by: 8).map { Array(prepared[$0..<min($0 + 8, prepared.count)]) }
                    for (i, batch) in batches.enumerated() {
                        s.stage = batches.count > 1 ? L("识别第 \(i + 1)/\(batches.count) 批照片") : L("识别照片里的商品")
                        guard let ctx = self?.intakeContext else { return }
                        book.apply(try await client.parseIntake(images: batch, draft: book.items, context: ctx))
                    }
                } else {
                    s.stage = L("拆出名称、数量、单位")
                    guard let ctx = self?.intakeContext else { return }
                    book.apply(try await client.parseIntake(text: text, draft: [], context: ctx))
                }
                try Task.checkCancellation()
                guard let self else { return }
                let candidates = book.items.map { c in
                    AICandidate(server: c, question: c["temporary_id"]?.string.flatMap { book.questions[$0] },
                                categoryExists: { id in self.sub(id) != nil })
                }
                guard !candidates.isEmpty else {
                    let why = book.unparsed.isEmpty ? L("没认出要入库的东西") : L("没认出要入库的东西（没看懂：\(book.unparsed.prefix(3).joined(separator: listSep))）")
                    self.intakeFailed(why)
                    return
                }
                withAnimation(Motion.smooth) {
                    s.progress = 1
                    s.draft = book
                    s.candidates = candidates
                    s.phase = .review
                    s.state = .done
                }
                s.updatedAt = .now
                if !self.intakeVisible || UIApplication.shared.applicationState != .active {
                    self.notifyTask(L("AI 识别好了：\(candidates.count) 项等你确认"),
                                    action: ToastAction(label: L("查看")) { [weak self] in self?.sheet = .aiIntake })
                }
            } catch is CancellationError {
                return
            } catch ImagePreparation.Failure.tooLarge {
                self?.intakeFailed(L("有张照片太大，换一张试试"))
            } catch ImagePreparation.Failure.unreadable {
                self?.intakeFailed(L("有张照片读不出来，换一张试试"))
            } catch {
                self?.intakeFailed(error.localizedDescription)
            }
        }
    }

    private func intakeFailed(_ why: String) {
        let s = intake
        withAnimation(Motion.smooth) {
            s.state = .failed(why)
            s.phase = .input
        }
        s.updatedAt = .now
        notifyTask(L("AI 识别失败：\(why)"), symbol: "exclamationmark.triangle.fill", error: true,
                   action: ToastAction(label: L("重试")) { [weak self] in self?.startIntakeParse() })
    }

    // MARK: 语音：录完就转文字，转好的话显示出来，再按「开始识别」

    @MainActor
    func recordIntakeVoice(_ client: APIClient) {
        let s = intake
        guard !s.recorder.isRecording, !s.transcribing else { return }
        s.voiceError = nil
        s.transcript = ""
        s.voiceTask = Task { @MainActor in
            do {
                let url = try await s.recorder.record()
                defer { try? FileManager.default.removeItem(at: url) }
                s.transcribing = true
                defer { s.transcribing = false }
                let wav = try Data(contentsOf: url)
                let result = try await client.transcribe(wav: wav, feature: "stock_intake")
                let text = result.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                s.transcript = text
                if text.isEmpty { s.voiceError = L("没听清，再说一次") }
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
        let book = intake.draft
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
                _ = try await client.confirmIntake(.init(defaults: defaults, items: items))
            } catch is CancellationError {
                return false
            } catch {
                banner = NetworkBanner(message: L("入库没成功：\(error.localizedDescription)"), retry: nil)
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                return false
            }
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
