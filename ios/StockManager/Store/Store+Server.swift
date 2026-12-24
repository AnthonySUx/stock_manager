import SwiftUI

// 连家里的服务器时的数据来源。
//
// 这一步只读：成员、分类、库存、购物清单（补货）、菜谱、设置、厨具都从服务器加载，
// 用 RemoteMapper 转成 App 模型放进 AppStore；页面不用改。
// 写回服务器在下一步接入，在那之前 commit() 会拦下改服务器数据的操作（见 localOnlyWrites）。
// 服务器上还没有的功能（做饭进度、购物分类、存放位置管理）照常存在本机。餐计划和投票见 Store+MealPlan。

extension AppStore {

    /// 连服务器时照常放行的写操作：只改本机数据，服务器上没有对应的东西
    static let localOnlyWrites: Set<String> = [
        // 餐计划：先在本机改，再由 Store+MealPlan 里各自排队写回服务器（#115）
        "加入餐计划", "拿掉一道菜", "投票", "安排一顿饭", "想吃", "不采纳", "排进餐计划", "改餐计划", "写备注", "跳过这顿", "恢复这顿", "删除这顿饭", "调整顺序",
        "这道做好了", "完成这顿饭", "做完了",
        "新建分类", "移分类", "删除分类",
    ]

    var isServerMode: Bool { server != nil }

    // MARK: 连接与恢复

    /// 连上一个账号的当前空间：拉全部数据，直接以这个账号在空间里的成员身份进入（#208，没有选人页）
    @MainActor
    func connectServer(_ client: APIClient) async throws {
        server = client
        serverIngredientLexicon = client.cachedIngredientLexicon()
        DishPhotos.bundledPhotosEnabled = false
        RemotePhotos.client = client
        do {
            async let lexicon: Void = refreshIngredientLexicon()
            try await reloadFromServer(client, firstLoad: true)
            await lexicon
            guard usesServer(client) else { throw CancellationError() }
        } catch {
            guard usesServer(client) else { throw error }
            server = nil
            serverIngredientLexicon = nil
            serverHouseholdLocale = nil
            serverHouseholdZone = nil
            DishPhotos.bundledPhotosEnabled = true
            RemotePhotos.client = nil
            throw error
        }
        account = Account(email: signedInAccount?.email ?? client.baseURL.host ?? L("服务器"))
        familyAccountEmail = nil
        restoreSavedIntake(client)
        updateIntakeForeground(intakeInForeground)
        await refreshIntakeJobs()
    }

    /// 清掉内存里这个账号的服务器数据，回到登录页。保存的账号和令牌不动（切换账号、会话失效、退出都先走这里）
    @MainActor
    func clearServerSession() {
        server = nil
        resetSpaceCaches()
        serverIngredientLexicon = nil
        serverHouseholdLocale = nil
        serverAI = nil
        DishPhotos.bundledPhotosEnabled = true
        RemotePhotos.client = nil
        lastSync = nil
        members = []; family = nil; items = []; recipes = []; shopping = []; categories = []; cookware = []
        meals = []; wishes = []; loadedMealWeeks = []; activities = []; cookHistory = [:]; cookSessions = []
        clearCookState()
        serverEquipmentConfigured = false
        signedInAccount = nil
        spaces = []
        logout()
    }

    /// 只属于当前空间的缓存：换空间和退出账号都要清
    @MainActor
    func resetSpaceCaches() {
        discardIntake()
        didRestoreIntake = false
        intakeJobs = []
        intakeJobsRevision = UUID()
        recipeDetailsLoaded = []
        recipeDetailVersions = [:]
        recipeListLocale = nil
        recipeLocaleRevision += 1
        createdIDs = [:]
        mealsAwaitingCreate = []
        wishesAwaitingCreate = []
        pendingReopens = [:]
        meals = []
        wishes = []
        loadedMealWeeks = []
        clearCookBanners()
        banner = nil
        toast = nil
        sheet = nil
        syncChain = nil
        queuedWrites = 0
        quietWrites = 0
        stockUses = [:]
        finishSaving()
        creationIssues.removeAll()
        pendingWrites = 0
        finishServerReload()
        refreshRequested = false
        moveWrite = FormWriteIdentity()
    }

