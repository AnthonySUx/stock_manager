import SwiftUI

// 连服务器时把改动写回服务器。
//
// 做法：commit() 先在本机改（界面马上有反应），再比较改动前后的库存和购物清单，
// 把差异变成一串 API 请求，按顺序排队发出。某个请求失败：横幅说明原因、可以重试，
// 并从服务器重新拉一遍，让本机和服务器重新一致，不会悄悄分叉。
//
// 接上的：库存和购物清单（#122 的库存、补货部分，#142 的差额处理）、做饭扣库存（/recipes/{id}/cook）、
// 自建菜谱的新建 / 修改 / 删除。改设置、改成员在后面的步骤接。
//
// 发之前先检查（preflight）：分类不对、详情没加载、导入的菜谱不能改等问题，在本机改动生效前就拦下，
// 表单保持打开并说明原因，不会出现「本机改了、服务器拒了、刷新后又没了」。

extension AppStore {

    /// 已经能写回服务器的写操作（commit 的名字）
    static let syncedWrites: Set<String> = [
        "添加库存", "修改库存", "购物计划优先", "删除", "改保质期", "消耗", "合并库存", "AI 入库",
        "加入购物清单", "加购物项", "购物项", "勾选", "移回待买", "入库", "补登", "调整数量", "部分购买",
        "撤销", "开始做饭", "加一道菜", "食材用掉了", "菜谱", "保存菜谱", "删除菜谱",
        "提醒设置", "时区", "添加厨具", "删除厨具", "厨具", "添加成员", "移除成员", "资料",
        "位置改名", "删除位置",
    ]

    static func isSyncedWrite(_ what: String) -> Bool {
        syncedWrites.contains(what) || what.hasPrefix("扔掉 ")
    }

    struct SyncSnapshot {
        let items: [InventoryItem]
        let shopping: [ShoppingItem]
        let recipes: [Recipe]
        let recipeListLocale: String?
        let recipeLocaleRevision: Int
        let members: [Member]
        let expiringDays: Int
        let timezoneCity: String
        let cookware: [Cookware]
        let familyMemberIDs: [UUID]
    }

    func syncSnapshot() -> SyncSnapshot {
        SyncSnapshot(items: items, shopping: shopping, recipes: recipes, recipeListLocale: recipeListLocale,
                     recipeLocaleRevision: recipeLocaleRevision, members: members,
                     expiringDays: expiringDays, timezoneCity: timezoneCity, cookware: cookware,
                     familyMemberIDs: family?.memberIDs ?? [])
    }

    /// preflight 没通过时把本机改动撤回
    func restore(_ s: SyncSnapshot) {
        items = s.items
        shopping = s.shopping
        if s.recipeLocaleRevision == recipeLocaleRevision, s.recipeListLocale == recipeListLocale {
            recipes = s.recipes
        }
        members = s.members
        family?.memberIDs = s.familyMemberIDs
        expiringDays = s.expiringDays
        timezoneCity = s.timezoneCity
        cookware = s.cookware
    }

    /// 本机 id → 后端 id：服务器来的用 RemoteID 反查；这台设备新建的，建好后记在 createdIDs 里
    func backendID(_ id: UUID, _ kind: RemoteID.Kind) -> Int? {
        RemoteID.backendID(id, as: kind) ?? createdIDs[id]
    }

    // MARK: 比较改动 → 请求

