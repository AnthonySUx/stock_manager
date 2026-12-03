import SwiftUI

struct ExploreIdea: Identifiable, Hashable {
    let id = UUID()
    let title: String
    let pitch: String
    let ingredients: [(String, Double?, String)]
    let tools: [String]
    let minutes: Int
    /// 连服务器时：后端灵感原文（展开时原样送回）、指向已有菜谱时的菜谱
    var server: API.ExploreIdeaJSON? = nil
    var existingRecipe: UUID? = nil
    var missing: [String] = []

    static func == (a: ExploreIdea, b: ExploreIdea) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

/// 描述想法 → AI 流式生成创意 → 展开成菜谱草稿 → 存为自建
struct ExploreView: View {
    @Environment(AppStore.self) private var store
    @State private var showPicker = false

    // 生成状态放在 store.explore：离开这一页、退到后台都不取消，回来接着看
    private var x: ExploreSession { store.explore }
    private var streamText: String { x.streamText }
    private var ideas: [ExploreIdea] { x.ideas }
    private var ideaEnds: [Int] { x.ideaEnds }
    private var streaming: Bool { x.streaming }
    private var stopped: Bool { x.stopped }
    private var draftText: String { x.draftText }
    private var draft: Recipe? { x.draft }
    private var draftStreaming: Bool { x.draftStreaming }
    private var tastes: [String] { x.tastes }
    private var selected: [String] { x.selected }

    /// 连服务器时还要服务器开了 AI
    private var aiOn: Bool { store.aiReady && (!store.isServerMode || store.serverAIText) }

