import SwiftUI

struct RecipeEditorView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let mode: RecipeEditorMode

    @State private var r = RecipeEditorMode.blankRecipe
    @State private var tastesText = ""
    @State private var newTool = ""
    @State private var nameError: String?
    private enum LoadState { case loading, ready, failed }
    @State private var loadState = LoadState.loading
    @State private var loadAttempt = 0
    @State private var confirmDiscard = false
    /// 封面照片：拍好先放这里，保存菜谱时才存到本地
    @State private var coverPhoto: UIImage?
    @State private var coverChanged = false
    @State private var showCapture = false
    private let difficulties = ["简单", "中等", "有挑战"]

    private var title: String {
        switch mode {
        case .new: return L("新建菜谱")
        case .edit: return L("编辑菜谱")
        case .fork: return L("复刻菜谱")
        case .draft: return r.forkedFrom != nil ? L("复刻菜谱") : L("保存为自建菜谱")
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                switch loadState {
                case .loading:
                    ProgressView("正在加载菜谱详情…")
                case .failed:
                    VStack(spacing: Space.s) {
                        Text("无法加载菜谱详情，请重试。")
                        Button("重试") {
                            loadState = .loading
                            loadAttempt += 1
                        }
                    }
                case .ready:
                    editorForm
                }
            }
            .paperBackground()
            .environment(\.editMode, .constant(.active))
            .tint(store.palette.accent)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if loadState == .ready { confirmDiscard = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save).fontWeight(.semibold).disabled(loadState != .ready)
                }
            }
            .confirmationDialog("放弃编辑？", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("放弃", role: .destructive) { dismiss() }
                Button("继续编辑", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled()
        .task(id: loadAttempt) { await load() }
        .sheet(isPresented: $showCapture) {
            PhotoCaptureView(title: L("封面照片"), limit: 1, initial: coverPhoto.map { [$0] } ?? []) { imgs in
                coverPhoto = imgs.first
                coverChanged = true
            }
            .tint(store.palette.accent)
        }
    }

    private var editorForm: some View {
        Form {
            basics
            ingredientsSection
            toolsSection
            stepsSection
            Section("口味与备注") {
                LabeledContent("口味") {
                    TextField("用逗号或顿号分开，如：微辣、下饭", text: $tastesText).multilineTextAlignment(.trailing)
                }
                if !parsedTastes.isEmpty {
                    FlowLayout(spacing: 6) { ForEach(parsedTastes, id: \.self) { StatusBadge(text: $0, tone: Tone.soon) } }
                }
                LabeledContent("备注") { TextField("小窍门、家人的偏好…", text: $r.note, axis: .vertical).multilineTextAlignment(.trailing) }
            }
        }
    }

    /// 封面照片入口：拍一张 / 从相册选，只存在这台设备上
    private var coverPhotoRow: some View {
        HStack(spacing: Space.xs) {
            Button { showCapture = true } label: {
                Label(coverPhoto == nil ? L("用照片做封面") : L("换一张照片"), systemImage: "camera")
            }
            .buttonStyle(SmallPillButtonStyle(tone: Tone.inkSoft))
            if coverPhoto != nil {
                Button("不用照片") { coverPhoto = nil; coverChanged = true }
                    .buttonStyle(SmallPillButtonStyle(tone: Tone.inkSoft))
            }
        }
    }

    private var basics: some View {
        Section {
            LabeledContent("菜名") {
                TextField("比如：外婆的红烧排骨", text: $r.name).multilineTextAlignment(.trailing)
                    .onChange(of: r.name) { _, _ in nameError = nil }
            }
            FieldError(text: nameError)
            if let photo = coverPhoto {
                VStack(alignment: .leading, spacing: Space.s) {
                    DishCover(name: r.name, cornerRadius: Radius.inner, photo: photo).frame(maxWidth: 240)
                    coverPhotoRow
                }
                .padding(.vertical, Space.xxs)
            } else if DishPhotos.asset(for: r.name) == nil {
                // 没有照片的菜用文字封面：这里选封面颜色
                VStack(alignment: .leading, spacing: Space.s) {
                    DishCover(name: r.name.isEmpty ? L("新菜谱") : r.name, category: r.category, style: r.emoji, cornerRadius: Radius.inner)
                        .frame(maxWidth: 240)
                        .animation(Motion.snappy, value: r.emoji)
                    coverPhotoRow
                    HStack(spacing: Space.xs) {
                        ForEach(CoverTone.allCases) { t in
                            let on = CoverTone.of(style: r.emoji, name: r.name) == t
                            Button { withAnimation(Motion.snappy) { r.emoji = t.styleKey } } label: {
                                Circle().fill(t.ground)
                                    .overlay(Circle().fill(t.ink).frame(width: 10, height: 10))
                                    .frame(width: 34, height: 34)
                                    .overlay(Circle().strokeBorder(on ? Tone.ink : Tone.hairline, lineWidth: on ? 2 : 1).padding(-3))
                            }
                            .buttonStyle(PressableStyle())
                            .accessibilityLabel("封面颜色 \(t.title)")
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                    .padding(.leading, 3)
                }
                .padding(.vertical, Space.xxs)
            } else {
                VStack(alignment: .leading, spacing: Space.s) {
                    DishCover(name: r.name, cornerRadius: Radius.inner).frame(maxWidth: 240)
                    coverPhotoRow
                }
                .padding(.vertical, Space.xxs)
            }
            if store.isServerMode {
                // 服务器只认 10 个固定分类
                Picker("分类", selection: $r.category) {
                    ForEach(RecipeCategoryCode.titles, id: \.title) { Text(LD($0.title)).tag($0.title) }
                }
            } else {
                LabeledContent("分类") {
                    TextField("家常菜", text: $r.category).multilineTextAlignment(.trailing)
                }
            }
            Stepper("用时 \(r.minutes) 分钟", value: $r.minutes, in: 5...240, step: 5)
            Stepper("\(r.servings) 人份", value: $r.servings, in: 1...12)
            Picker("难度", selection: $r.difficulty) { ForEach(difficulties, id: \.self) { Text(LD($0)) } }
        } header: { Text("基本") }
    }

    private var ingredientsSection: some View {
        Section {
            ForEach($r.ingredients) { $ing in
                IngredientEditRow(ing: $ing)
            }
            .onDelete { r.ingredients.remove(atOffsets: $0) }
            .onMove { r.ingredients.move(fromOffsets: $0, toOffset: $1) }
            Button { r.ingredients.append(RecipeIngredient(name: "", amount: nil, unit: "")) } label: {
                Label("加一样食材", systemImage: "plus.circle.fill")
            }
        } header: { Text("食材") }
    }

    private var toolsSection: some View {
        Section {
            ForEach($r.tools) { $t in
                HStack {
                    Text(t.name)
                    Spacer()
                    if store.isServerMode {
                        // 服务器只记必需的特殊厨具；一组里可以有几件互相替代的
                        let used = Set(EquipmentCatalog.alternatives(t.name).compactMap(EquipmentCatalog.code(forName:)))
                        let more = EquipmentCatalog.names.filter { n in EquipmentCatalog.code(forName: n).map { !used.contains($0) } ?? false }
                        if !more.isEmpty && EquipmentCatalog.alternatives(t.name).count < 5 {
                            Menu {
                                ForEach(more, id: \.self) { n in Button(n) { t.name += "或\(n)" } }
                            } label: { Text("或…").font(.footnote.weight(.semibold)) }
                            .accessibilityLabel("给\(t.name)加一件可以替代的厨具")
                        }
                    } else {
                        Toggle("关键", isOn: $t.isKey).labelsHidden()
                        Text(t.isKey ? L("必需") : L("可选")).font(.caption).foregroundStyle(Tone.inkSoft).frame(width: 32)
                    }
                }
            }
            .onDelete { r.tools.remove(atOffsets: $0) }
            let pool = store.isServerMode ? EquipmentCatalog.names : (store.cookware.map(\.name) + Matcher.commonCookware)
            let candidates = pool.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                .filter { c in !r.tools.contains { t in EquipmentCatalog.alternatives(t.name).contains { Matcher.sameTool($0, c) } } }
            if !candidates.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(candidates.prefix(12), id: \.self) { c in
                        Button { r.tools.append(RecipeTool(name: c)) } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "plus").font(.caption2.weight(.bold))
                                Text(c)
                                if store.hasTool(c) { Image(systemName: "checkmark.seal.fill").font(.caption2).foregroundStyle(Tone.fresh) }
                            }
                            .font(.footnote).padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Tone.wash, in: Capsule()).foregroundStyle(Tone.ink)
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
            if !store.isServerMode {
            HStack {
                TextField("自定义厨具名称", text: $newTool)
                Button("添加") {
                    let t = newTool.trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty else { return }
                    r.tools.append(RecipeTool(name: t)); newTool = ""
                }
                .disabled(newTool.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            }
        } header: { Text("所需厨具") } footer: {
            if store.isServerMode { Text("只列炒锅、汤锅以外的特殊厨具。用「或…」加可以互相替代的，有其中一件就算能做。") }
        }
    }

    private var stepsSection: some View {
        Section {
            ForEach($r.steps) { $s in
                HStack(alignment: .top, spacing: 10) {
                    Text("\((r.steps.firstIndex { $0.id == s.id } ?? 0) + 1)").font(.title(.subheadline)).foregroundStyle(.tint).frame(width: 20).padding(.top, 2)
                    TextField("这一步做什么", text: $s.text, axis: .vertical)
                }
            }
            .onDelete { r.steps.remove(atOffsets: $0) }
            .onMove { r.steps.move(fromOffsets: $0, toOffset: $1) }
            Button { r.steps.append(RecipeStep(text: "")) } label: { Label("加一步", systemImage: "plus.circle.fill") }
        } header: { Text("步骤") }
    }

    private var parsedTastes: [String] {
        tastesText.components(separatedBy: CharacterSet(charactersIn: "，,、 ;；")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func load() async {
        guard loadState != .ready else { return }
        let recipe = await store.prepareRecipeEditor(mode)
        guard !Task.isCancelled else { return }
        guard let recipe else {
            loadState = .failed
            return
        }
        r = recipe
        // 连服务器时分类必须是服务器认识的 10 个之一；不认识的（如 AI 草稿的「家常菜」）先换成「荤菜」，让人再确认
        if store.isServerMode, RecipeCategoryCode.code(r.category) == nil { r.category = "荤菜" }
        tastesText = r.tastes.joined(separator: listSep)
        coverPhoto = r.photoFile.flatMap(PhotoStore.load)
        // 复刻来的菜带着原菜的封面：保存时另存一份，免得两道菜共用一个文件
        if let f = r.photoFile, !f.contains(r.id.uuidString) { coverChanged = true; r.photoFile = nil }
        loadState = .ready
    }

    private func save() {
        guard loadState == .ready else { return }
        if let problem = store.recipeWriteProblem(r) { nameError = problem; return }
        let name = r.name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { nameError = L("给这道菜起个名字"); return }
        var out = r
        out.name = name
        out.tastes = parsedTastes
        out.ingredients = r.ingredients.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        out.steps = r.steps.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        if case .edit = mode {} else { out.source = .user }
        if coverChanged {
            // 封面照片存本地：旧的删掉，新的按菜谱 ID 存
            if let old = out.photoFile, old.contains(out.id.uuidString) { PhotoStore.delete(old) }
            out.photoFile = coverPhoto.flatMap { PhotoStore.saveRecipeCover($0, recipe: out.id) }
        }
        let isNew = store.recipe(out.id) == nil
        let ok = store.commitRecipe(out, toast: isNew ? L("已存为自建菜谱") : L("已保存修改"))
        if ok {
            dismiss()
            if isNew {
                store.selectedTab = .recipes
                store.recipeSegment = .library
                store.recipesPath = [.recipe(out.id)]
            }
        }
    }
}

private struct IngredientEditRow: View {
    @Binding var ing: RecipeIngredient
    @State private var amountText = ""
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            TextField("食材", text: $ing.name)
            TextField("用量", text: $amountText)
                .keyboardType(.decimalPad)
                .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : 56)
                .multilineTextAlignment(.trailing)
                .onChange(of: amountText) { _, v in
                    let text = v.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard text != ing.rawQuantity, text != ing.amount.map(editableQuantity) else { return }
                    let amount = parseNumber(text)
                    ing.amount = amount ?? (text.contains("/") ? RemoteMapper.number(text) : nil)
                    ing.rawQuantity = !text.isEmpty && amount == nil ? text : nil
                }
            TextField("单位", text: $ing.unit)
                .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : 48)
            Button { ing.optional.toggle() } label: {
                Image(systemName: ing.optional ? "checkmark.square.fill" : "square")
                Text("可选").font(.caption)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(ing.optional ? AnyShapeStyle(.tint) : AnyShapeStyle(Tone.inkSoft))
            .accessibilityLabel(ing.optional ? L("可选食材，点按取消") : L("设为可选食材"))
        }
        .onAppear { amountText = ing.rawQuantity ?? ing.amount.map(editableQuantity) ?? "" }
    }
}