    /// commit 改完之后调用：先检查能不能写，能写就算出差异排队写回服务器。
    /// 返回 nil = 已排队；返回一句话 = 写不了的原因（调用方撤回本机改动并提示）
    @MainActor
    func pushChanges(since before: SyncSnapshot, what: String) -> String? {
        guard server != nil else { return nil }
        let mapper = RemoteMapper(members: members, actingMemberID: meID)
        if let problem = preflight(since: before, mapper: mapper) { return problem }
        var needsRefresh = false

        let oldItems = Dictionary(uniqueKeysWithValues: before.items.map { ($0.id, $0) })
        let newItems = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let oldShop = Dictionary(uniqueKeysWithValues: before.shopping.map { ($0.id, $0) })

        // /done 已同时创建独立批次和保留的差额，不能再次提交。
        var stockedRows = Set<UUID>()
        var stockedItems = Set<UUID>()
        var remainders = Set<UUID>()
        for s in shopping {
            guard let old = oldShop[s.id], s.stockedQty > old.stockedQty + 0.0001 else { continue }
            let qty = s.stockedQty - old.stockedQty
            stockedRows.insert(s.id)
            // 差额：清单原计划还没入库的部分比这次少
            let expected = s.stockInExpectation ?? old.restockExpectation
            let planned = expected.quantity
            let short = planned.map { qty + 0.0001 < $0 } ?? false
            let keep = s.remainderID != nil || !s.isDone
            if let remainder = s.remainderID { remainders.insert(remainder) }
            let stockItem = s.stockedItemID.flatMap { newItems[$0] }
            if let stockItem { stockedItems.insert(stockItem.id) }
            let localID = s.id
            if s.offList {
                // 清单外补登的：服务器上没有对应补货项，直接建库存
                if var created = stockItem {
                    created.quantity = qty
                    enqueue(L("入库 \(s.name)")) { client, store in
                        let body = try mapper.itemCreate(created)
                        _ = try await client.createItem(body)
                    }
                }
            } else {
                let categoryID = stockItem?.subcategoryID.flatMap { backendID($0, .category) }
                    ?? s.linkedItemID.flatMap { id in item(id)?.subcategoryID }.flatMap { backendID($0, .category) }
                let unitToSet = expected.unit?.isEmpty != false && !s.unit.isEmpty ? s.unit : nil
                let body = API.RestockDone(
                    purchasedQuantity: qty,
                    expectedQuantityValue: expected.quantityField,
                    expectedQuantityUnit: unitToSet.map { .value($0) } ?? expected.unitField,
                    categoryId: categoryID,
                    location: stockItem?.location.isEmpty == false ? stockItem?.location : nil,
                    unopenedExpirationDate: APIDate.string(stockItem?.expiry),
                    remainingAction: short ? (s.stockInRemainingAction ?? (keep ? "keep" : "drop")) : nil)
                let remainderID = s.remainderID
                enqueue(L("入库 \(s.name)"), restockReview: true, creating: remainderID) { client, store in
                    guard let id = store.backendID(localID, .restock) else { throw SyncError.notSynced(localID, s.name) }
                    if let unitToSet {
                        do {
                            _ = try await client.updateRestock(id, .init(
                                expectedQuantityValue: expected.quantityField,
                                expectedQuantityUnit: expected.unitField, quantityUnit: .value(unitToSet)))
                        } catch APIError.server(409, "request_already_applied", _) {
                            // 单位已写入，继续完成同一次入库。
                        }
                    }
                    _ = try await client.completeRestock(id, body)
                    // 差额沿用同一后端行，队列里的下一次入库仍可用本机差额 ID。
                    if let remainderID, store.usesServer(client), !Task.isCancelled {
                        store.createdIDs[remainderID] = id
                    }
                }
            }
            needsRefresh = true
        }

        // 2. 库存
        var dependentRestockID: UUID?
        for (id, old) in oldItems where newItems[id] == nil {
            enqueue(L("删除 \(old.name)")) { client, store in
                guard let bid = store.backendID(id, .item) else { return }   // 还没上传过：服务器上本来就没有
                try await client.deleteItem(bid)
            }
        }
        for it in items {
            if let old = oldItems[it.id] {
                guard old != it else { continue }
                let localID = it.id
                if what != "修改库存", it.quantity < old.quantity - 0.0001, sameExceptQuantity(old, it) {
                    // 只少了数量 = 用掉了：走 consume，后端会记消耗、用完会标成已消耗
                    let request = API.ConsumeRequest(quantity: old.quantity - it.quantity, expectedQuantityUnit: old.unit)
                    let restock = what == "消耗" ? shopping.first {
                        oldShop[$0.id] == nil && $0.linkedItemID == localID && $0.source == .restock
                    } : nil
                    if let restock { dependentRestockID = restock.id }
                    let restockBody = restock.map(mapper.restockCreate)
                    enqueue(L("消耗 \(it.name)"), consuming: it.name, creating: restock?.id, cooking: what == "食材用掉了") { client, store in
                        do {
                            guard let bid = store.backendID(localID, .item) else { throw SyncError.notSynced(localID, it.name) }
                            do {
                                _ = try await client.consumeItem(bid, request)
                            } catch APIError.server(409, "request_already_applied", _) where restock != nil {
                                store.refreshRequested = true
                            }
                            guard let restock, var restockBody, store.usesServer(client) else { return }
                            try Task.checkCancellation()
                            restockBody.sourceItemId = bid
                            let created = try await client.createRestock(restockBody)
                            guard store.usesServer(client) else { return }
                            try Task.checkCancellation()
                            if client.retrying, store.shoppingItem(restock.id) == nil,
                               !store.shopping.contains(where: { store.backendID($0.id, .restock) == created.id }) {
                                store.shopping.insert(restock, at: 0)
                            }
                            store.rememberCreatedRestock(created, localID: restock.id)
                            store.log(L("把 \(restock.name) 加入了购物清单"), symbol: "cart.badge.plus")
                        } catch {
                            if let restock, store.usesServer(client) {
                                store.shopping.removeAll { $0.id == restock.id }
                            }
                            throw error
                        }
                    }
                } else {
                    let category = it.subcategoryID.flatMap { backendID($0, .category) }
                    let body = mapper.itemUpdate(it, from: old, categoryID: category)
                    let clear = it.quantity == 0 && old.quantity > 0
                    guard body != nil || clear else { continue }
                    let consumption = API.ConsumeRequest(quantity: old.quantity, expectedQuantityValue: old.quantity,
                                                         expectedQuantityUnit: it.unit)
                    let edit = QuantityEdit(name: it.name, quantity: clear ? nil : it.quantity, unit: it.unit,
                                            checkingUnit: body?.expectedQuantityUnit != nil)
                    enqueue(L("修改 \(it.name)"), edit: edit) { client, store in
                        guard let bid = store.backendID(localID, .item) else { throw SyncError.notSynced(localID, it.name) }
                        if let body {
                            do {
                                _ = try await client.updateItem(bid, body)
                            } catch APIError.server(409, "request_already_applied", _) where clear {
                                // 其他字段已保存，清零仍需继续扣减。
                            }
                        }
                        if clear { _ = try await client.consumeItem(bid, consumption) }
                    }
                }
            } else if !stockedItems.contains(it.id) {
                let local = it
                enqueue(L("添加 \(it.name)"), creating: local.id) { client, store in
                    let created = try await client.createItem(try mapper.itemCreate(local))
                    guard store.usesServer(client), !Task.isCancelled else { return }
                    store.createdIDs[local.id] = created.id
                }
            }
        }

        // 3. 购物清单
        let newShop = Dictionary(uniqueKeysWithValues: shopping.map { ($0.id, $0) })
        for (id, old) in oldShop where newShop[id] == nil {
            enqueue(L("删除 \(old.name)")) { client, store in
                guard let bid = store.backendID(id, .restock) else { return }
                try await client.deleteRestock(bid)
            }
        }
        for s in shopping {
            let localID = s.id
            guard let old = oldShop[s.id] else {
                // 新加的：清单外补登的只在本机；入库时「放回待买」的差额由后端自己留在原来那条上
                if s.offList || remainders.contains(s.id) || s.id == dependentRestockID { continue }
                let body = mapper.restockCreate(s)
                enqueue(L("加入 \(s.name)"), creating: localID) { client, store in
                    let created = try await client.createRestock(body)
                    guard store.usesServer(client), !Task.isCancelled else { return }
                    store.rememberCreatedRestock(created, localID: localID)
                }
                continue
            }
            if s.offList || stockedRows.contains(s.id) { continue }
            if s.name != old.name || s.quantity != old.quantity || s.unit != old.unit ||
                s.unitSource != old.unitSource || s.note != old.note {
                let body = mapper.restockUpdate(s, from: old)
                enqueue(L("修改 \(s.name)"), edit: .init(name: s.name, quantity: s.quantity, unit: s.unit)) { client, store in
                    guard let bid = store.backendID(localID, .restock) else { throw SyncError.notSynced(localID, s.name) }
                    _ = try await client.updateRestock(bid, body)
                }
            }
            if s.isDone != old.isDone {
                let checked = s.isDone
                enqueue(checked ? L("勾选 \(s.name)") : L("移回待买 \(s.name)")) { client, store in
                    guard let bid = store.backendID(localID, .restock) else { throw SyncError.notSynced(localID, s.name) }
                    _ = try await client.setShoppingChecked(bid, checked)
                }
            }
        }

        // 4. 菜谱（收藏另有 toggleFavoriteOnServer，这里不比较 favorite）
        let oldRecipes = Dictionary(uniqueKeysWithValues: before.recipes.map { ($0.id, $0) })
        let newRecipes = Dictionary(uniqueKeysWithValues: recipes.map { ($0.id, $0) })
        for (id, old) in oldRecipes where newRecipes[id] == nil {
            enqueue(L("删除菜谱「\(old.name)」")) { client, store in
                guard let bid = store.backendID(id, .recipe) else { return }
                try await client.deleteRecipe(bid)
            }
        }
        for r in recipes {
            let localID = r.id
            if let old = oldRecipes[r.id] {
                guard Self.recipeContentChanged(old, r) else { continue }
                let body = try! mapper.recipeWrite(r)   // preflight 已检查过
                enqueue(L("修改菜谱「\(r.name)」")) { client, store in
                    guard let bid = store.backendID(localID, .recipe) else { throw SyncError.notSynced(localID, r.name) }
                    _ = try await client.updateRecipe(bid, body)
                }
            } else {
                var body = try! mapper.recipeWrite(r)
                // AI 草稿没改过（分类可以选）：照草稿原文保存，带上 hash，后端记成 AI 草稿保存的
                if let d = r.aiDraft, Self.sameExceptCategory(d.content, r.content) {
                    var original = d.write
                    original.category = body.category
                    body = original
                }
                let forkOf = r.forkOf
                enqueue(L("保存菜谱「\(r.name)」"), creating: localID) { client, store in
                    let created: API.Recipe
                    if let src = forkOf, let srcID = store.backendID(src, .recipe) {
                        // 复刻：先让服务器复刻（记下 base_recipe_id），再把编辑过的内容写上去
                        let forked: API.Recipe
                        do {
                            forked = try await client.forkRecipe(srcID)
                        } catch APIError.server(409, "request_already_applied", _) {
                            throw SyncError.appliedWithoutID
                        }
                        guard store.usesServer(client), !Task.isCancelled else { return }
                        created = try await client.updateRecipe(forked.id, body)
                    } else {
                        created = try await client.createRecipe(body)
                    }
                    guard store.usesServer(client), !Task.isCancelled else { return }
                    store.createdIDs[localID] = created.id
                    store.recipeDetailsLoaded.insert(localID)
                }
            }
        }

        // 5. 设置：提醒天数、时区、厨具都在 PATCH /api/settings
        var settingsBody = API.SettingsUpdate()
        if expiringDays != before.expiringDays { settingsBody.expirationReminderDays = String(expiringDays) }
        if timezoneCity != before.timezoneCity, let zone = TimezoneCity.iana[timezoneCity] { settingsBody.defaultTimezone = zone }
        if cookware.map(\.name) != before.cookware.map(\.name) {
            settingsBody.kitchenEquipment = mapper.equipmentCodes(cookware)
            serverEquipmentConfigured = true   // 服务器保存厨具后就算设置过了
        }
        if settingsBody.expirationReminderDays != nil || settingsBody.defaultTimezone != nil || settingsBody.kitchenEquipment != nil {
            let body = settingsBody
            enqueue(L("保存设置")) { client, _ in _ = try await client.updateSettings(body) }
        }

        // 6. 成员：新建 / 改名改颜色 / 移除（服务器上是归档，过去的记录保留）
        let oldMembers = Dictionary(uniqueKeysWithValues: before.members.map { ($0.id, $0) })
        let activeIDs = Set(family?.memberIDs ?? [])
        for id in before.familyMemberIDs where !activeIDs.contains(id) {
            let old = oldMembers[id] ?? Member(name: "", emoji: "", colorHex: 0, email: "")
            enqueue(L("移除成员 \(old.name)")) { client, store in
                guard let bid = store.backendID(id, .member) else { return }
                _ = try await client.archiveMember(bid)
            }
        }
        for m in members where activeIDs.contains(m.id) {
            let localID = m.id
            if let old = oldMembers[m.id] {
                guard old.name != m.name || old.colorHex != m.colorHex else { continue }
                let body = API.MemberUpdate(name: m.name, color: RemoteMapper.colorString(m.colorHex))
                enqueue(L("修改成员 \(m.name)")) { client, store in
                    guard let bid = store.backendID(localID, .member) else { throw SyncError.notSynced(localID, m.name) }
                    _ = try await client.updateMember(bid, body)
                }
            } else {
                let body = API.MemberCreate(name: m.name, color: RemoteMapper.colorString(m.colorHex))
                enqueue(L("添加成员 \(m.name)"), creating: localID) { client, store in
                    let created = try await client.createMember(body)
                    guard store.usesServer(client), !Task.isCancelled else { return }
                    store.createdIDs[localID] = created.id
                }
            }
        }

        if needsRefresh {
            enqueue(L("刷新")) { _, store in await store.refreshFromServer() }
        }
        return nil
    }