    var body: some View {
        @Bindable var x = store.explore
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !aiOn { AIOffCard() }
                inputCard
                generateButton
                if !streamText.isEmpty { streamCard }
                if !draftText.isEmpty || draft != nil { draftCard }
            }
            .padding(16)
            .padding(.bottom, 30)
            .readableWidth(680)
        }
        .background(Tone.paper)
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $showPicker) { IngredientPickerSheet(selected: $x.selected) }
        .onDisappear { store.exploreVisible = false }
        .onAppear {
            store.exploreVisible = true
            x.unseen = false
            // 截图/演示用：-autogen 自动带上快过期食材并生成
            if ProcessInfo.processInfo.arguments.contains("-autogen"), streamText.isEmpty {
                x.selected = store.urgentItems.filter { !store.isExpired($0) && store.entersRecipes($0) }.map(\.name)
                x.tasteText = L("微辣，下饭、少油")
                generate()
                if ProcessInfo.processInfo.arguments.contains("-autoexpand") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if let i = ideas.first { expand(i) } }
                }
            }
        }
    }

    // MARK: Inputs

    private var inputCard: some View {
        @Bindable var x = store.explore
        return Card {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("想吃点什么？").font(.title(.title3)).foregroundStyle(Tone.ink)
                    TextField("比如：想吃点酸甜开胃的，15 分钟能搞定", text: $x.idea, axis: .vertical)
                        .lineLimit(2...5)
                        .padding(12)
                        .background(Tone.wash, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("用这些食材").font(.headline)
                        Spacer()
                        Button("选择") { showPicker = true }.buttonStyle(SmallPillButtonStyle())
                    }
                    if selected.isEmpty {
                        Button {
                            x.selected = store.urgentItems.filter { !store.isExpired($0) && store.entersRecipes($0) }.map(\.name)
                        } label: {
                            Label("一键带上快过期的食材", systemImage: "hourglass")
                        }
                        .buttonStyle(SmallPillButtonStyle(tone: Tone.urgent))
                    } else {
                        FlowLayout(spacing: 6) {
                            ForEach(selected, id: \.self) { n in FilterChip(text: n) { x.selected.removeAll { $0 == n } } }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("口味").font(.headline)
                    TextField("用逗号或顿号分开：微辣，下饭、少油", text: $x.tasteText)
                        .padding(10)
                        .background(Tone.wash, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    if !tastes.isEmpty {
                        FlowLayout(spacing: 6) { ForEach(tastes, id: \.self) { StatusBadge(text: $0, tone: Tone.soon) } }
                    }
                }
                // 服务器生成灵感时不按厨具筛（展开成菜谱时会写出要用的特殊厨具），连服务器时不显示这个开关
                if !store.isServerMode {
                Toggle(isOn: $x.onlyMyTools) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("只用我现有的厨具").font(.headline)
                        Text(store.cookwareConfigured ? L("家里的 \(store.cookware.count) 件厨具") : L("还没设置厨具，暂不限制"))
                            .font(.caption).foregroundStyle(Tone.inkSoft).lineLimit(1)
                    }
                }
                .disabled(!store.cookwareConfigured)
                }
            }
        }
    }

    private var generateButton: some View {
        Group {
            if streaming || draftStreaming {
                Button { store.stopExplore() } label: { Label("停止生成", systemImage: "stop.circle.fill") }
                .buttonStyle(SoftButtonStyle(fullWidth: true))
            } else {
                Button(action: generate) { Label(streamText.isEmpty ? L("生成灵感") : L("换一批"), systemImage: "sparkles") }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!aiOn || (x.idea.trimmingCharacters(in: .whitespaces).isEmpty && selected.isEmpty))
            }
        }
    }

    // MARK: Stream output

    private var streamCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("AI 灵感", systemImage: "sparkles").font(.headline).foregroundStyle(.tint)
                    Spacer()
                    if streaming { ProgressView().controlSize(.small) }
                    if stopped && !streaming { Text("已停止").font(.caption).foregroundStyle(Tone.inkSoft) }
                }
                Text(streamText + (streaming ? "▍" : ""))
                    .font(.body)
                    .foregroundStyle(Tone.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .animation(nil, value: streamText)
                let ready = ideas.enumerated().filter { $0.offset < ideaEnds.count && streamText.count >= ideaEnds[$0.offset] }.map(\.element)
                if !ready.isEmpty {
                    Divider()
                    ForEach(ready) { i in
                        HStack(spacing: Space.s) {
                            DishCover(name: i.title, category: L("灵感"), cornerRadius: Radius.tile)
                                .frame(width: 64, height: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(i.title).font(.title(.headline))
                                Text(ideaDetail(i)).font(.caption).foregroundStyle(Tone.inkSoft).lineLimit(2)
                            }
                            Spacer()
                            if let rid = i.existingRecipe {
                                // AI 想到的是家里已有的菜谱：直接打开
                                Button("看菜谱") {
                                    store.recipeSegment = .library
                                    store.recipesPath = [.recipe(rid)]
                                }
                                .buttonStyle(SmallPillButtonStyle())
                            } else {
                                Button("展开") { expand(i) }
                                    .buttonStyle(SmallPillButtonStyle())
                                    .disabled(draftStreaming)
                            }
                        }
                    }
                }
            }
        }
    }

    private var draftCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("菜谱草稿", systemImage: "doc.text").font(.headline).foregroundStyle(.tint)
                    Spacer()
                    if draftStreaming { ProgressView().controlSize(.small) }
                }
                Text(draftText + (draftStreaming ? "▍" : ""))
                    .font(.callout)
                    .foregroundStyle(Tone.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let d = draft, !draftStreaming {
                    let e = store.evaluate(d)
                    ReasonChips(reasons: e.reasons)
                    Button {
                        var saved = d
                        saved.source = .user
                        // 服务器要分类：AI 没给分类时先去编辑器选
                        if needsCategory(saved) { store.sheet = .recipeEditor(.draft(saved)); return }
                        if store.commitRecipe(saved, toast: L("已存为自建菜谱")) {
                            store.recipeSegment = .library
                            store.recipesPath = [.recipe(saved.id)]
                            store.discardExploreDraft()
                        }
                    } label: { Label("存为自建菜谱", systemImage: "square.and.arrow.down") }
                    .buttonStyle(PrimaryButtonStyle())
                    AdaptiveStack(spacing: 10) {
                        Button { store.sheet = .recipeEditor(.draft(d)) } label: { Label("先编辑再保存", systemImage: "pencil").frame(maxWidth: .infinity) }
                            .buttonStyle(SoftButtonStyle(fullWidth: true))
                        Button {
                            var saved = d; saved.source = .user
                            if needsCategory(saved) { store.sheet = .recipeEditor(.draft(saved)); return }
                            guard store.commitRecipe(saved, toast: nil) else { return }
                            store.discardExploreDraft()
                            store.requestAddToMenu(saved.id, origin: .explore)
                        } label: { Label("存好并加入今日菜单", systemImage: "fork.knife").frame(maxWidth: .infinity) }
                            .buttonStyle(SoftButtonStyle(fullWidth: true))
                    }
                } else if stopped && draft == nil && !draftStreaming {
                    Text("已停止，草稿不完整").font(.footnote).foregroundStyle(Tone.inkSoft)
                }
            }
        }
    }

    private func ideaDetail(_ i: ExploreIdea) -> String {
        var parts: [String] = []
        if i.minutes > 0 { parts.append(L("\(i.minutes) 分钟")) }
        if !i.tools.isEmpty { parts.append(i.tools.joined(separator: listSep)) }
        if i.existingRecipe != nil { parts.append(L("家里的菜谱")) }
        if !i.missing.isEmpty { parts.append(L("缺 ") + i.missing.prefix(3).joined(separator: listSep)) }
        return parts.joined(separator: " · ")
    }

    private func needsCategory(_ r: Recipe) -> Bool {
        store.isServerMode && RecipeCategoryCode.code(r.category) == nil
    }

    // MARK: Generation：交给 store 跑，不绑这一页

    private func generate() { store.startExploreIdeas() }
    private func expand(_ i: ExploreIdea) { store.expandExploreIdea(i) }
}

