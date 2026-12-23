import SwiftUI

// 餐计划（#115）。今日菜单 = 餐计划里今天的那几顿：首页还是原来的样子，日历按钮进餐计划页看过去、排以后。
//
// 写法和库存一样先改本机（界面马上有反应），连服务器时再把这一步排进写入队列（enqueue）。
// 排队的请求在真正发出时才查后端 id：刚在这台设备上建的一顿饭，要等前面「新建」的请求回来才有 id。
// 写失败时 enqueue 会提示、可重试，并从服务器重新拉一遍，本机不会和服务器分叉。
//
// 投票（#112）：只改「我」的那一票，PUT / DELETE /meals/{id}/entries/{entry}/vote，服务器按登录的账号记是谁投的。
// 做完和跳过的饭不能再投票（服务器回 meal_not_planned），界面上也不给投。

extension AppStore {

    // MARK: 读

    private var calendar: Calendar { .current }
    var today: Date { calendar.startOfDay(for: .now) }

    /// 今天的几顿（跳过的不算），按餐次排
    var todayMeals: [PlannedMeal] {
        meals.filter { calendar.isDate($0.day, inSameDayAs: .now) && $0.status != .skipped }
            .sorted { $0.slot < $1.slot }
    }

    /// 今日菜单上的菜（今天每顿饭的菜按餐次排在一起）
    var menu: [MenuEntry] { todayMeals.flatMap(\.dishes) }
    var activeMenu: [MenuEntry] { menu }

    /// 首页的餐次标签：三餐总在；下午茶、夜宵今天有安排才出现
    var todaySlots: [MealSlot] {
        let extra = todayMeals.map(\.slot).filter { !$0.isMain }
        return Array(Set(MealSlot.main + extra)).sorted()
    }

    /// 今天这一餐（同一餐有几顿时取第一顿：App 自己总是往已有的那顿里加菜）
    func todayMeal(_ slot: MealSlot) -> PlannedMeal? { todayMeals.first { $0.slot == slot } }

    /// 首页这一餐的「开始 / 继续做这顿饭」打开哪顿：做到一半的那顿；没有就第一顿还有菜要做的（同一餐有几顿、前一顿做完了时不会打开做完的那顿）
    func todayMealToCook(_ slot: MealSlot) -> PlannedMeal? {
        let inSlot = todayMeals.filter { $0.slot == slot }
        return inSlot.first { cookSession(forMeal: $0.id) != nil }
            ?? inSlot.first { $0.isPlanned && !$0.cookableDishes.isEmpty }
    }

    func plannedMeal(_ id: UUID) -> PlannedMeal? { meals.first { $0.id == id } }

    /// 今天这一餐里的这道菜谱（同一餐有几顿时都看）
    func todayDish(_ recipeID: UUID, in slot: MealSlot) -> MenuEntry? {
        todayMeals.filter { $0.slot == slot }.flatMap(\.dishes).first { $0.recipeID == recipeID }
    }

    /// 这道菜在哪顿饭里
    func mealContaining(_ entryID: UUID) -> PlannedMeal? {
        meals.first { $0.dishes.contains { $0.id == entryID } }
    }

    func dish(_ entryID: UUID) -> MenuEntry? { mealContaining(entryID)?.dishes.first { $0.id == entryID } }

    /// 菜名：菜谱用当前名字；菜谱找不到时用服务器给的名字；自由文本就是那句话
    func dishTitle(_ entry: MenuEntry) -> String {
        if let id = entry.recipeID, let r = recipe(id) { return r.name }
        return entry.text ?? ""
    }

    func isOnMenu(_ recipeID: UUID) -> Bool { menu.contains { $0.recipeID == recipeID } }
    func meal(of recipeID: UUID) -> MealSlot? { menu.first { $0.recipeID == recipeID }?.meal }
    func activeEntry(for recipeID: UUID) -> MenuEntry? { menu.first { $0.recipeID == recipeID } }