    /// 写之前的检查：能在本机发现的问题，不等服务器拒
    @MainActor
    private func preflight(since before: SyncSnapshot, mapper: RemoteMapper) -> String? {
        let oldItems = Dictionary(uniqueKeysWithValues: before.items.map { ($0.id, $0) })
        for it in items where oldItems[it.id] == nil {
            // 新库存要有服务器认识的分类（入库由 /done 处理分类，这里只管直接新建的）
            let stockedIn = shopping.contains { !$0.offList && $0.stockedItemID == it.id }
            if it.subcategoryID.flatMap({ backendID($0, .category) }) == nil, !stockedIn {
                return L("「\(it.name)」还没选分类，服务器要求每件库存都有分类")
            }
        }
        // 厨具：服务器只记 13 种特殊厨具（#130 / #131），基础锅具默认每家都有
        let oldCookware = Set(before.cookware.map(\.name))
        for c in cookware where !oldCookware.contains(c.name) && EquipmentCatalog.code(forName: c.name) == nil {
            return L("「\(c.name)」是基础锅具，服务器默认每家都有，不用添加。服务器只记录烤箱、空气炸锅、蒸锅这类特殊厨具")
        }
        if timezoneCity != before.timezoneCity, TimezoneCity.iana[timezoneCity] == nil {
            return L("服务器还不认识「\(timezoneCity)」这个时区")
        }
        let oldRecipes = Dictionary(uniqueKeysWithValues: before.recipes.map { ($0.id, $0) })
        let newIDs = Set(recipes.map(\.id))
        for old in before.recipes where !newIDs.contains(old.id) && old.source == .howToCook {
            return L("「\(old.name)」是导入的菜谱，不能删除")
        }
        for r in recipes {
            if let old = oldRecipes[r.id] {
                guard Self.recipeContentChanged(old, r) else { continue }
                if old.source == .howToCook { return L("「\(r.name)」是导入的菜谱，不能直接改。可以「复刻一份我的版本」再改") }
            }
            if let problem = recipeWriteProblem(r) { return problem }
            do { _ = try mapper.recipeWrite(r) } catch { return error.localizedDescription }
        }
        return nil
    }

