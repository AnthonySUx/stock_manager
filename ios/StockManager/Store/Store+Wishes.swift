import SwiftUI

// MARK: - 想吃清单（#116）
//
// 谁都能提一条想吃的（菜谱或一句话），可以写想哪天哪顿吃；家人投 想吃 / 无所谓 / 不想吃。
// 做饭的人把它排进餐计划（服务器把投票一起带到那道菜上），或者不采纳。处理过的就不在清单里了。

extension AppStore {
    /// 清单顺序：写了日子的按日子，没写的排在后面按提的先后
    var sortedWishes: [MealWish] {
        wishes.sorted { a, b in
            switch (a.day, b.day) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                if a.slot != b.slot { return (a.slot.flatMap { MealSlot.allCases.firstIndex(of: $0) } ?? 99) < (b.slot.flatMap { MealSlot.allCases.firstIndex(of: $0) } ?? 99) }
                if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
                return a.id.uuidString < b.id.uuidString   // 同一秒提的：顺序也固定，不会刷新一次换一次
            }
        }
    }

    func wish(_ id: UUID) -> MealWish? { wishes.first { $0.id == id } }

    func wishTitle(_ w: MealWish) -> String {
        if let id = w.recipeID, let r = recipe(id) { return r.name }
        return w.text ?? ""
    }

    /// 「明天晚餐」「12月20日」「晚餐」；都没写就是 nil
    func wishTarget(_ w: MealWish) -> String? {
        switch (w.day, w.slot) {
        case let (d?, s?): return mealLabel(d, s)
        case let (d?, nil): return dayLabel(d)
        case let (nil, s?): return s.title
        default: return nil
        }
    }

    // MARK: 提、投票、不采纳

    /// 提一条想吃。同一道菜谱、同一句话已经在清单里就不再加（也防连点两下）
    @discardableResult
    func addWish(recipeID: UUID?, text: String?, day: Date? = nil, slot: MealSlot? = nil) -> Bool {
        let cleanText = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard recipeID != nil || cleanText?.isEmpty == false else { return false }
        let name = recipeID.flatMap { recipe($0)?.name } ?? cleanText ?? ""
        let duplicate = recipeID.map { rid in wishes.contains { $0.recipeID == rid } }
            ?? wishes.contains { $0.recipeID == nil && $0.text == cleanText.map { String($0.prefix(100)) } }
        if duplicate {
            showToast(L("「\(name)」已经在想吃清单里了"), symbol: "info.circle")
            return false
        }
        let wish = MealWish(recipeID: recipeID, text: recipeID == nil ? cleanText.map { String($0.prefix(100)) } : nil,
                            day: day, slot: slot, proposedBy: meID)
        let ok = changeMeals("想吃", toast: L("已放进想吃清单，全家可见"), {
            self.wishes.append(wish)
            self.log(L("想吃「\(name)」"), symbol: "heart")
        }, label: L("想吃「\(name)」"), creating: wish.id) { client, store in
            guard store.backendID(wish.id, .wish) == nil else { return }
            if !store.wishes.contains(where: { $0.id == wish.id }) {
                store.wishes.append(wish)   // 点了重试：放回来
                store.wishesAwaitingCreate.insert(wish.id)
            }
            do {
                var body = API.WishCreate(targetDate: wish.day.map(APIDate.string), targetSlot: wish.slot?.serverValue)
                if let rid = wish.recipeID {
                    guard let backend = store.backendID(rid, .recipe) else { throw SyncError.notSynced(rid, name) }
                    body.recipeId = backend
                } else {
                    body.text = wish.text
                }
                let created = try await client.createWish(body)
                store.wishesAwaitingCreate.remove(wish.id)
                guard store.usesServer(client), !Task.isCancelled else { return }
                store.createdIDs[wish.id] = created.id
                if let i = store.wishes.firstIndex(where: { $0.id == wish.id }), wish.recipeID != nil {
                    store.wishes[i].lastCookedOn = created.lastCookedOn
                    store.wishes[i].lastCookedKnown = true
                }
            } catch {
                store.wishesAwaitingCreate.remove(wish.id)
                if store.usesServer(client), !(error is CancellationError) {
                    store.wishes.removeAll { $0.id == wish.id }
                }
                throw error
            }
        }
        if ok && server != nil { wishesAwaitingCreate.insert(wish.id) }
        return ok
    }

    /// 点投票：没投 → 投上；点同一个 → 撤回；点别的 → 改成那个
    func voteWish(_ id: UUID, _ r: MenuReaction) {
        guard let i = wishes.firstIndex(where: { $0.id == id }) else { return }
        let me = meID
        let value: MenuReaction? = wishes[i].reactions[me] == r ? nil : r
        let name = wishTitle(wishes[i])
        changeMeals("投票", toast: nil, {
            guard let i = self.wishes.firstIndex(where: { $0.id == id }) else { return }
            self.wishes[i].reactions[me] = value
        }, label: L("投票")) { client, store in
            guard let w = store.backendID(id, .wish) else { throw SyncError.notSynced(id, name) }
            do {
                try await client.voteWish(w, value?.serverValue)
            } catch APIError.server(_, let code, _) where ["wish_not_open", "wish_not_found"].contains(code) {
                // 家人刚把它排进餐计划或不采纳了：投票没用了，刷新一次看它现在在哪
                store.wishHandledElsewhere(id, name: name)
            }
        }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// 不采纳：从清单里拿掉，服务器上记成 dismissed（家人那边也不再显示）
    func dismissWish(_ id: UUID) {
        guard let w = wish(id) else { return }
        let name = wishTitle(w)
        changeMeals("不采纳", toast: L("不采纳「\(name)」"), {
            self.wishes.removeAll { $0.id == id }
            self.log(L("没采纳想吃的「\(name)」"), symbol: "xmark.circle")
        }, label: L("不采纳「\(name)」")) { client, store in
            guard let b = store.backendID(id, .wish) else { return }   // 还没传上去：服务器上本来就没有
            do {
                _ = try await client.dismissWish(b)
            } catch APIError.server(_, let code, _) where ["wish_not_open", "wish_not_found"].contains(code) {
                // 已经被处理过：要的结果（不在清单里）已经有了。可能是被排进了餐计划，刷新一次
                store.refreshRequested = true
            }
        }
    }

    // MARK: 排进餐计划

    /// 把一条想吃排进某天某一顿：那天那顿已有（没跳过的）就加进去，没有就新建一顿。投票跟着过去
    @discardableResult
    func planWish(_ id: UUID, day: Date, slot: MealSlot) -> Bool {
        guard let w = wish(id) else { return false }
        let name = wishTitle(w)
        let day = Calendar.current.startOfDay(for: day)
        let label = mealLabel(day, slot)
        let existing = meals.first { Calendar.current.isDate($0.day, inSameDayAs: day) && $0.slot == slot && $0.status != .skipped }
        if let recipeID = w.recipeID, existing?.dishes.contains(where: { $0.recipeID == recipeID }) == true {
            showToast(L("「\(name)」已经在\(label)里了"), symbol: "info.circle")
            return false
        }
        let dish = MenuEntry(recipeID: w.recipeID, text: w.text, meal: slot, proposedBy: w.proposedBy,
                             proposedAt: w.createdAt, origin: .plan, reactions: w.reactions,
                             lastCookedOn: w.lastCookedOn, lastCookedKnown: w.lastCookedKnown)
        let newMeal = existing == nil ? PlannedMeal(day: day, slot: slot, createdBy: meID, dishes: [dish]) : nil
        let mealID = existing?.id ?? newMeal!.id
        let ok = changeMeals("排进餐计划", toast: L("已排进\(label)"), {
            self.applyWishPlan(w, dish: dish, into: mealID, newMeal: newMeal)
            self.log(L("把想吃的「\(name)」排进了\(label)"), symbol: "calendar.badge.plus")
        // 新的一顿：没排成时，后面往这顿里加菜、排别的想吃都依赖它，失败记在这顿上，横幅保留这次的「重试」
        }, label: L("把「\(name)」排进\(label)"), creating: newMeal != nil ? mealID : dish.id) { client, store in
            // 上次没排成、已经放回清单：点了重试，先在本机再排一次
            if store.wishes.contains(where: { $0.id == w.id }) { store.applyWishPlan(w, dish: dish, into: mealID, newMeal: newMeal) }
            let planned: API.Wish
            do {
                guard let wb = store.backendID(w.id, .wish) else { throw SyncError.notSynced(w.id, name) }
                if newMeal == nil {
                    guard let m = store.backendID(mealID, .meal) else { throw SyncError.notSynced(mealID, label) }
                    // 做完的饭又加一道：服务器在排进去的同时改回「打算做」（#284），没排成就还是做完，这里不单独改状态
                    planned = try await client.planWish(wb, API.WishPlan(mealId: m))
                } else {
                    planned = try await client.planWish(wb, API.WishPlan(date: APIDate.string(day), slot: slot.serverValue))
                }
                store.mealsAwaitingCreate.remove(mealID)
            } catch {
                store.mealsAwaitingCreate.remove(mealID)
                guard store.usesServer(client), !(error is CancellationError) else { throw error }
                // 没排成：本机退回去（想吃放回清单，菜从那顿拿掉），横幅上点重试再排
                store.undoWishPlan(w, dish: dish, from: mealID, newMeal: newMeal != nil)
                if case APIError.server(_, let code, _) = error, ["wish_not_open", "wish_not_found"].contains(code) {
                    store.wishHandledElsewhere(w.id, name: name)
                    return
                }
                throw error
            }
            store.pendingReopens[mealID] = nil   // 服务器已经把这顿改回「打算做」
            // 服务器上已经排好了。下面只是读回这顿饭、对上那道菜的 id；读不到不算失败，等刷新
            guard store.usesServer(client), !Task.isCancelled else { return }
            guard let m = planned.mealId else { store.refreshRequested = true; return }
            if newMeal != nil { store.createdIDs[mealID] = m }
            let known = Set(store.plannedMeal(mealID)?.dishes.compactMap { store.backendID($0.id, .mealEntry) } ?? [])
            guard let fresh = try? await client.meal(m) else { store.refreshRequested = true; return }
            guard store.usesServer(client), !Task.isCancelled else { return }
            // 新加的那道：这顿里本机还不认识的、排在最后的（家人同时加的菜不会被认错）
            if let created = fresh.entries.filter({ !known.contains($0.id) }).max(by: { $0.position < $1.position }) {
                store.createdIDs[dish.id] = created.id
                store.learnLastCooked(dish.id, from: created)
            }
        }
        if ok && server != nil && newMeal != nil { mealsAwaitingCreate.insert(mealID) }
        return ok
    }

    /// 本机：想吃从清单拿掉，那道菜放进那顿饭（新的一顿就整顿加上）
    func applyWishPlan(_ w: MealWish, dish: MenuEntry, into mealID: UUID, newMeal: PlannedMeal?) {
        wishes.removeAll { $0.id == w.id }
        if let i = meals.firstIndex(where: { $0.id == mealID }) {
            guard !meals[i].dishes.contains(where: { $0.id == dish.id }) else { return }
            if meals[i].status == .done {
                pendingReopens[mealID] = PendingReopen(original: Set(meals[i].dishes.map(\.id)), waiting: [])
                meals[i].status = .planned
            }
            pendingReopens[mealID]?.waiting.insert(dish.id)
            meals[i].dishes.append(dish)
        } else if let newMeal {
            meals.append(newMeal)
            if server != nil { mealsAwaitingCreate.insert(mealID) }
        }
    }

    /// 服务器没排成：退回排之前的样子
    func undoWishPlan(_ w: MealWish, dish: MenuEntry, from mealID: UUID, newMeal: Bool) {
        if let i = meals.firstIndex(where: { $0.id == mealID }) {
            meals[i].dishes.removeAll { $0.id == dish.id }
            // 本来是做完的：连着排的几条都没排成才退回做完。这期间又往里加了别的菜，就还是打算做
            pendingReopens[mealID]?.waiting.remove(dish.id)
            if let p = pendingReopens[mealID], p.waiting.isEmpty {
                if Set(meals[i].dishes.map(\.id)).isSubset(of: p.original) { meals[i].status = .done }
                pendingReopens[mealID] = nil
            }
            if newMeal && meals[i].dishes.isEmpty { meals.remove(at: i) }
        }
        // 想吃本身没建成（排在它后面的这次排餐也就没发）：不放回来，否则留下一条只在本机的想吃
        if backendID(w.id, .wish) != nil, !wishes.contains(where: { $0.id == w.id }) { wishes.append(w) }
    }

    /// 家人已经处理了这条（排进餐计划或不采纳）：本机拿掉，刷新一次看它现在在哪
    func wishHandledElsewhere(_ id: UUID, name: String) {
        wishes.removeAll { $0.id == id }
        showToast(L("「\(name)」已经被家人排进餐计划或不采纳了"), symbol: "info.circle")
        refreshRequested = true
    }

    // MARK: 从服务器读

    /// 服务器上的一条想吃 → App 里的
    func serverWish(_ w: API.Wish) -> MealWish? {
        guard w.status == "open" else { return nil }
        var reactions: [UUID: MenuReaction] = [:]
        for v in w.votes { reactions[RemoteID.uuid(.member, v.memberId)] = MenuReaction(serverValue: v.value) }
        return MealWish(id: RemoteID.uuid(.wish, w.id), recipeID: w.recipeId.map { RemoteID.uuid(.recipe, $0) },
                        text: w.recipeId == nil ? (w.text ?? w.title) : w.title,
                        day: APIDate.date(w.targetDate), slot: w.targetSlot.flatMap(MealSlot.init(serverValue:)),
                        proposedBy: RemoteID.uuid(.member, w.proposedByMemberId),
                        createdAt: APIDate.timestamp(w.createdAt) ?? .now, reactions: reactions,
                        lastCookedOn: w.recipeId == nil ? nil : w.lastCookedOn, lastCookedKnown: true)
    }

    /// 这台设备上提的想吃，建好后服务器给了 id：刷新时沿用本机的 id，开着的投票表才对得上
    func keepingLocalWishIDs(_ incoming: [MealWish]) -> [MealWish] {
        var ids: [Int: UUID] = [:]
        for w in wishes where RemoteID.backendID(w.id, as: .wish) == nil {
            if let b = createdIDs[w.id] { ids[b] = w.id }
        }
        return incoming.map { w in
            var w = w
            if let b = RemoteID.backendID(w.id, as: .wish), let local = ids[b] { w.id = local }
            return w
        }
    }
}