// MARK: - Mock idea engine（带厨具约束）

enum IdeaEngine {
    static func preface(ingredients: [String], tastes: [String], tools: [String]) -> String {
        var parts: [String] = []
        if !ingredients.isEmpty { parts.append(L("用上 \(ingredients.joined(separator: listSep))")) }
        if !tastes.isEmpty { parts.append(L("口味偏 \(tastes.joined(separator: listSep))")) }
        if !tools.isEmpty { parts.append(L("只用 \(tools.prefix(4).joined(separator: listSep))\(tools.count > 4 ? " 等" : "")")) }
        return parts.isEmpty ? L("给你三个今晚可以试试的想法：") : L("好的，\(parts.joined(separator: "，"))，给你三个想法：")
    }

    static func ideas(idea: String, ingredients: [String], tastes: [String], store: AppStore, onlyMyTools: Bool) -> [ExploreIdea] {
        let bases = Set(ingredients.map { Matcher.canonical($0).base })
        var pool: [ExploreIdea] = []
        func add(_ cond: Bool, _ i: ExploreIdea) { if cond { pool.append(i) } }
        let sweet = idea.contains("甜") || tastes.contains { $0.contains("甜") }
        let spicy = idea.contains("辣") || tastes.contains { $0.contains("辣") }
        add(bases.contains("菠菜") || bases.contains("鸡蛋"), ExploreIdea(title: "蒜香菠菜鸡蛋饼", pitch: "菠菜切碎和蛋液一起煎，外脆里嫩，顺手把快过期的菠菜用掉。", ingredients: [("菠菜", 150, "g"), ("鸡蛋", 2, "个"), ("面粉", 50, "g"), ("蒜", 2, "瓣")], tools: ["平底锅"], minutes: 15))
        add(bases.contains("番茄"), ExploreIdea(title: sweet ? "番茄滑蛋盖饭" : "番茄肥牛汤饭", pitch: sweet ? "番茄炒出沙，蛋液滑进去，酸甜盖在米饭上。" : "番茄熬汤底，酸香开胃，一锅出。", ingredients: [("番茄", 2, "个"), ("鸡蛋", 2, "个"), ("米饭", 1, "碗")], tools: ["炒锅"], minutes: 15))
        add(bases.contains("猪肉"), ExploreIdea(title: spicy ? "小炒黄牛风味里脊" : "糖醋小里脊", pitch: spicy ? "里脊切丝大火爆炒，配青椒，香辣下饭。" : "里脊裹薄浆煎脆，糖醋汁一裹，酸甜开胃。", ingredients: [("里脊", 250, "g"), ("青椒", 1, "个"), ("淀粉", nil, "适量")], tools: ["炒锅"], minutes: 20))
        add(bases.contains("吐司"), onlyMyTools && !store.hasTool("烤箱")
            ? ExploreIdea(title: "平底锅吐司布丁", pitch: "没有烤箱也行：吐司泡蛋奶液，盖上锅盖小火焖熟。", ingredients: [("吐司", 3, "片"), ("鸡蛋", 2, "个"), ("牛奶", 150, "ml")], tools: ["平底锅"], minutes: 15)
            : ExploreIdea(title: "烤箱芝士吐司布丁", pitch: "吐司块泡蛋奶液，撒芝士进烤箱，表面焦脆。", ingredients: [("吐司", 3, "片"), ("鸡蛋", 2, "个"), ("牛奶", 150, "ml"), ("芝士", 30, "g")], tools: ["烤箱"], minutes: 25))
        add(bases.contains("土豆"), onlyMyTools && !store.hasTool("空气炸锅")
            ? ExploreIdea(title: "香煎土豆饼", pitch: "土豆擦丝加一点面粉，平底锅煎到金黄。", ingredients: [("土豆", 2, "个"), ("面粉", 30, "g")], tools: ["平底锅"], minutes: 20)
            : ExploreIdea(title: "空气炸锅孜然小土豆", pitch: "小土豆煮软压扁，撒孜然进空气炸锅。", ingredients: [("土豆", 3, "个")], tools: ["空气炸锅"], minutes: 25))
        add(bases.contains("西兰花"), ExploreIdea(title: "西兰花虾仁炒蛋", pitch: "三样一起翻炒，清爽有蛋白质，十分钟上桌。", ingredients: [("西兰花", 1, "颗"), ("虾仁", 100, "g"), ("鸡蛋", 2, "个")], tools: ["炒锅"], minutes: 12))
        let fallback = [
            ExploreIdea(title: "葱香厚蛋烧", pitch: "鸡蛋加葱花分三次卷起来，早餐晚餐都合适。", ingredients: [("鸡蛋", 3, "个"), ("葱", 2, "根")], tools: ["平底锅"], minutes: 10),
            ExploreIdea(title: spicy ? "酸辣汤面" : "家常青菜汤面", pitch: spicy ? "醋和胡椒提味，一碗暖到胃里。" : "清汤打底，卧个蛋，最朴素的安慰。", ingredients: [("面条", 1, "把"), ("鸡蛋", 1, "个"), ("小葱", 2, "根")], tools: ["汤锅"], minutes: 12),
            ExploreIdea(title: "电饭煲腊味焖饭", pitch: "米和配菜一起按下煮饭键，懒人也能吃好。", ingredients: [("大米", 200, "g"), ("土豆", 1, "个"), ("香肠", 2, "根")], tools: ["电饭煲"], minutes: 40),
        ]
        var result = pool
        for f in fallback where result.count < 3 { result.append(f) }
        if onlyMyTools { result = result.filter { $0.tools.allSatisfy { store.hasTool($0) } } }
        for f in fallback where result.count < 3 && !result.contains(where: { $0.title == f.title }) && (!onlyMyTools || f.tools.allSatisfy { store.hasTool($0) }) { result.append(f) }
        return Array(result.prefix(3))
    }