    /// 菜谱里会写到服务器的内容有没有变（收藏、封面照片、封面颜色只在本机或另有接口）
    static func recipeContentChanged(_ a: Recipe, _ b: Recipe) -> Bool {
        var x = a, y = b
        x.favorite = false; y.favorite = false
        x.photoFile = nil; y.photoFile = nil
        x.emoji = ""; y.emoji = ""
        return x.content != y.content
    }

    static func sameExceptCategory(_ a: RecipeContent, _ b: RecipeContent) -> Bool {
        a.name == b.name && a.minutes == b.minutes && a.servings == b.servings && a.difficulty == b.difficulty
            && a.ingredients == b.ingredients && a.tools == b.tools && a.steps == b.steps && a.note == b.note
    }

    // MARK: 做饭

    /// 一份做好的菜要发的：扣它自己确认过的用量，记一次做过
    struct CookJob {
        let recipeID: UUID
        let name: String
        let amounts: [CookAmount]
        var note: String?
        var mealID: UUID?
        /// 哪次做饭的第几道（#282）
        var cookID: UUID?
        var dishIndex: Int?
    }

    /// 菜做好了：每份一个 POST /recipes/{id}/cook，只带自己那份用量；没分到用量的只记「做过」。
    /// 一起收尾的几道菜放在一次里发，没扣成的合成一条提示。
    /// 「不扣库存，只看步骤」的菜不走这里，见 recordPlannedCook。
    @MainActor
    func pushCook(_ jobs: [CookJob], unitChanged: [CookAmount] = []) {
        guard server != nil, !jobs.isEmpty else { return }
        // 几道菜都有没扣成的：最后合成一条提示，不让后一道的提示顶掉前一道的
        let shortfalls = CookShortfalls()
        for job in jobs {
            enqueue(L("做「\(job.name)」扣库存"), cooking: true) { client, store in
                guard let bid = store.backendID(job.recipeID, .recipe) else { throw SyncError.notSynced(job.recipeID, job.name) }
                let consume = job.amounts.compactMap { a -> API.CookConsumeItem? in
                    guard let item = store.backendID(a.itemID, .item) else { return nil }
                    return API.CookConsumeItem(itemId: item, quantity: a.amount, ingredientName: a.name)
                }
                // 从餐计划里做的：带上 meal_id，服务器才算这顿饭里的这道做过（餐计划里的「做好了」看这个）
                var meal: Int?
                if let mealID = job.mealID {
                    guard let m = store.backendID(mealID, .meal) else { throw SyncError.notSynced(mealID, job.name) }
                    meal = m
                }
                do {
                    let result = try await Self.sendCook(client, bid, API.CookRequest(
                        consumeItems: consume, notes: job.note, mealId: meal,
                        cookId: job.cookID?.uuidString.lowercased(), dishIndex: job.dishIndex))
                    guard store.usesServer(client), !Task.isCancelled else { return }
                    shortfalls.add(job.name, result.lines ?? [])
                } catch APIError.server(status: 409, code: "cook_nothing_consumed", _) {
                    // 选的食材一样都没扣成功（多半被别人先用掉了）：问一句要不要不扣库存、只记做过（#122）
                    guard store.usesServer(client), !Task.isCancelled else { return }
                    store.offerCookWithoutDeducting(recipeID: bid, name: job.name, note: job.note, mealID: meal)
                    store.pushHolds(ofCook: job.cookID)
                } catch APIError.server(status: 404, code: "recipe_not_found", _) {
                    // 做的时候菜谱被家人删了：记不成做过，但食材确实用了，逐件扣
                    var missed: [API.CookLine] = []
                    for c in consume {
                        do { _ = try await client.consumeItem(c.itemId, API.ConsumeRequest(quantity: c.quantity)) }
                        catch APIError.server(let status, _, _) where status == 404 || status == 409 {
                            missed.append(.init(itemId: c.itemId, ingredientName: c.ingredientName, result: "skipped",
                                                consumedQuantity: nil, requested: nil, available: nil, reason: nil))
                        }
                    }
                    guard store.usesServer(client), !Task.isCancelled else { return }
                    shortfalls.add(job.name, missed)
                    store.pushHolds(ofCook: job.cookID)
                    if missed.count < consume.count { store.showToast(L("「\(job.name)」的菜谱已经被删掉，只扣了库存"), symbol: "info.circle") }
                }
            }
        }
        enqueue(L("刷新")) { client, store in
            if store.usesServer(client) {
                store.reportCookShortfalls(shortfalls.dishes)
                // 放在最后：盖住的做饭横幅，点「知道了」后会再出来
                store.reportUnitChanged(unitChanged)
            }
            // 服务器按批次分配，可能和本机算的不完全一样：以服务器为准刷新
            await store.refreshFromServer()
        }
    }