    /// 旧服务器没有返回成员 ID 时，才用本机记录或名字匹配。
    func resolveSelfMember(_ list: [Member], memberID: Int?) -> UUID? {
        guard let saved = signedInAccount, let spaceID = server?.spaceID else { return list.first?.id }
        if let memberID {
            rememberSelfMember(memberID, account: saved, spaceID: spaceID)
            return RemoteID.uuid(.member, memberID)
        }
        if let remembered = saved.memberIDs[spaceID], list.contains(where: { $0.id == RemoteID.uuid(.member, remembered) }) {
            return RemoteID.uuid(.member, remembered)
        }
        let name = saved.displayName
        let found = list.first { $0.name == name }
            ?? list.first { $0.name.hasPrefix(name + "（") }   // 同名时服务器加后缀，如「小周（2）」
            ?? (list.count == 1 ? list.first : nil)
        if let found, let backendID = RemoteID.backendID(found.id, as: .member) {
            rememberSelfMember(backendID, account: saved, spaceID: spaceID)
        }
        return found?.id ?? list.first?.id
    }

    private func rememberSelfMember(_ id: Int, account: SavedAccount, spaceID: Int) {
        guard account.memberIDs[spaceID] != id else { return }
        SavedAccounts.update(account.id) { $0.memberIDs[spaceID] = id }
        signedInAccount?.memberIDs[spaceID] = id
    }

    // MARK: 加载

    @MainActor
    func refreshIngredientLexicon() async {
        guard let client = server, !refreshingIngredientLexicon else { return }
        refreshingIngredientLexicon = true
        defer { refreshingIngredientLexicon = false }
        guard let refreshed = try? await client.refreshedIngredientLexicon(),
              !Task.isCancelled, usesServer(client) else { return }
        let newer = refreshed === IngredientLexicon.bundled ? nil : refreshed
        if newer?.version != serverIngredientLexicon?.version { serverIngredientLexicon = newer }
    }

    /// 刷新：重新拉一遍服务器数据（已拉过详情的菜谱保留详情）
    @MainActor
    func refreshFromServer() async {
        guard let client = server else { return }
        // 队列中的刷新不能等待自己的 Task，最后一个写入负责补拉。
        if syncing || queuedWrites > 0 {
            refreshRequested = true
            return
        }
        do {
            try await reloadFromServer(client)
        } catch is CancellationError {
        } catch APIError.sessionInvalid {
            // handleSessionInvalid already went back to sign-in and said why
        } catch APIError.server(_, let code?, _) where code == "space_not_found" {
            await spaceWentAway(from: client)
        } catch {
            guard usesServer(client) else { return }
            showToast(L("刷新失败：\(error.localizedDescription)"), symbol: "wifi.exclamationmark", error: true)
        }
    }

    /// 备菜核对先等写入和已有的刷新，再实际刷新一次。失败由备菜页显示。
    @MainActor
    func refreshForCookPreview(_ client: APIClient) async throws {
        while usesServer(client) {
            await waitForPendingWrites()
            guard usesServer(client) else { throw CancellationError() }
            try Task.checkCancellation()
            if syncing {
                await withCheckedContinuation { serverReloadWaiters.append($0) }
                guard usesServer(client) else { throw CancellationError() }
                try Task.checkCancellation()
                continue
            }
            if queuedWrites > 0 { continue }
            let refreshed = try await reloadFromServer(client)
            guard usesServer(client) else { throw CancellationError() }
            if refreshed && queuedWrites == 0 { return }
        }
        throw CancellationError()
    }

