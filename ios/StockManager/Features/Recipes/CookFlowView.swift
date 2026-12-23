import SwiftUI

/// 单独做一道菜：确认用量（默认算好）→ 跟着步骤做，做好时才扣
struct CookFlowView: View {
    enum Stage { case preview, cooking }

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let recipeID: UUID
    let menuEntryID: UUID?

    @State private var stage: Stage = .preview
    @State private var lines: [DeductLine] = []
    @State private var missing: [PrepLine] = []
    @State private var addMissing: Set<String> = []
    @State private var built = false
    @State private var confirmFinish = false

    var body: some View {
        NavigationStack {
            Group {
                if let r = store.recipe(recipeID) {
                    switch stage {
                    case .preview: preview(r)
                    case .cooking: CookStepsView(recipes: [r], sessionKey: CookSession.key(recipeID)) { requestFinish(r) }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if stage == .cooking {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss(); store.showToast(L("已暂停，首页「接着做」里可以继续"), symbol: "pause.circle") } label: {
                            Text("先停下")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { if let r = store.recipe(recipeID) { requestFinish(r) } }.fontWeight(.semibold)
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                }
            }
        }
        .interactiveDismissDisabled(stage == .cooking)
        .onAppear(perform: build)
        .confirmationDialog("还有计时在跑", isPresented: $confirmFinish, titleVisibility: .visible) {
            Button("完成，取消计时") { if let r = store.recipe(recipeID) { finish(r) } }
            Button("还没，接着做", role: .cancel) {}
        } message: {
            Text("完成后这次做饭结束，\(store.cookTimers(in: CookSession.key(recipeID)).count) 个计时会一起取消。")
        }
    }

    /// 有计时在跑时先问一句
    private func requestFinish(_ r: Recipe) {
        if store.cookTimers(in: CookSession.key(recipeID)).contains(where: { !$0.finished }) { confirmFinish = true } else { finish(r) }
    }

    /// 明确收尾：这道菜做完，入口消失
    private func finish(_ r: Recipe) {
        store.commit("做完了", toast: L("「\(r.name)」做完了")) { store.finishCook(CookSession.key(recipeID)) }
        dismiss()
    }

    private func preview(_ r: Recipe) -> some View {
        DeductionPage(eyebrow: r.name, lines: $lines, confirmTitle: L("确认用量，开始做")) { ds in
            confirm(r, ds)
        } skip: {
            store.cook(r.id, deductions: [], addToShopping: [], menuEntryID: menuEntryID)
            withAnimation(Motion.smooth) { stage = .cooking }
        } extra: {
            if !missing.isEmpty {
                VStack(alignment: .leading, spacing: Space.s) {
                    Text("家里没有").font(.title(.headline)).foregroundStyle(Tone.restock)
                    Card(padding: 0) {
                        VStack(spacing: 0) {
                            ForEach(Array(missing.enumerated()), id: \.element.id) { idx, p in
                                let on = addMissing.contains(p.id)
                                Button {
                                    withAnimation(Motion.snappy) { if on { addMissing.remove(p.id) } else { addMissing.insert(p.id) } }
                                } label: {
                                    HStack(spacing: Space.s) {
                                        Image(systemName: on ? "cart.fill.badge.plus" : "cart")
                                            .foregroundStyle(on ? Tone.restock : Tone.inkFaint)
                                            .frame(width: 28)
                                            .contentTransition(.symbolEffect(.replace))
                                        Text(p.name + (p.optionalOnly ? L("（可选）") : "")).font(.body.weight(.semibold)).foregroundStyle(Tone.ink)
                                        Spacer()
                                        Text(p.totalText).font(.data(.subheadline)).foregroundStyle(Tone.inkSoft)
                                    }
                                    .padding(.horizontal, Space.m).padding(.vertical, Space.s + 2)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(on ? L("\(p.name)：做完加入购物清单") : L("\(p.name)：不加入购物清单"))
                                if idx < missing.count - 1 { RowDivider(inset: 56) }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("扣减确认")
    }

    private func build() {
        guard !built, let r = store.recipe(recipeID) else { return }
        built = true
        // 做到一半回来：直接回到步骤
        if store.cookSession(CookSession.key(recipeID)) != nil { stage = .cooking; return }
        let prep = CookPlanner.prep([r], store: store)
        lines = CookPlanner.leavingReserved(CookPlanner.deductions(prep, store: store), store: store)
        missing = prep.filter(\.isMissing)
        addMissing = Set(missing.filter { !$0.optionalOnly && store.pendingShopping(named: $0.matchName) == nil }.map(\.id))
    }

    private func startToast(deducts: Bool, shopping: Int) -> String? {
        switch (deducts, shopping > 0) {
        case (true, true): L("用量记下了，做好时才扣库存，\(shopping) 样进了购物清单")
        case (true, false): L("用量记下了，做好时才扣库存")
        case (false, true): L("\(shopping) 样进了购物清单")
        case (false, false): nil
        }
    }

    private func confirm(_ r: Recipe, _ deductions: [AppStore.Deduction]) {
        let shopping = missing.filter { addMissing.contains($0.id) && store.pendingShopping(named: $0.matchName) == nil }.map { p in
            let q = p.buyQty
            return ShoppingItem(name: p.name, quantity: q.qty, unit: q.unit, source: .recipeGap(r.name),
                                addedBy: store.meID, sourceName: p.sourceName, unitSource: q.unitSource).forTodayMeal()
        }
        let ok = store.commit("开始做饭", toast: startToast(deducts: !deductions.isEmpty, shopping: shopping.count)) {
            store.cook(r.id, deductions: deductions, addToShopping: shopping, menuEntryID: menuEntryID)
        }
        if ok { withAnimation(Motion.smooth) { stage = .cooking } }
    }
}