    /// 做的时候那顿饭被家人标成做完、跳过、删掉或拿掉了这道菜：菜确实做了、食材确实用了，不带 meal_id 再记一次
    @MainActor
    private static func sendCook(_ client: APIClient, _ recipe: Int, _ body: API.CookRequest) async throws -> API.CookResponse {
        do {
            return try await client.cook(recipeID: recipe, body)
        } catch APIError.server(_, let code, _) where body.mealId != nil && mealGone.contains(code ?? "") {
            var alone = body
            alone.mealId = nil
            return try await client.cook(recipeID: recipe, alone)
        }
    }

    private static let mealGone: Set<String> = ["meal_not_found", "meal_not_planned", "meal_recipe_mismatch"]

    /// 餐计划里的菜没扣库存就做好了：只记做过，不动库存
    @MainActor
    func recordPlannedCook(_ recipeID: UUID, mealID: UUID) {
        let name = recipe(recipeID)?.name ?? ""
        enqueue(L("记为做过「\(name)」"), cooking: true) { client, store in
            guard let recipe = store.backendID(recipeID, .recipe) else { throw SyncError.notSynced(recipeID, name) }
            guard let meal = store.backendID(mealID, .meal) else { throw SyncError.notSynced(mealID, name) }
            do {
                _ = try await client.cook(recipeID: recipe, API.CookRequest(consumeItems: [], mealId: meal))
            } catch APIError.server(_, let code, _) where Self.mealGone.contains(code ?? "") {
                // 这顿饭已经被别人做完、跳过或改掉，重试也不会成功，以服务器为准
                await store.refreshFromServer()
            }
        }
    }

    /// 服务器按批次扣，有的没扣成（库存不够、已经用完）：告诉一声
    @MainActor
    func reportCookShortfalls(_ dishes: [(dish: String, lines: [API.CookLine])]) {
        let parts: [String] = dishes.compactMap { d in
            let missed = d.lines.filter { $0.result != "consumed" }
            guard !missed.isEmpty else { return nil }
            let names = missed.map { l in l.result == "insufficient" ? L("\(l.ingredientName)（不够）") : l.ingredientName }
            return L("做「\(d.dish)」：\(names.joined(separator: listSep)) 没扣成功")
        }
        guard !parts.isEmpty else { return }
        showToast(parts.joined(separator: "\n"), symbol: "exclamationmark.circle")
    }