    /// 有菜的餐次（今天）
    var menuByMeal: [(meal: MealSlot, entries: [MenuEntry])] {
        todaySlots.compactMap { m in
            let e = menu.filter { $0.meal == m }
            return e.isEmpty ? nil : (m, e)
        }
    }

    /// 某一天的几顿饭，按餐次排
    func meals(on day: Date) -> [PlannedMeal] {
        meals.filter { calendar.isDate($0.day, inSameDayAs: day) }.sorted { ($0.slot, $0.id.uuidString) < ($1.slot, $1.id.uuidString) }
    }

    /// 今天以前还没做的（餐计划页放在最上面）
    var unfinishedEarlierMeals: [PlannedMeal] {
        meals.filter { $0.isPlanned && $0.day < today }.sorted { ($0.day, $0.slot) < ($1.day, $1.slot) }
    }

    /// 从 start 起的 7 天，每天一组（没有安排的日子也在，好往里加）
    func planWeek(from start: Date) -> [(day: Date, meals: [PlannedMeal])] {
        let first = calendar.startOfDay(for: start)
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }.map { ($0, meals(on: $0)) }
    }

    // MARK: 今日菜单上的操作（首页、菜谱页）

    /// 「今天做什么」那颗加号/勾：没加就加；加过了再点就从今天的菜单拿掉
    func toggleMenu(_ recipeID: UUID, origin: MenuOrigin) {
        guard let e = activeEntry(for: recipeID) else { requestAddToMenu(recipeID, origin: origin); return }
        let name = recipe(recipeID)?.name ?? ""
        if e.isCooked { showToast(L("「\(name)」已经做好了"), symbol: "info.circle"); return }
        removeDish(e.id)
    }

    /// 加入餐计划：先选哪天、哪一餐（统一走 AddToMenuSheet）
    func requestAddToMenu(_ recipeID: UUID, origin: MenuOrigin) {
        sheet = .addToMenu(recipeID, origin)
    }

    /// 把一道菜谱加到某天的某一餐（默认今天）
    func propose(_ recipeID: UUID, origin: MenuOrigin, meal slot: MealSlot = .suggested(), day: Date = .now) {
        guard let r = recipe(recipeID) else { return }
        addDish(recipeID: r.id, text: nil, day: day, slot: slot, origin: origin)
    }

    /// 点投票：没投 → 投上；点同一个 → 撤回；点别的 → 改成那个
    func react(_ entryID: UUID, _ r: MenuReaction) {
        guard let meal = mealContaining(entryID) else { return }
        guard meal.isPlanned else {
            showToast(meal.status == .done ? L("这顿饭做完了，不用再投票") : L("这顿饭跳过了，不用再投票"), symbol: "info.circle")
            return
        }
        guard let mi = meals.firstIndex(where: { $0.id == meal.id }),
              let di = meals[mi].dishes.firstIndex(where: { $0.id == entryID }) else { return }
        let me = meID
        let value: MenuReaction? = meals[mi].dishes[di].reactions[me] == r ? nil : r
        let mealID = meal.id
        changeMeals("投票", toast: nil, {
            self.meals[mi].dishes[di].reactions[me] = value
        }, label: L("投票")) { client, store in
            let name = store.dish(entryID).map(store.dishTitle) ?? ""
            guard let m = store.backendID(mealID, .meal) else { throw SyncError.notSynced(mealID, name) }
            guard let e = store.backendID(entryID, .mealEntry) else { throw SyncError.notSynced(entryID, name) }
            try await client.voteMealEntry(m, e, value?.serverValue)
        }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    // MARK: 餐计划上的操作

    /// 加一道菜：这一天这一餐已有（没跳过的）那顿就加进去，没有就新建一顿
    @discardableResult
    func addDish(recipeID: UUID?, text: String?, day: Date, slot: MealSlot, origin: MenuOrigin = .plan) -> Bool {
        let cleanText = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard recipeID != nil || cleanText?.isEmpty == false else { return false }
        let name = recipeID.flatMap { recipe($0)?.name } ?? cleanText ?? ""
        let label = mealLabel(day, slot)
        if let existing = meals.first(where: { calendar.isDate($0.day, inSameDayAs: day) && $0.slot == slot && $0.status != .skipped }) {
            if let recipeID, existing.dishes.contains(where: { $0.recipeID == recipeID }) {
                showToast(L("「\(name)」已经在\(label)里了"), symbol: "info.circle")
                return false
            }
            let dish = MenuEntry(recipeID: recipeID, text: recipeID == nil ? cleanText : nil, meal: slot,
                                 proposedBy: meID, origin: origin)
            let mealID = existing.id
            return changeMeals("加入餐计划", toast: L("已加入\(label)，全家可见"), {
                guard let i = self.meals.firstIndex(where: { $0.id == mealID }) else { return }
                self.meals[i].dishes.append(dish)
                if self.meals[i].status == .done { self.meals[i].status = .planned }
                self.log(L("提议\(label)吃「\(name)」"), symbol: "fork.knife")
            }, label: L("加入「\(name)」"), creating: dish.id) { client, store in
                guard let m = store.backendID(mealID, .meal) else { throw SyncError.notSynced(mealID, label) }
                let input = try store.entryInput(dish)
                let updated = try await client.addMealEntry(m, input)
                guard store.usesServer(client), !Task.isCancelled else { return }
                if let created = updated.entries.max(by: { $0.position < $1.position }) {
                    store.createdIDs[dish.id] = created.id
                    store.learnLastCooked(dish.id, from: created)
                }
                // 做完的饭又加了一道：服务器不会自己改回去，这里一起改回「打算做」
                if updated.status == "done" { _ = try await client.setMealStatus(m, "planned") }
            }
        }
        let dish = MenuEntry(recipeID: recipeID, text: recipeID == nil ? cleanText : nil, meal: slot, proposedBy: meID, origin: origin)
        return createMeal(day: day, slot: slot, dishes: [dish], note: "", toast: L("已加入\(label)，全家可见"),
                          logText: L("提议\(label)吃「\(name)」"))
    }

    /// 新建一顿饭。连服务器时，「新建」排队期间这顿饭先显示在本机；没建成就从本机拿掉（横幅上点重试再放回来、再建一次），
    /// 不会留下一顿只在这台设备上、往里加菜都会失败的饭
    @discardableResult
    func createMeal(day: Date, slot: MealSlot, dishes: [MenuEntry], note: String, toast: String? = nil, logText: String? = nil) -> Bool {
        let meal = PlannedMeal(day: day, slot: slot, note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                               createdBy: meID, dishes: dishes)
        let label = mealLabel(day, slot)
        let ok = changeMeals("安排一顿饭", toast: toast ?? L("已安排\(label)"), {
            self.meals.append(meal)
            self.log(logText ?? L("安排了\(label)"), symbol: "calendar.badge.plus")
        }, label: L("安排\(label)"), creating: meal.id) { client, store in
            guard store.backendID(meal.id, .meal) == nil else { return }
            if !store.meals.contains(where: { $0.id == meal.id }) {
                store.meals.append(meal)   // 点了重试：放回来
                store.mealsAwaitingCreate.insert(meal.id)
            }
            do {
                let body = API.MealCreate(date: APIDate.string(meal.day), slot: meal.slot.serverValue,
                                          note: meal.note.isEmpty ? nil : meal.note,
                                          entries: try meal.dishes.map(store.entryInput))
                let created = try await client.createMeal(body)
                store.mealsAwaitingCreate.remove(meal.id)
                guard store.usesServer(client), !Task.isCancelled else { return }
                store.createdIDs[meal.id] = created.id
                for (dish, entry) in zip(meal.dishes, created.entries.sorted { $0.position < $1.position }) {
                    store.createdIDs[dish.id] = entry.id
                    store.learnLastCooked(dish.id, from: entry)
                }
            } catch {
                store.mealsAwaitingCreate.remove(meal.id)
                if store.usesServer(client), !(error is CancellationError) {
                    store.meals.removeAll { $0.id == meal.id }
                }
                throw error
            }
        }
        if ok && server != nil { mealsAwaitingCreate.insert(meal.id) }
        return ok
    }

    /// 拿掉最后一道菜时，由服务器在同一次写入中判断是否清理空餐。
    func removeDish(_ entryID: UUID) {
        guard let meal = mealContaining(entryID), let dish = meal.dishes.first(where: { $0.id == entryID }) else { return }
        let name = dishTitle(dish)
        let mealID = meal.id
        let isLastDish = meal.dishes.count == 1
        let dropsMeal = isLastDish && meal.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var remainingMeal = meal
        remainingMeal.dishes.removeAll { $0.id == entryID }
        let optimisticMeal = dropsMeal ? nil : remainingMeal
        let ok = changeMeals("拿掉一道菜", toast: nil, {
            guard let i = self.meals.firstIndex(where: { $0.id == mealID }) else { return }
            if let optimisticMeal { self.meals[i] = optimisticMeal } else { self.meals.remove(at: i) }
        }, label: L("拿掉「\(name)」")) { client, store in
            guard let m = store.backendID(mealID, .meal) else { return }   // 还没上传过：服务器上本来就没有
            let fresh: API.Meal?
            do {
                // 这道菜已被别人拿掉时，最后一道菜仍需重新读餐。
                do {
                    if let e = store.backendID(entryID, .mealEntry) {
                        try await client.deleteMealEntry(m, e, deleteEmptyMeal: isLastDish)
                    }
                } catch APIError.server(404, "meal_entry_not_found", _) {}
                guard isLastDish else { return }
                do {
                    fresh = try await client.meal(m)
                } catch APIError.server(404, nil, _) {
                    fresh = nil
                }
            } catch APIError.server(404, "meal_not_found", _) {
                guard isLastDish else { return }
                fresh = nil
            }
            guard store.usesServer(client), !Task.isCancelled else { return }
            let index = store.meals.firstIndex { store.backendID($0.id, .meal) == m }
            // 保留这次删除排队后本机对同一顿饭做出的修改。
            guard index.map({ store.meals[$0] }) == optimisticMeal else { return }
            if let fresh, !fresh.entries.isEmpty
                || !(fresh.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let incoming = store.serverMeal(fresh), var kept = store.keepingLocalIDs([incoming]).first {
                kept.id = mealID
                if let index { store.meals[index] = kept } else { store.meals.append(kept) }
            } else if let index {
                store.meals.remove(at: index)
            }
        }
        guard ok else { return }
        // 撤销 = 按原来的哪天哪一餐再加回去（服务器上是一道新的菜，投票不会跟回来）
        showSaveToast(L("已从\(meal.slot.title)拿掉「\(name)」"), symbol: "minus.circle", action: ToastAction(label: L("撤销")) { [weak self] in
            self?.addDish(recipeID: dish.recipeID, text: dish.text, day: meal.day, slot: meal.slot, origin: dish.origin)
        })
    }

    /// 改日期或餐次
    func moveMeal(_ id: UUID, to day: Date, slot: MealSlot) {
        guard let meal = plannedMeal(id) else { return }
        let newDay = calendar.startOfDay(for: day)
        guard !calendar.isDate(meal.day, inSameDayAs: newDay) || meal.slot != slot else { return }
        let label = mealLabel(newDay, slot)
        changeMeals("改餐计划", toast: L("已改到\(label)"), {
            guard let i = self.meals.firstIndex(where: { $0.id == id }) else { return }
            self.meals[i].day = newDay
            self.meals[i].slot = slot
            for d in self.meals[i].dishes.indices { self.meals[i].dishes[d].meal = slot }
        }, label: L("改到\(label)")) { client, store in
            guard let m = store.backendID(id, .meal) else { throw SyncError.notSynced(id, label) }
            _ = try await client.updateMeal(m, API.MealUpdate(date: APIDate.string(newDay), slot: slot.serverValue))
        }
    }

    func setMealNote(_ id: UUID, _ note: String) {
        let clean = String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard let meal = plannedMeal(id), meal.note != clean else { return }
        changeMeals("写备注", toast: clean.isEmpty ? L("已删掉备注") : L("已保存备注"), {
            guard let i = self.meals.firstIndex(where: { $0.id == id }) else { return }
            self.meals[i].note = clean
        }, label: L("保存备注")) { client, store in
            guard let m = store.backendID(id, .meal) else { throw SyncError.notSynced(id, meal.slot.title) }
            _ = try await client.updateMeal(m, API.MealUpdate(note: clean))
        }
    }

    /// 跳过这顿 / 恢复成打算做
    func setMealSkipped(_ id: UUID, _ skipped: Bool) {
        guard let meal = plannedMeal(id) else { return }
        let status: PlannedMeal.Status = skipped ? .skipped : .planned
        guard meal.status != status else { return }
        let label = mealLabel(meal.day, meal.slot)
        changeMeals(skipped ? "跳过这顿" : "恢复这顿", toast: skipped ? L("\(label)跳过了") : L("\(label)恢复了"), {
            guard let i = self.meals.firstIndex(where: { $0.id == id }) else { return }
            self.meals[i].status = status
        }, label: skipped ? L("跳过\(label)") : L("恢复\(label)")) { client, store in
            guard let m = store.backendID(id, .meal) else { throw SyncError.notSynced(id, label) }
            _ = try await client.setMealStatus(m, status.rawValue)
        }
    }

    func deleteMeal(_ id: UUID) {
        guard let meal = plannedMeal(id) else { return }
        let label = mealLabel(meal.day, meal.slot)
        changeMeals("删除这顿饭", toast: restorableHint.map { L("已删除\(label)。\($0)") } ?? L("已删除\(label)"), {
            self.meals.removeAll { $0.id == id }
        }, label: L("删除\(label)")) { client, store in
            guard let m = store.backendID(id, .meal) else { return }
            try await client.deleteMeal(m)
        }
    }

    /// 调整菜的顺序（ids 是这顿饭全部菜的新顺序）
    func reorderDishes(_ id: UUID, _ ids: [UUID]) {
        guard let meal = plannedMeal(id), Set(ids) == Set(meal.dishes.map(\.id)), ids != meal.dishes.map(\.id) else { return }
        changeMeals("调整顺序", toast: nil, {
            guard let i = self.meals.firstIndex(where: { $0.id == id }) else { return }
            let byID = Dictionary(uniqueKeysWithValues: self.meals[i].dishes.map { ($0.id, $0) })
            self.meals[i].dishes = ids.compactMap { byID[$0] }
        }, label: L("调整顺序")) { client, store in
            guard let m = store.backendID(id, .meal) else { throw SyncError.notSynced(id, meal.slot.title) }
            let entries = try ids.map { dishID -> Int in
                guard let e = store.backendID(dishID, .mealEntry) else { throw SyncError.notSynced(dishID, meal.slot.title) }
                return e
            }
            _ = try await client.orderMealEntries(m, entries)
        }
    }

    /// 复制到当前账号的另一个空间（#208）。打算做的复制过去还是打算做，做过的还是做过
    @MainActor
    func copyMeal(_ id: UUID, to space: API.Space) async {
        guard let client = server, let meal = plannedMeal(id) else { return }
        await waitForPendingWrites()
        guard usesServer(client) else { return }
        guard let backend = backendID(id, .meal) else {
            showToast(L("这顿饭还没存到服务器，稍后再试"), symbol: "wifi.exclamationmark", error: true)
            return
        }
        do {
            _ = try await client.copyMeal(backend, to: space.id, status: meal.status.rawValue)
            showToast(L("已复制到「\(space.name)」"), symbol: "doc.on.doc")
        } catch APIError.sessionInvalid {
            // handleSessionInvalid 已经回到登录页
        } catch {
            showToast(L("没能复制：\(error.localizedDescription)"), symbol: "exclamationmark.triangle", error: true)
        }
    }

    // MARK: 从服务器读

    /// 餐计划页翻到某 7 天：连服务器时读这 7 天（已读过的不重复读）。返回 false = 没读成
    @MainActor
    @discardableResult
    func loadMealWeek(_ start: Date) async -> Bool {
        let first = calendar.startOfDay(for: start)
        guard let client = server else { loadedMealWeeks.insert(first); return true }
        guard !loadedMealWeeks.contains(first),
              let last = calendar.date(byAdding: .day, value: 6, to: first) else { return true }
        do {
            let list = try await client.meals(from: APIDate.string(first), to: APIDate.string(last))
            guard usesServer(client), !Task.isCancelled else { return false }
            mergeServerMeals(list, from: first, through: last)
            loadedMealWeeks.insert(first)
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard usesServer(client) else { return false }
            showToast(L("餐计划没读出来：\(error.localizedDescription)"), symbol: "exclamationmark.triangle", error: true)
            return false
        }
    }

    /// 用服务器上这段日子的饭替换本机的（这台设备刚建、还没传上去的留着）
    @MainActor
    func mergeServerMeals(_ list: [API.Meal], from first: Date, through last: Date) {
        let incoming = keepingLocalIDs(list.compactMap(serverMeal))
        let ids = Set(incoming.map(\.id))
        meals.removeAll { m in
            ids.contains(m.id) || (m.day >= first && m.day <= last && backendID(m.id, .meal) != nil)
        }
        meals += incoming
    }

    /// 服务器上读来的饭，接上这台设备上的状态：
    /// - 这台设备上建的饭和菜，建好后服务器给了 id（记在 createdIDs）。刷新时沿用本机的 id，
    ///   做饭进度、开着的投票表等拿着本机 id 的地方才对得上
    /// - 正在做的那顿里已经点了「做好了」的菜，保持做好了
    func keepingLocalIDs(_ incoming: [PlannedMeal]) -> [PlannedMeal] {
        var mealIDs: [Int: UUID] = [:], dishIDs: [Int: UUID] = [:]
        for m in meals {
            if RemoteID.backendID(m.id, as: .meal) == nil, let b = createdIDs[m.id] { mealIDs[b] = m.id }
            for d in m.dishes where RemoteID.backendID(d.id, as: .mealEntry) == nil {
                if let b = createdIDs[d.id] { dishIDs[b] = d.id }
            }
        }
        // 做饭进度里已经做好的菜：没扣库存时服务器上没有做饭记录，刷新后照样显示做好了
        var doneDishes: Set<UUID> = []
        for s in cookSessions {
            for (rid, eid) in zip(s.recipeIDs, s.entryIDs) where s.done.contains(rid) { if let eid { doneDishes.insert(eid) } }
        }
        return incoming.map { m in
            var m = m
            if let b = RemoteID.backendID(m.id, as: .meal), let local = mealIDs[b] { m.id = local }
            for i in m.dishes.indices {
                if let b = RemoteID.backendID(m.dishes[i].id, as: .mealEntry), let local = dishIDs[b] { m.dishes[i].id = local }
                if doneDishes.contains(m.dishes[i].id), !m.dishes[i].isCooked { m.dishes[i].status = .cooked(by: nil, at: m.day) }
            }
            return m
        }
    }

    /// 服务器上的一顿饭 → App 里的。菜的「做好了」：这顿饭做完了，或者这道菜在这顿饭里做过（做饭时带了 meal_id）
    func serverMeal(_ m: API.Meal) -> PlannedMeal? {
        guard let slot = MealSlot(serverValue: m.slot), let day = APIDate.date(m.date) else { return nil }
        let status = PlannedMeal.Status(rawValue: m.status) ?? .planned
        let creator = m.createdByMemberId.map { RemoteID.uuid(.member, $0) }
        let dishes = m.entries.sorted { $0.position < $1.position }.map { e -> MenuEntry in
            var reactions: [UUID: MenuReaction] = [:]
            for v in e.votes { reactions[RemoteID.uuid(.member, v.memberId)] = MenuReaction(serverValue: v.value) }
            // last_cooked_on 是菜谱的，不是这顿饭的：中午做过的米饭，晚饭里的那份还没做
            let cooked = status == .done || (e.recipeId != nil && e.cooked == true)
            return MenuEntry(id: RemoteID.uuid(.mealEntry, e.id), recipeID: e.recipeId.map { RemoteID.uuid(.recipe, $0) },
                             text: e.recipeId == nil ? (e.text ?? e.title) : e.title, meal: slot, proposedBy: creator,
                             proposedAt: day, origin: .plan, status: cooked ? .cooked(by: nil, at: day) : .proposed,
                             reactions: reactions, lastCookedOn: e.recipeId == nil ? nil : e.lastCookedOn, lastCookedKnown: true)
        }
        return PlannedMeal(id: RemoteID.uuid(.meal, m.id), day: day, slot: slot, status: status, note: m.note ?? "",
                           createdBy: creator, dishes: dishes)
    }

    // MARK: 做饭

    /// 一道菜做好了：这顿饭里标做好；菜谱都做好了，这顿饭记成做完
    func markMealDishCooked(_ entryID: UUID) {
        guard let mi = meals.firstIndex(where: { $0.dishes.contains { $0.id == entryID } }),
              let di = meals[mi].dishes.firstIndex(where: { $0.id == entryID }) else { return }
        meals[mi].dishes[di].status = .cooked(by: meID, at: .now)
        let meal = meals[mi]
        guard meal.isPlanned, meal.dishes.filter({ !$0.isFreeText }).allSatisfy(\.isCooked) else { return }
        meals[mi].status = .done
        let id = meal.id
        if server != nil {
            MainActor.assumeIsolated {
                enqueue(L("记下\(meal.slot.title)做完了")) { client, store in
                    guard let m = store.backendID(id, .meal) else { return }
                    _ = try await client.setMealStatus(m, "done")
                }
            }
        }
    }

    // MARK: 工具

    /// 截图演示用：今天第一顿还有菜没做的饭
    var demoCookMeal: UUID? { todayMeals.first { $0.isPlanned && !$0.cookableDishes.isEmpty }?.id }


    /// 「今天」「明天」「12月15日」
    func dayLabel(_ day: Date) -> String {
        if calendar.isDateInToday(day) { return L("今天") }
        if calendar.isDateInTomorrow(day) { return L("明天") }
        if calendar.isDateInYesterday(day) { return L("昨天") }
        return day.formatted(.dateTime.month().day())
    }

    /// 「今天午餐」「12月15日晚餐」：英文是 Lunch today，词序交给翻译
    func mealLabel(_ day: Date, _ slot: MealSlot) -> String { L("\(dayLabel(day))\(slot.title)") }

    func entryInput(_ dish: MenuEntry) throws -> API.MealEntryInput {
        if let rid = dish.recipeID {
            guard let backend = backendID(rid, .recipe) else { throw SyncError.notSynced(rid, dishTitle(dish)) }
            return API.MealEntryInput(recipeId: backend)
        }
        return API.MealEntryInput(text: String((dish.text ?? "").prefix(100)))
    }

    /// 先在本机改（走 commit：断网演示、切换空间时照样拦下），连服务器时再把这一步排进写入队列
    @discardableResult
    func changeMeals(_ what: String, toast: String?, _ change: @escaping () -> Void, label: String, creating: UUID? = nil,
                     remote: @escaping @MainActor (APIClient, AppStore) async throws -> Void) -> Bool {
        guard commit(what, toast: isServerMode ? nil : toast, change) else { return false }
        // creating：新建的饭或菜。它没建成时，依赖它的后续改动保留它原来的「重试」
        if server != nil {
            MainActor.assumeIsolated { enqueue(label, creating: creating, remote) }
            if let toast { showSaveToast(toast) }
        }
        return true
    }
}