    @MainActor
    private func finishServerReload() {
        syncing = false
        let waiters = serverReloadWaiters
        serverReloadWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    @MainActor
    @discardableResult
    private func reloadFromServer(_ client: APIClient, firstLoad: Bool = false) async throws -> Bool {
        syncing = true
        defer {
            if usesServer(client) { finishServerReload() }
        }
        var initial = firstLoad
        while usesServer(client) {
            if queuedWrites > 0 && !initial {
                refreshRequested = true
                return false
            }
            refreshRequested = false
            let revision = recipeLocaleRevision
            let writes = writeRevision
            do {
                let applied = try await loadServerData(client, firstLoad: initial, revision: revision, writes: writes)
                guard usesServer(client) else { throw CancellationError() }
                if applied {
                    initial = false
                    if !refreshRequested { return true }
                }
            } catch {
                guard usesServer(client), !initial else { throw error }
                if case APIError.sessionInvalid = error { throw error }
                if case APIError.server(_, "space_not_found", _) = error { throw error }
                guard revision != recipeLocaleRevision || writes != writeRevision || refreshRequested else { throw error }
                if Task.isCancelled {
                    Task {
                        if usesServer(client) { await refreshFromServer() }
                    }
                    throw error
                }
            }
        }
        throw CancellationError()
    }

    @MainActor
    private func loadServerData(_ client: APIClient, firstLoad: Bool, revision: Int, writes: Int) async throws -> Bool {
        let locale = language.serverLocale
        async let membersReq = client.members()
        async let treeReq = client.categoryTree()
        async let itemsReq = client.items(inStock: true)
        async let restockReq = client.restock(status: "pending")
        async let recipesReq = client.allRecipes()
        async let settingsReq = client.settings()
        async let capabilitiesReq = client.capabilities()
        async let spacesReq = client.spaces()
        async let mealsReq = client.meals()
        async let wishesReq = client.wishes()
        let (apiMembers, tree, apiItems, restock, summaries, settings) =
            try await (membersReq, treeReq, itemsReq, restockReq, recipesReq, settingsReq)
        // AI 开关不影响能不能用，取不到就当没开
        let ai = (try? await capabilitiesReq)?.ai
        let spaceList = try? await spacesReq
        // 餐计划读不出来不挡别的数据：这次先保留本机已有的
        let apiMeals = try? await mealsReq
        // 想吃清单也一样：读不出来先保留本机的（旧服务器没有 /api/wishes）
        let apiWishes = try? await wishesReq
        try Task.checkCancellation()
        guard usesServer(client) else { throw CancellationError() }
        guard revision == recipeLocaleRevision else { return false }
        guard firstLoad || (writes == writeRevision && queuedWrites == 0) else { return false }
        serverAI = ai
        if let spaceList { spaces = spaceList }

        let active = apiMembers.filter { !$0.archived }.sorted { $0.position < $1.position }
        let newMembers = active.map(RemoteMapper.member)
        let memberID = spaces.first { $0.id == client.spaceID }?.memberId
        if firstLoad || memberID != nil || currentMemberID == nil || !newMembers.contains(where: { $0.id == currentMemberID }) {
            currentMemberID = resolveSelfMember(newMembers, memberID: memberID)
        }
        let me = currentMemberID ?? newMembers.first?.id ?? UUID()
        let mapper = RemoteMapper(members: newMembers, actingMemberID: me)

        members = newMembers
        let spaceName = spaces.first { $0.id == client.spaceID }?.name
        family = Family(id: family?.id ?? UUID(), name: spaceName ?? family?.name ?? L("我家"),
                        creatorID: newMembers.first?.id ?? me, memberIDs: newMembers.map(\.id), inviteCode: "")

        categories = mapper.categories(tree)
        let knownItems = firstLoad ? [:] : Dictionary(items.compactMap { item -> (Int, InventoryItem)? in
            backendID(item.id, .item).map { ($0, item) }
        }, uniquingKeysWith: { first, _ in first })
        items = apiItems.filter { !$0.status.isGone }.map { mapper.item($0, previous: knownItems[$0.id]) }
        stockUses = Dictionary(uniqueKeysWithValues: apiItems.compactMap { i in
            let uses = (i.inUse ?? []).compactMap { StockUse($0, unit: i.quantityUnit) }
            return uses.isEmpty ? nil : (i.id, uses)
        })
        let knownShopping = firstLoad ? [:] : Dictionary(shopping.compactMap { item -> (Int, ShoppingItem)? in
            backendID(item.id, .restock).map { ($0, item) }
        }, uniquingKeysWith: { first, _ in first })
        shopping = restock.map { remote in
            var item = mapper.shopping(remote)
            if let previous = knownShopping[remote.id], previous.name == item.name {
                item.sourceName = previous.sourceName
            }
            return item
        }

        // 菜谱：摘要已包含食材，保留版本仍匹配的详情
        let previous = Dictionary(uniqueKeysWithValues: recipes.map { ($0.id, $0) })
        recipes = summaries.map { s in
            let id = RemoteID.uuid(.recipe, s.id)
            if recipeDetailsLoaded.contains(id), var kept = previous[id],
               s.updatedAt == nil || s.updatedAt == recipeDetailVersions[id] {
                kept.favorite = s.isFavorite
                kept.serverCover = RemoteMapper.cover(s.coverMode, s.cover)?.imageUrl
                kept.serverCoverThumb = RemoteMapper.cover(s.coverMode, s.cover)?.thumbUrl
                return kept
            }
            recipeDetailsLoaded.remove(id)
            recipeDetailVersions[id] = nil
            return mapper.recipe(summary: s)
        }
        let knownRecipes = Set(recipes.map(\.id))
        recipeDetailsLoaded.formIntersection(knownRecipes)
        recipeDetailVersions = recipeDetailVersions.filter { recipeDetailsLoaded.contains($0.key) }
        recipeListLocale = locale

        // 动态、做饭记录只存在本机。首次连接：之前看过演示家庭或用过本机家庭的这些都不属于这个家，清掉
        if firstLoad {
            activities = []; cookHistory = [:]; cookSessions = []
        }
        // 餐计划（#115）：默认读今天起 7 天和更早没做的；餐计划页翻到别的日子时再按 7 天读（loadMealWeek）。
        // 这台设备刚建、写入还在排队的留着，免得刷新时闪一下没了
        if let apiMeals {
            let pendingMeals = firstLoad ? [] : meals.filter { backendID($0.id, .meal) == nil && mealsAwaitingCreate.contains($0.id) }
            meals = keepingLocalIDs(apiMeals.compactMap(serverMeal)) + pendingMeals
            loadedMealWeeks = []
        } else if firstLoad {
            meals = []
        }
        if let apiWishes {
            let pendingWishes = firstLoad ? [] : wishes.filter { backendID($0.id, .wish) == nil && wishesAwaitingCreate.contains($0.id) }
            wishes = keepingLocalWishIDs(apiWishes.compactMap(serverWish)) + pendingWishes
        } else if firstLoad {
            wishes = []
        }

        serverHouseholdLocale = settings.defaultLocale
        serverHouseholdZone = settings.defaultTimezone
        expiringDays = Int(settings.expirationReminderDays) ?? expiringDays
        if let zone = settings.defaultTimezone, let city = TimezoneCity.city(for: zone) { timezoneCity = city }
        cookware = mapper.cookware(settings.kitchenEquipment)
        serverEquipmentConfigured = settings.kitchenEquipmentConfigured

        // 存放位置：服务器上是自由文本，把用到的都列出来
        managedLocations = []
        for l in items.map(\.location) { ensureLocation(l) }
        history = items.prefix(12).map { HistoryEntry(name: $0.name, unit: $0.unit, subcategoryID: $0.subcategoryID, location: $0.location, lastQty: $0.quantity) }

        // 只有首次连接才让各页重新走一遍加载；后台刷新时页面保持原样，数据原地更新
        if firstLoad { loadedKeys.removeAll() }
        if firstLoad { restoreCookState() }
        flushReleases()
        lastSync = .now
        return true
    }

    func usesServer(_ client: APIClient) -> Bool {
        server?.contextID == client.contextID && server?.spaceID == client.spaceID
    }

    /// 打开菜谱或开始做饭时补齐步骤等详情
    @MainActor
    @discardableResult
    func loadRecipeDetail(_ id: UUID) async -> Bool {
        guard recipe(id) != nil else { return false }
        guard recipeNeedsServerDetails(id) else { return true }
        let revision = recipeLocaleRevision
        guard let client = server, let backendID = backendID(id, .recipe),
              let detail = try? await client.recipe(backendID),
              !Task.isCancelled, detail.id == backendID,
              usesServer(client), revision == recipeLocaleRevision,
              let index = recipes.firstIndex(where: { $0.id == id }) else { return false }
        // The detail screen and editor may request the same recipe at once.
        if recipeDetailsLoaded.contains(id) { return true }
        let mapper = RemoteMapper(members: members, actingMemberID: meID)
        var mapped = mapper.recipe(detail)
        mapped.id = id
        recipes[index] = mapped
        recipeDetailsLoaded.insert(id)
        recipeDetailVersions[id] = detail.updatedAt
        return true
    }

    /// A page can display the source recipe without changing the localized store.
    @MainActor
    func fetchOriginalRecipe(_ id: UUID) async throws -> Recipe {
        guard let client = server, let backendID = backendID(id, .recipe) else { throw AppError.server }
        let revision = recipeLocaleRevision
        let detail = try await client.recipe(backendID, locale: AppLanguage.chinese.serverLocale)
        try Task.checkCancellation()
        guard usesServer(client), revision == recipeLocaleRevision else { throw CancellationError() }
        guard detail.id == backendID else { throw AppError.server }
        var original = RemoteMapper(members: members, actingMemberID: meID).recipe(detail)
        original.id = id
        return original
    }

    // MARK: 只读阶段就接上的两个写操作（各一个请求，失败就恢复原样）

    /// 收藏：先改界面，服务器失败再改回来
    @MainActor
    func toggleFavoriteOnServer(_ id: UUID) {
        guard let client = server, let backendID = RemoteID.backendID(id, as: .recipe),
              let i = recipes.firstIndex(where: { $0.id == id }) else { return }
        let on = !recipes[i].favorite
        recipes[i].favorite = on
        Task { @MainActor in
            do { try await client.setFavorite(backendID, on) }
            catch {
                if let j = recipes.firstIndex(where: { $0.id == id }) { recipes[j].favorite = !on }
                showToast(L("收藏没保存：\(error.localizedDescription)"), symbol: "wifi.exclamationmark", error: true)
            }
        }
    }
}