    /// 选的食材一样都没扣成功：问一句要不要不扣库存、只记做过。
    /// 一顿饭里几道菜都这样时合在同一条横幅里，不互相顶掉（只顶掉一条，那道菜就永远没记上）
    @MainActor
    func offerCookWithoutDeducting(recipeID: Int, name: String, note: String?, mealID: Int? = nil) {
        guard server != nil else { return }
        cookOffers.append(CookOffer(recipeID: recipeID, name: name, note: note, mealID: mealID))
        writeFailureRevision += 1
        showCookBanner(.offer)
    }

    /// 做饭的两种横幅：没发成的（重试）和没扣成的（要不要只记做过）。同一种合成一条；
    /// 两种都有时先显示一种，处理完再出另一种，哪一道都不会因为横幅被顶掉而漏记
    @MainActor
    func showCookBanner(_ kind: CookBannerKind) {
        guard let client = server else { return }
        let next: NetworkBanner
        func act(_ run: @escaping @MainActor (AppStore) -> Void) -> () -> Void {
            { [weak self] in
                guard let self, self.usesServer(client), !self.isChangingServerContext else { return }
                run(self)
            }
        }
        switch kind {
        case .failed:
            guard let last = failedCooks.last else { return }
            let labels = failedCooks.map(\.label).joined(separator: "」「")
            next = NetworkBanner(message: L("「\(labels)」没写进服务器：\(last.reason)"), retry: act { store in
                let failed = store.failedCooks
                store.dismissBanner()
                for f in failed { f.retry() }
            })
        case .offer:
            guard !cookOffers.isEmpty else { return }
            let names = cookOffers.map(\.name).joined(separator: listSep)
            next = NetworkBanner(message: L("做「\(names)」：选的食材都没有扣成功，可能已经被用掉了。仍然记为做过（不扣库存）吗？"), retry: act { store in
                let offers = store.cookOffers
                store.dismissBanner()
                for o in offers {
                    store.enqueue(L("记为做过「\(o.name)」"), cooking: true) { client, _ in
                        _ = try await Self.sendCook(client, o.recipeID, API.CookRequest(consumeItems: [], notes: o.note, mealId: o.mealID))
                    }
                }
                store.enqueue(L("刷新")) { _, store in await store.refreshFromServer() }
            }, actionTitle: L("记为做过"))
        }
        cookBanner = (next.id, kind)
        withAnimation(Motion.snappy) { banner = next }
    }

    /// 收起横幅。收起的是做饭横幅时那一组就算处理过；还有没处理的做饭横幅，接着显示
    @MainActor
    func dismissBanner() {
        if let shown = cookBanner, shown.id == banner?.id {
            switch shown.kind {
            case .failed: failedCooks = []
            case .offer: cookOffers = []
            }
        }
        cookBanner = nil
        banner = nil
        if !failedCooks.isEmpty { showCookBanner(.failed) } else if !cookOffers.isEmpty { showCookBanner(.offer) }
    }

    /// 横幅上点「重新编辑」：收起横幅、打开表单。被它盖住的做饭横幅接着显示
    @MainActor
    func reeditFromBanner(_ route: SheetRoute) {
        dismissBanner()
        sheet = route
    }

    /// 换空间、断开时：都不再适用
    func clearCookBanners() {
        failedCooks = []; cookOffers = []; cookBanner = nil
    }

    private func rememberCreatedRestock(_ created: API.RestockItem, localID: UUID) {
        createdIDs[localID] = created.id
        // 同一样东西以前附过图：服务器在新建时就带上张数（#146）
        if let count = created.notePhotoCount, let i = shopping.firstIndex(where: { $0.id == localID }) {
            shopping[i].notePhotoCount = count
        }
    }

    private func sameExceptQuantity(_ a: InventoryItem, _ b: InventoryItem) -> Bool {
        var x = a, y = b
        x.quantity = 0; y.quantity = 0
        x.updatedAt = nil; y.updatedAt = nil
        x.updatedBy = nil; y.updatedBy = nil
        return x == y
    }

    // MARK: 排队

    enum CreationIssue {
        case failed(NetworkBanner)
        case appliedWithoutID
    }

    enum SyncError: LocalizedError {
        case notSynced(UUID, String)
        case appliedWithoutID
        var errorDescription: String? {
            switch self {
            case .appliedWithoutID: return L("无法确定新记录，请刷新后核对，后续操作未执行。")
            case .notSynced(_, let name): return L("「\(name)」还没存到服务器上")
            }
        }
    }

    struct QuantityEdit {
        let name: String
        let quantity: Double?
        let unit: String
        var checkingUnit = false
    }

