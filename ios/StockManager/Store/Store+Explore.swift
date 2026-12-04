import SwiftUI

// 连服务器时的 AI 探索：灵感走 /recipes/explore/stream（一条一条到），
// 展开走 /recipes/explore/expand（返回不保存的菜谱草稿）。
// 页面和任务状态沿用 ExploreSession；演示家庭仍用本地示例（IdeaEngine）。

/// 连服务器时探索开头的两句话：等待时的「正在想…」和第一条灵感到了之后的引语。
/// 各部分按当前语言的句子分隔符拼接，避免英文、日文里出现中文逗号。
enum ExploreLead {
    static func server(selected: [String], tastes: [String]) -> (thinking: String, intro: String) {
        var parts: [String] = []
        if !selected.isEmpty { parts.append(L("用上 \(selected.joined(separator: listSep))")) }
        if !tastes.isEmpty { parts.append(L("口味偏 \(tastes.joined(separator: listSep))")) }
        guard !parts.isEmpty else {
            return (L("正在想今天可以做什么…"), L("给你几个今天可以试试的想法："))
        }
        let joined = parts.joined(separator: L("句子分隔符"))
        return (L("好的，\(joined)，正在想…"), L("好的，\(joined)，给你几个想法："))
    }
}

extension ExploreIdea {
    /// 后端灵感 → 页面上的一条
    init(server j: API.ExploreIdeaJSON, existingRecipe: UUID?) {
        func list(_ k: String) -> [String] {
            if case .array(let a)? = j[k] { return a.compactMap(\.string) }
            return []
        }
        let pitch = j["description"]?.string ?? j["reason"]?.string ?? ""
        let names = list("matched_ingredients") + list("missing_ingredients").filter { !list("matched_ingredients").contains($0) }
        self.init(title: j["title"]?.string ?? L("未命名"), pitch: pitch,
                  ingredients: names.map { ($0, nil, "") },
                  tools: [], minutes: j["estimated_time_minutes"]?.int ?? 0,
                  server: j, existingRecipe: existingRecipe, missing: list("missing_ingredients"))
    }
}

extension AppStore {

    func exploreRequest(_ s: ExploreSession) -> API.ExploreRequest {
        let idea = s.idea.trimmingCharacters(in: .whitespacesAndNewlines)
        if idea.isEmpty {
            // 只选了食材 / 口味：结构化请求，食材按库存 id 传
            let ids = s.selected.compactMap { name in
                items.first { $0.name == name && !isExpired($0) }.flatMap { RemoteID.backendID($0.id, as: .item) }
            }
            return .init(mode: "structured", structured: .init(inventory_item_ids: ids, flavors: s.tastes))
        }
        // 写了想法：后端只收一种输入，把食材和口味并进这段话
        var text = idea
        if !s.selected.isEmpty { text += L("\n想用上：") + s.selected.joined(separator: listSep) }
        if !s.tastes.isEmpty { text += L("\n口味：") + s.tastes.joined(separator: listSep) }
        return .init(mode: "natural_language", natural_language: text)
    }

    func startServerExplore(_ client: APIClient) {
        let s = explore
        s.task?.cancel()
        s.stopped = false
        s.draft = nil; s.draftText = ""
        s.ideas = []; s.ideaEnds = []
        // 第一条到了就把「正在想…」换成引语
        let (thinking, intro) = ExploreLead.server(selected: s.selected, tastes: s.tastes)
        s.streamText = thinking
        s.streaming = true
        s.state = .running
        s.unseen = false
        let request = exploreRequest(s)
        let endBG = withBackgroundTime("ai-explore")
        s.task = Task { @MainActor [weak self] in
            defer { endBG() }
            do {
                for try await event in client.exploreStream(request) {
                    guard let self else { return }
                    switch event {
                    case .idea(let j):
                        let existing = j["recipe_id"]?.int.map { RemoteID.uuid(.recipe, $0) }.flatMap { id in self.recipes.contains { $0.id == id } ? id : nil }
                        let idea = ExploreIdea(server: j, existingRecipe: existing)
                        if s.ideas.isEmpty { s.streamText = intro }
                        let line = "\n\n\(s.ideas.count + 1). \(idea.title)" + (idea.pitch.isEmpty ? "" : " —— \(idea.pitch)")
                        // 一条一条到：每条按字打出来，和以前的观感一致
                        let chars = Array(line)
                        var i = 0
                        while i < chars.count {
                            try Task.checkCancellation()
                            let n = min(chars.count, i + 3)
                            s.streamText += String(chars[i..<n])
                            i = n
                            try await Task.sleep(nanoseconds: 12_000_000)
                        }
                        s.ideas.append(idea)
                        s.ideaEnds.append(s.streamText.count)
                    case .done:
                        break
                    case .error(let code):
                        throw APIError.server(status: 502, code: code, message: "")
                    }
                }
                guard let self else { return }
                s.streaming = false
                if s.ideas.isEmpty {
                    s.state = .failed(L("没想出合适的菜"))
                    s.streamText = L("这次没想出合适的菜，换个说法或多选几样食材再试。")
                    return
                }
                s.state = .done
                self.exploreFinished(L("AI 灵感写好了"))
            } catch is CancellationError {
                return
            } catch {
                s.streaming = false
                s.state = .failed(error.localizedDescription)
                s.streamText += L("\n\n没能生成：\(error.localizedDescription)")
                self?.notifyTask(L("AI 灵感没生成：\(error.localizedDescription)"), symbol: "exclamationmark.triangle.fill", error: true, action: nil)
            }
        }
    }

    func expandServerIdea(_ idea: ExploreIdea, client: APIClient) {
        guard let raw = idea.server else { return }
        let s = explore
        s.task?.cancel()
        s.stopped = false
        s.draft = nil
        s.draftText = L("正在把「\(idea.title)」写成菜谱…")
        s.draftStreaming = true
        s.state = .running
        s.unseen = false
        let endBG = withBackgroundTime("ai-explore-draft")
        s.task = Task { @MainActor [weak self] in
            defer { endBG() }
            do {
                let result = try await client.expandIdea(raw)
                guard let self else { return }
                let recipe = RemoteMapper(members: self.members, actingMemberID: self.meID)
                    .recipe(draft: result.recipeDraft, hash: result.draftHash, createdBy: self.meID)
                s.draftText = IdeaEngine.draftText(recipe)
                s.draft = recipe
                s.draftStreaming = false
                s.state = .done
                self.exploreFinished(L("菜谱草稿写好了"))
            } catch is CancellationError {
                return
            } catch {
                s.draftStreaming = false
                s.state = .failed(error.localizedDescription)
                s.draftText = L("没能写成菜谱：\(error.localizedDescription)")
            }
        }
    }
}