    static func draft(from i: ExploreIdea, store: AppStore, tastes: [String]) -> Recipe {
        Recipe(name: i.title, emoji: "", category: "AI 灵感", source: .user, minutes: i.minutes, servings: 2, difficulty: "简单",
               ingredients: i.ingredients.map { RecipeIngredient(name: $0.0, amount: $0.1, unit: $0.2, optional: $0.2 == "适量") },
               tools: i.tools.map { RecipeTool(name: $0) },
               steps: [
                RecipeStep(text: "把 \(i.ingredients.map(\.0).prefix(3).joined(separator: listSep)) 洗净备好，需要切的切好。"),
                RecipeStep(text: "\(i.tools.first ?? "锅")烧热，少许油，先处理最耐火的食材。"),
                RecipeStep(text: "依次下其余食材，按口味调味\(tastes.isEmpty ? "" : "（\(tastes.joined(separator: listSep))）")。"),
                RecipeStep(text: "尝一下咸淡，出锅装盘。"),
               ],
               tastes: tastes, createdBy: store.meID, createdAt: .now, note: i.pitch, fromAIDraft: true)
    }

    static func draftText(_ r: Recipe) -> String {
        var s = L("\(r.name) · \(r.minutes) 分钟\n\n食材：")
        s += r.ingredients.map { ingredient in "\(ingredient.name)\(ingredient.amount.map { qtyText($0, ingredient.unit) } ?? ingredient.unit)" }.joined(separator: listSep)
        if !r.tools.isEmpty { s += L("\n厨具：") + r.tools.map(\.name).joined(separator: listSep) }
        s += "\n\n"
        s += r.steps.enumerated().map { "\($0.offset + 1). \($0.element.text)" }.joined(separator: "\n")
        return s
    }
}