    private func conflictText(_ conflict: QuantityConflict, edit: QuantityEdit) -> String {
        func amount(_ value: Double?, _ unit: String?) -> String {
            guard let value else { return L("未填写") }
            return [editableQuantity(value), unit ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        }
        let current = amount(conflict.quantity, conflict.unit)
        if edit.checkingUnit {
            return L("「\(edit.name)」现在是 \(current)，这次修改未完成，请核对后重新修改")
        }
        let requested = amount(edit.quantity, edit.unit)
        if conflict.quantity == nil {
            return L("「\(edit.name)」的数量现在未填写，你填的 \(requested)没有保存，请核对后重新修改")
        }
        if edit.quantity == nil {
            return L("「\(edit.name)」的数量已被改成 \(current)，未能清空，请核对后重新修改")
        }
        return L("「\(edit.name)」的数量已被改成 \(current)，你填的 \(requested)没有保存，请核对后重新修改")
    }

    @MainActor
    func enqueue(_ label: String, edit: QuantityEdit? = nil, restockReview: Bool = false, consuming: String? = nil,
                 creating: UUID? = nil, retryID: UUID? = nil, reedit: SheetRoute? = nil, cooking: Bool = false,
                 quiet: Bool = false, _ op: @escaping @MainActor (APIClient, AppStore) async throws -> Void) {
        guard let server, !isChangingServerContext else { return }
        let operation = retryID ?? UUID()
        let client = server.forWrite(operation, retrying: retryID != nil)
        let previous = syncChain
        writeRevision += 1
        queuedWrites += 1
        if quiet { quietWrites += 1 }
        let recovery = reedit ?? formToRecover
        if !quiet { queueFeedback(retryID == nil ? nil : Toast(text: L("已保存"), symbol: "checkmark.circle.fill")) }
        syncChain = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.usesServer(client) else { return }
            if self.spaceRecovery == nil && !Task.isCancelled {
                self.pendingWrites += 1
                await self.runWrite(client, label: label, edit: edit, restockReview: restockReview, consuming: consuming,
                                    creating: creating, operation: operation, recovery: recovery, cooking: cooking, op)
                guard self.usesServer(client) else { return }
                self.pendingWrites -= 1
            }
            self.queuedWrites -= 1
            if quiet { self.quietWrites -= 1 }
            if self.queuedWrites == 0 {
                self.finishSaving()
                self.creationIssues.removeAll()
                if self.refreshRequested && self.spaceRecovery == nil { await self.refreshFromServer() }
            }
        }
    }

    @MainActor
    private func runWrite(_ client: APIClient, label: String, edit: QuantityEdit?, restockReview: Bool, consuming: String?,
                          creating: UUID?, operation: UUID, recovery: SheetRoute?, cooking: Bool,
                          _ op: @escaping @MainActor (APIClient, AppStore) async throws -> Void) async {
        do {
            try await op(client, self)
            if usesServer(client), let creating { creationIssues[creating] = nil }
            if usesServer(client), client.retrying { refreshRequested = true }
        } catch is CancellationError {
            if usesServer(client) {
                saveFailed = true
                refreshRequested = true
            }
        } catch APIError.sessionInvalid {
            guard usesServer(client) else { return }
            handleSessionInvalid(token: client.token)
        } catch APIError.server(_, "space_not_found", _) {
            await spaceWentAway(from: client)
        } catch APIError.server(409, "request_already_applied", _) {
            guard usesServer(client) else { return }
            if let creating { creationIssues[creating] = .appliedWithoutID }
            refreshRequested = true
        } catch {
            guard usesServer(client), spaceRecovery == nil, !Task.isCancelled else { return }
            // 新建后若备注图失败，刷新会用服务器 ID 替换临时 ID。
            let recoveryRoute: SheetRoute?
            switch recovery {
            case .recoverShopping(let id?, let draft, let photos, let original):
                let target = backendID(id, .restock).map { RemoteID.uuid(.restock, $0) } ?? id
                recoveryRoute = .recoverShopping(target, draft, photos, original: original)
            case .recoverItem(let id?, let draft, let original):
                let target = backendID(id, .item).map { RemoteID.uuid(.item, $0) } ?? id
                recoveryRoute = .recoverItem(target, draft, original: original)
            default: recoveryRoute = recovery
            }
            saveFailed = true
            if toast?.id == savingID { toast = nil }
            writeFailureRevision += 1
            refreshRequested = true
            if let conflict = error as? QuantityConflict, restockReview {
                let current = [conflict.quantity.map(editableQuantity) ?? L("未填写"), conflict.unit ?? ""]
                    .filter { !$0.isEmpty }.joined(separator: " ")
                banner = NetworkBanner(message: L("清单已被家人改成 \(current)，请重新核对后入库"), retry: nil)
                if let creating, let banner { creationIssues[creating] = .failed(banner) }
            } else if let conflict = error as? QuantityConflict, let edit {
                banner = NetworkBanner(message: conflictText(conflict, edit: edit), retry: nil, reedit: recoveryRoute)
            } else if let conflict = error as? QuantityConflict, let consuming {
                let current = [conflict.quantity.map(editableQuantity) ?? L("未填写"), conflict.unit ?? ""]
                    .filter { !$0.isEmpty }.joined(separator: " ")
                banner = NetworkBanner(message: L("「\(consuming)」已被家人改成 \(current)，这次消耗没有保存，请重新核对"), retry: nil)
                if let creating, let banner { creationIssues[creating] = .failed(banner) }
            } else if case SyncError.notSynced(let id, _) = error {
                // 同名记录可能同时新建，只能按依赖的本地 ID 保留原请求的重试。
                switch creationIssues[id] {
                case .failed(let original):
                    banner = NetworkBanner(message: L("\(original.message)。后续改动也没有执行。"), retry: original.retry, reedit: original.reedit)
                case .appliedWithoutID:
                    banner = NetworkBanner(message: SyncError.appliedWithoutID.localizedDescription, retry: nil)
                case nil:
                    banner = NetworkBanner(message: error.localizedDescription, retry: nil)
                }
            } else if case SyncError.appliedWithoutID = error {
                if let creating { creationIssues[creating] = .appliedWithoutID }
                banner = NetworkBanner(message: error.localizedDescription, retry: nil)
            } else if cooking {
                failedCooks.append(FailedCook(label: label, reason: error.localizedDescription) { [weak self] in
                    self?.enqueue(label, consuming: consuming, creating: creating, retryID: operation, cooking: true, op)
                })
                showCookBanner(.failed)
            } else {
                let message = L("「\(label)」没写进服务器：\(error.localizedDescription)")
                withAnimation(Motion.snappy) {
                    banner = NetworkBanner(message: message, retry: { [weak self] in
                        guard let self, self.usesServer(client), !self.isChangingServerContext else { return }
                        self.dismissBanner()
                        self.enqueue(label, edit: edit, restockReview: restockReview, consuming: consuming,
                                     creating: creating, retryID: operation, reedit: recovery, op)
                    }, reedit: recoveryRoute)
                    if let creating, let banner { creationIssues[creating] = .failed(banner) }
                }
            }
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }
    }

