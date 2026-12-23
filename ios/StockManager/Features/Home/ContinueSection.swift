import SwiftUI

/// 首页「接着做」：没做完的事和正在跑的 AI 任务。
/// 动作文案：真没做完的（填到一半、任务还在跑、饭做到一半）=「继续」；已经做完等人看结果的 =「查看」；失败 =「重试」。
/// 看得出是什么事、点进去回到原来的进度；做完或明确放弃后，这一行自己消失。
struct ContinueSection: View {
    @Environment(AppStore.self) private var store
    @State private var showIntakeJobs = true
    @State private var failedJob: API.JobSummary?
    /// 放弃前问「食材用掉了吗」的那次做饭
    @State private var abandoning: CookSession?

    private struct Line: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let detail: String
        var tone: Color = Tone.accent
        var progress: Double? = nil
        let actionTitle: String
        let action: () -> Void
        var discard: (() -> Void)? = nil
    }

    private var lines: [Line] {
        var out: [Line] = []
        // 饭做到一半（中途暂停）
        for c in store.cookSessions {
            let rid = c.recipeIDs.indices.contains(c.dish) ? c.recipeIDs[c.dish] : c.recipeIDs.first
            let r = rid.flatMap { store.recipe($0) }
            // 重开 App 后步骤可能还没取到：这时照记下的步数写
            let stepText = r.map { L("\($0.name) 第\($0.steps.isEmpty ? c.step + 1 : min(c.step + 1, $0.steps.count))步") } ?? ""
            let progress = c.isMeal ? L(" · 好了\(c.doneCount)/\(c.portions.count)道") : ""
            out.append(Line(id: c.key, symbol: "flame", title: c.isMeal ? L("\(c.title)做到一半") : L("「\(c.title)」做到一半"),
                            detail: stepText + progress, tone: Tone.urgent,
                            actionTitle: L("继续"), action: { store.resumeCook(c) },
                            discard: { abandon(c) }))
        }
        let x = store.intake
        // AI 入库
        switch (x.phase, x.state) {
        case (.parsing, _):
            out.append(Line(id: "intake", symbol: "sparkles", title: L("AI 正在识别"),
                            detail: x.stage.isEmpty ? L("准备中") : x.stage, progress: x.progress,
                            actionTitle: L("继续"), action: { store.sheet = .aiIntake }))
        case (.review, _):
            out.append(Line(id: "intake", symbol: "checklist", title: L("AI 识别好了，等你确认"),
                            detail: L("\(x.candidates.filter(\.include).count) 项 · \(x.updatedAt.humanAgo)"),
                            actionTitle: L("查看"), action: { store.sheet = .aiIntake }, discard: { store.discardIntake() }))
        case (.input, .failed(let why)):
            out.append(Line(id: "intake", symbol: "exclamationmark.triangle", title: L("AI 识别没成功"),
                            detail: why, tone: Tone.expired,
                            actionTitle: x.interruptedStep == nil ? L("重试") : L("重新识别"),
                            action: { store.startIntakeParse() }, discard: { store.discardIntake() }))
        case (.input, _) where x.isUnfinished && !store.intakeVisible:
            out.append(Line(id: "intake", symbol: "sparkles", title: L("AI 入库填到一半"),
                            detail: x.updatedAt.humanAgo,
                            actionTitle: L("继续"), action: { store.sheet = .aiIntake }, discard: { store.discardIntake() }))
        default: break
        }
        // 加库存填到一半
        if let d = store.itemDraft {
            let name = d.draft.name.trimmingCharacters(in: .whitespaces)
            out.append(Line(id: "item", symbol: "square.and.pencil", title: L("加库存填到一半"),
                            detail: (name.isEmpty ? L("还没写名称") : "\(name) \(qtyText(d.draft.quantity, d.draft.unit))") + " · \(d.at.humanAgo)",
                            actionTitle: L("继续"), action: {
                                let draft = d.draft
                                store.itemDraft = nil
                                store.sheet = .addItem(draft)
                            }, discard: { store.itemDraft = nil }))
        }
        // AI 探索
        let e = store.explore
        if e.streaming || e.draftStreaming {
            out.append(Line(id: "explore", symbol: "wand.and.stars", title: e.draftStreaming ? L("AI 正在写菜谱草稿") : L("AI 正在想菜"),
                            detail: L("在后台写，好了会提醒你"), progress: nil,
                            actionTitle: L("继续"), action: { store.openExplore() }))
        } else if let draft = e.draft, !store.exploreVisible {
            out.append(Line(id: "explore", symbol: "doc.text", title: L("AI 菜谱草稿还没保存"),
                            detail: draft.name, actionTitle: L("查看"), action: { store.openExplore() },
                            discard: { store.discardExploreDraft() }))
        } else if e.unseen {
            out.append(Line(id: "explore", symbol: "wand.and.stars", title: L("AI 灵感写好了"),
                            detail: L("\(e.ideas.count) 个想法"), actionTitle: L("查看"), action: { store.openExplore() }))
        }
        return out
    }

    var body: some View {
        let list = lines
        let jobs = store.historicalIntakeJobs
        if !list.isEmpty || !jobs.isEmpty {
            VStack(alignment: .leading, spacing: Space.s) {
                Text("接着做").eyebrow()
                VStack(spacing: Space.xs) {
                    ForEach(list) { l in row(l).transition(.opacity.combined(with: .move(edge: .top))) }
                }
                .alert(abandonTitle, isPresented: Binding(get: { abandoning != nil }, set: { if !$0 { abandoning = nil } }),
                       presenting: abandoning) { s in
                    Button("没用，不扣") { withAnimation(Motion.snappy) { store.abandonCook(s.key) } }
                    Button("用掉了") { usedUp(s) }
                    Button("继续做", role: .cancel) { store.resumeCook(s) }
                }
                if !jobs.isEmpty {
                    DisclosureGroup("其他 AI 入库任务", isExpanded: $showIntakeJobs) {
                        VStack(spacing: Space.xs) {
                            ForEach(jobs) { historicalJobRow($0) }
                        }
                        .padding(.top, Space.xs)
                    }
                    .padding(Space.s)
                    .background(Tone.card, in: RoundedRectangle(cornerRadius: Radius.inner))
                }
            }
            .animation(Motion.snappy, value: list.map(\.id))
            .alert(item: $failedJob) { job in
                Alert(title: Text("AI 识别没成功"), message: Text(job.intakeFailureText))
            }
        }
    }

    /// 做好的菜已经扣过，没动手的没用食材：都不用问，直接结束
    private func abandon(_ s: CookSession) {
        if store.portionsToAskAbout(s.key).isEmpty { store.abandonCook(s.key) } else { abandoning = s }
    }

    private var abandonTitle: String {
        guard let s = abandoning else { return "" }
        var names: [String] = []
        for p in store.portionsToAskAbout(s.key) {
            if let n = store.recipe(p.recipeID)?.name, !names.contains(n) { names.append(n) }
        }
        return L("\(names.joined(separator: listSep))没做完，食材用掉了吗？")
    }

    private func usedUp(_ s: CookSession) {
        if store.abandonedLines(s.key).isEmpty {
            store.abandonCook(s.key)
            store.showToast(L("这些食材家里已经没有了，不用再扣"), symbol: "info.circle")
        } else {
            store.sheet = .cookLeftovers(s.key)
        }
    }

    private func historicalJobRow(_ job: API.JobSummary) -> some View {
        let time = job.finished_at ?? job.started_at ?? job.created_at
        return HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            VStack(alignment: .leading, spacing: 3) {
                if job.status == .failed {
                    Button(job.status.intakeLabel) { failedJob = job }
                        .foregroundStyle(Tone.expired)
                } else {
                    Text(job.status.intakeLabel).foregroundStyle(Tone.ink)
                }
                Text(time, format: .dateTime.month().day().hour().minute())
                    .font(.caption).foregroundStyle(Tone.inkSoft)
                if job.status == .succeeded {
                    Text("结果属于另一次入库会话，无法在这里打开。")
                        .font(.caption).foregroundStyle(Tone.inkSoft)
                }
            }
            .font(.subheadline)
            Spacer(minLength: 0)
            Button(job.status.isActive ? L("取消识别") : L("删除"), role: .destructive) {
                Task { await store.removeHistoricalIntakeJob(job) }
            }
            .font(.subheadline)
            .disabled(store.intakeJobDeletions.contains(job.id))
        }
    }

    private func row(_ l: Line) -> some View {
        HStack(spacing: Space.s) {
            ZStack {
                Circle().fill(l.tone.opacity(0.12))
                if let p = l.progress {
                    Circle().trim(from: 0, to: p).stroke(l.tone, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
                        .padding(1.5)
                }
                Image(systemName: l.symbol).font(.subheadline.weight(.semibold)).foregroundStyle(l.tone)
                    .symbolEffect(.pulse, options: .repeating, isActive: l.progress != nil || l.title.hasPrefix(L("AI 正在")))
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(l.title).font(.subheadline.weight(.semibold)).foregroundStyle(Tone.ink).lineLimit(1)
                Text(l.detail).font(.caption).foregroundStyle(Tone.inkSoft).lineLimit(1)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 0)
            if let discard = l.discard {
                Button { withAnimation(Motion.snappy) { discard() } } label: {
                    Text("放弃").font(.subheadline).foregroundStyle(Tone.inkSoft).padding(.horizontal, 6).frame(height: 36)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("放弃：\(l.title)")
            }
            Button(l.actionTitle, action: l.action)
                .buttonStyle(SmallPillButtonStyle())
                .accessibilityLabel("\(l.actionTitle)：\(l.title)")
        }
        .padding(.horizontal, Space.s).padding(.vertical, Space.s)
        .background(Tone.card, in: RoundedRectangle(cornerRadius: Radius.inner + 4, style: .continuous))
        .surface(radius: Radius.inner + 4)
    }
}

private extension API.JobStatus {
    var intakeLabel: String {
        switch self {
        case .queued: L("等待识别")
        case .running: L("AI 正在识别")
        case .succeeded: L("识别完成")
        case .failed: L("AI 识别没成功")
        case .cancelled: L("识别已取消")
        }
    }
}
