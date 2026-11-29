import SwiftUI

/// 首页「接着做」：没做完的事和正在跑的 AI 任务。
/// 动作文案：真没做完的（填到一半、任务还在跑、饭做到一半）=「继续」；已经做完等人看结果的 =「查看」；失败 =「重试」。
/// 看得出是什么事、点进去回到原来的进度；做完或明确放弃后，这一行自己消失。
struct ContinueSection: View {
    @Environment(AppStore.self) private var store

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
            let stepText = r.map { "\($0.name) 第\(min(c.step + 1, $0.steps.count))步" } ?? ""
            let progress = c.isMeal ? " · 好了\(c.done.count)/\(c.recipeIDs.count)道" : ""
            out.append(Line(id: c.key, symbol: "flame", title: c.isMeal ? "\(c.title)做到一半" : "「\(c.title)」做到一半",
                            detail: stepText + progress, tone: Tone.urgent,
                            actionTitle: "继续", action: { store.resumeCook(c) },
                            discard: { store.abandonCook(c.key) }))
        }
        let x = store.intake
        // AI 入库
        switch (x.phase, x.state) {
        case (.parsing, _):
            out.append(Line(id: "intake", symbol: "sparkles", title: "AI 正在识别",
                            detail: x.stage.isEmpty ? "准备中" : x.stage, progress: x.progress,
                            actionTitle: "继续", action: { store.sheet = .aiIntake }))
        case (.review, _):
            out.append(Line(id: "intake", symbol: "checklist", title: "AI 识别好了，等你确认",
                            detail: "\(x.candidates.filter(\.include).count) 项 · \(x.updatedAt.humanAgo)",
                            actionTitle: "查看", action: { store.sheet = .aiIntake }, discard: { store.discardIntake() }))
        case (.input, .failed(let why)):
            out.append(Line(id: "intake", symbol: "exclamationmark.triangle", title: "AI 识别没成功",
                            detail: why, tone: Tone.expired,
                            actionTitle: "重试", action: { store.startIntakeParse() }, discard: { store.discardIntake() }))
        case (.input, _) where x.hasInput && !store.intakeVisible:
            out.append(Line(id: "intake", symbol: "sparkles", title: "AI 入库填到一半",
                            detail: "\(x.mode.rawValue) · \(x.updatedAt.humanAgo)",
                            actionTitle: "继续", action: { store.sheet = .aiIntake }, discard: { store.discardIntake() }))
        default: break
        }
        // 加库存填到一半
        if let d = store.itemDraft {
            let name = d.draft.name.trimmingCharacters(in: .whitespaces)
            out.append(Line(id: "item", symbol: "square.and.pencil", title: "加库存填到一半",
                            detail: (name.isEmpty ? "还没写名称" : "\(name) \(d.draft.quantity)\(d.draft.unit)") + " · \(d.at.humanAgo)",
                            actionTitle: "继续", action: {
                                let draft = d.draft
                                store.itemDraft = nil
                                store.sheet = .addItem(draft)
                            }, discard: { store.itemDraft = nil }))
        }
        // AI 探索
        let e = store.explore
        if e.streaming || e.draftStreaming {
            out.append(Line(id: "explore", symbol: "wand.and.stars", title: e.draftStreaming ? "AI 正在写菜谱草稿" : "AI 正在想菜",
                            detail: "在后台写，好了会提醒你", progress: nil,
                            actionTitle: "继续", action: { store.openExplore() }))
        } else if let draft = e.draft, !store.exploreVisible {
            out.append(Line(id: "explore", symbol: "doc.text", title: "AI 菜谱草稿还没保存",
                            detail: draft.name, actionTitle: "查看", action: { store.openExplore() },
                            discard: { store.discardExploreDraft() }))
        } else if e.unseen {
            out.append(Line(id: "explore", symbol: "wand.and.stars", title: "AI 灵感写好了",
                            detail: "\(e.ideas.count) 个想法", actionTitle: "查看", action: { store.openExplore() }))
        }
        return out
    }

    var body: some View {
        let list = lines
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: Space.s) {
                Text("接着做").eyebrow()
                VStack(spacing: Space.xs) {
                    ForEach(list) { l in row(l).transition(.opacity.combined(with: .move(edge: .top))) }
                }
            }
            .animation(Motion.snappy, value: list.map(\.id))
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
                    .symbolEffect(.pulse, options: .repeating, isActive: l.progress != nil || l.title.hasPrefix("AI 正在"))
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