    /// 等排队的写入都发完（测试用，也可用于退出前）
    @MainActor
    func waitForPendingWrites() async {
        await syncChain?.value
    }
}

// MARK: - 分类和进入密码（这两处不走 commit 的差异比较）

extension AppStore {

    /// 分类管理页是直接改 store.categories、最后点「保存」：拿进页面时的样子和现在比，发增删改。
    /// 「未细分」是大类本身（id 和大类相同），不能删；大类改「进菜谱」= 改它下面每个小类。
    @MainActor
    func pushCategoryChanges(from original: [CategoryGroup]) -> String? {
        guard server != nil else { return nil }
        let oldGroups = Dictionary(uniqueKeysWithValues: original.map { ($0.id, $0) })
        let oldSubs = Dictionary(original.flatMap(\.subs).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // 检查：不能删「未细分」
        for g in original {
            let current = categories.first { $0.id == g.id }
            for s in g.subs where current?.subs.contains(where: { $0.id == s.id }) != true {
                if backendID(s.id, .category) == backendID(g.id, .category) {
                    return L("「\(g.name)」的「未细分」就是这个大类本身，不能删除")
                }
            }
            if current == nil { return L("大类「\(g.name)」不能在 App 里删除") }
        }
        for g in categories {
            let groupID = g.id
            if oldGroups[g.id] == nil {
                // 新大类：先建大类，再建它下面的小类（App 新建大类时会带一个同名小类，那个就当「未细分」不再单独建）
                let subs = g.subs.filter { $0.name != g.name }
                enqueue(L("新建分类「\(g.name)」"), creating: groupID) { client, store in
                    let top: API.Category
                    do {
                        top = try await client.createCategory(API.CategoryCreate(name: g.name, recipeUsage: g.entersRecipes ? "always" : "never"))
                    } catch APIError.server(409, "request_already_applied", _) where !subs.isEmpty {
                        throw SyncError.appliedWithoutID
                    }
                    guard store.usesServer(client), !Task.isCancelled else { return }
                    store.createdIDs[groupID] = top.id
                    for s in subs {
                        let child = try await client.createCategory(API.CategoryCreate(name: s.name, parentId: top.id, recipeUsage: s.entersRecipes ? "always" : "never", defaultShelfLifeDays: s.shelfDays))
                        guard store.usesServer(client), !Task.isCancelled else { return }
                        store.createdIDs[s.id] = child.id
                    }
                }
                continue
            }
            for s in g.subs {
                let subID = s.id
                if let old = oldSubs[s.id] {
                    guard old.entersRecipes != s.entersRecipes || old.name != s.name || old.shelfDays != s.shelfDays else { continue }
                    let body = API.CategoryUpdate(name: old.name != s.name ? s.name : nil,
                                                  recipeUsage: old.entersRecipes != s.entersRecipes ? (s.entersRecipes ? "always" : "never") : nil,
                                                  defaultShelfLifeDays: old.shelfDays == s.shelfDays ? nil : (s.shelfDays.map { .value($0) } ?? .null))
                    enqueue(L("修改分类「\(s.name)」")) { client, store in
                        guard let bid = store.backendID(subID, .category) else { throw SyncError.notSynced(subID, s.name) }
                        _ = try await client.updateCategory(bid, body)
                    }
                } else {
                    enqueue(L("新建分类「\(s.name)」"), creating: subID) { client, store in
                        guard let parent = store.backendID(groupID, .category) else { throw SyncError.notSynced(groupID, g.name) }
                        let child = try await client.createCategory(API.CategoryCreate(name: s.name, parentId: parent, recipeUsage: s.entersRecipes ? "always" : "never", defaultShelfLifeDays: s.shelfDays))
                        guard store.usesServer(client), !Task.isCancelled else { return }
                        store.createdIDs[subID] = child.id
                    }
                }
            }
            for s in oldGroups[g.id]?.subs ?? [] where !g.subs.contains(where: { $0.id == s.id }) {
                let subID = s.id
                enqueue(L("删除分类「\(s.name)」")) { client, store in
                    guard let bid = store.backendID(subID, .category) else { return }
                    try await client.deleteCategory(bid)
                }
            }
        }
        enqueue(L("刷新")) { _, store in await store.refreshFromServer() }
        return nil
    }
}

/// 一次做饭里各道菜没扣成的行，最后一起提示
@MainActor
final class CookShortfalls {
    private(set) var dishes: [(dish: String, lines: [API.CookLine])] = []
    func add(_ dish: String, _ lines: [API.CookLine]) { dishes.append((dish, lines)) }
}