// MARK: - 选食材：搜索 + 分类分组

struct IngredientPickerSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Binding var selected: [String]
    @State private var search = ""
    @State private var draft: [String] = []

    var body: some View {
        NavigationStack {
            List {
                if !draft.isEmpty {
                    Text("已选 \(draft.count) 项")
                        .font(.subheadline)
                        .foregroundStyle(Tone.inkSoft)
                }
                ForEach(groups, id: \.0) { g in
                    Section(g.0) {
                        ForEach(g.1) { item in
                            Button {
                                if draft.contains(item.name) { draft.removeAll { $0 == item.name } } else { draft.append(item.name) }
                            } label: {
                                HStack {
                                    Image(systemName: draft.contains(item.name) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(draft.contains(item.name) ? AnyShapeStyle(.tint) : AnyShapeStyle(Tone.inkFaint))
                                    Text(item.name).foregroundStyle(Tone.ink).lineLimit(1).layoutPriority(1)
                                    Text(qtyText(item.quantity, item.unit))
                                        .font(.caption)
                                        .foregroundStyle(Tone.inkSoft)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    if store.isExpiringSoon(item) {
                                        StatusBadge(text: store.expiryLabel(item) ?? "", tone: store.expiryTone(item))
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .paperBackground()
            .searchable(text: $search, prompt: "搜索食材")
            .navigationTitle("食材")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { selected = draft; dismiss() }.fontWeight(.semibold) }
            }
        }
        .onAppear { draft = selected }
    }

    private var groups: [(String, [InventoryItem])] {
        let food = store.items.filter { store.entersRecipes($0) && !store.isExpired($0) && $0.quantity > 0 }
            .filter { search.isEmpty || $0.name.contains(search) || Matcher.sameIngredient($0.name, search) }
        var out: [(String, [InventoryItem])] = []
        for g in store.categories { for s in g.subs {
            let its = food.filter { $0.subcategoryID == s.id }.sorted { (store.daysLeft($0) ?? 999) < (store.daysLeft($1) ?? 999) }
            if !its.isEmpty { out.append((s.name, its)) }
        } }
        return out
    }
}
