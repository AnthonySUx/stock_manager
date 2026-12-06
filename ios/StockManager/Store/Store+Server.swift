import SwiftUI

// 连家里的服务器时的数据来源。
//
// 这一步只读：成员、分类、库存、购物清单（补货）、菜谱、设置、厨具都从服务器加载，
// 用 RemoteMapper 转成 App 模型放进 AppStore；页面不用改。
// 写回服务器在下一步接入，在那之前 commit() 会拦下改服务器数据的操作（见 localOnlyWrites）。
// 服务器上还没有的功能（今日菜单、表态、做饭进度、购物分类、存放位置管理）照常存在本机。

extension AppStore {

    /// 连服务器时照常放行的写操作：只改本机数据，服务器上没有对应的东西
    static let localOnlyWrites: Set<String> = [
        "加入今日菜单", "取消加入", "表态", "确认菜单", "驳回菜单", "撤回提议", "重新提议",
        "这道做好了", "完成这顿饭", "做完了",
        "新建分类", "移分类", "删除分类",
        "购物计划优先", "家庭名称",
    ]

    var isServerMode: Bool { server != nil }

    private static let memberKey = "server.memberID"

    // MARK: 连接与恢复

    /// 首次连接：拉全部数据，进入选成员页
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
        } catch {
            server = nil
            serverIngredientLexicon = nil
            serverHouseholdLocale = nil
            DishPhotos.bundledPhotosEnabled = true
            RemotePhotos.client = nil
            throw error
        }
        account = Account(email: client.baseURL.host ?? L("家里的服务器"))
        familyAccountEmail = nil
        // 记住的成员还在就直接进；不在了就去选人页
        if let saved = UserDefaults.standard.object(forKey: Self.memberKey) as? Int,
           members.contains(where: { $0.id == RemoteID.uuid(.member, saved) }) {
            currentMemberID = RemoteID.uuid(.member, saved)
        } else {
            currentMemberID = nil
        }
        restoreSavedIntake(client)
        updateIntakeForeground(intakeInForeground)
        await refreshIntakeJobs()
    }

    /// 启动时：钥匙串里有令牌就自动连
    @MainActor
    func restoreServerIfSaved() async {
        guard server == nil, account == nil, let client = ServerConnection.savedClient() else { return }
        do {
            try await connectServer(client)
        } catch {
            showToast(L("连不上家里的服务器：\(error.localizedDescription)"), symbol: "wifi.exclamationmark", error: true)
        }
    }

    /// 断开：清掉令牌和记住的成员，回到欢迎页
    @MainActor
    func disconnectServer() {
        ServerConnection.clearSaved()
        UserDefaults.standard.removeObject(forKey: Self.memberKey)
        server = nil
        discardIntake()
        intakeJobs = []
        intakeJobsRevision = UUID()
        serverIngredientLexicon = nil
        serverHouseholdLocale = nil
        serverAI = nil
        DishPhotos.bundledPhotosEnabled = true
        RemotePhotos.client = nil
        lastSync = nil
        recipeDetailsLoaded = []
        recipeDetailVersions = [:]
        recipeListLocale = nil
        recipeLocaleRevision += 1
        createdIDs = [:]
        syncChain?.cancel(); syncChain = nil
        members = []; family = nil; items = []; recipes = []; shopping = []; categories = []; cookware = []
        menu = []; activities = []; cookHistory = [:]; cookSessions = []
        clearCookState()
        serverEquipmentConfigured = false
        logout()
    }

    /// 选了成员：服务器模式下记住是谁（只存在这台设备上）
    func rememberServerMember(_ id: UUID) {
        guard isServerMode, let backendID = RemoteID.backendID(id, as: .member) else { return }
        UserDefaults.standard.set(backendID, forKey: Self.memberKey)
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
        guard let client = server, !syncing else { return }
        do {
            try await reloadFromServer(client)
        } catch is CancellationError {
        } catch {
            showToast(L("刷新失败：\(error.localizedDescription)"), symbol: "wifi.exclamationmark", error: true)
        }
    }

    @MainActor
    private func reloadFromServer(_ client: APIClient, firstLoad: Bool = false) async throws {
        syncing = true
        defer { syncing = false }

        // If the language changes during an active refresh, repeat in the new language.
        while true {
            let revision = recipeLocaleRevision
            do {
                if try await loadServerData(client, firstLoad: firstLoad, revision: revision) { return }
            } catch {
                guard revision != recipeLocaleRevision, usesServer(client) else { throw error }
                if Task.isCancelled {
                    // A pull-to-refresh task can be cancelled when the language rebuilds the view.
                    Task { await refreshFromServer() }
                    throw error
                }
            }
        }
    }

    @MainActor
    private func loadServerData(_ client: APIClient, firstLoad: Bool, revision: Int) async throws -> Bool {
        let locale = language.serverLocale
        async let membersReq = client.members()
        async let treeReq = client.categoryTree()
        async let itemsReq = client.items()
        async let restockReq = client.restock(status: "pending")
        async let recipesReq = client.allRecipes()
        async let settingsReq = client.settings()
        async let capabilitiesReq = client.capabilities()
        let (apiMembers, tree, apiItems, restock, summaries, settings) =
            try await (membersReq, treeReq, itemsReq, restockReq, recipesReq, settingsReq)
        // AI 开关不影响能不能用，取不到就当没开
        let ai = (try? await capabilitiesReq)?.ai
        try Task.checkCancellation()
        guard usesServer(client) else { throw CancellationError() }
        guard revision == recipeLocaleRevision else { return false }
        serverAI = ai

        let active = apiMembers.filter { !$0.archived }.sorted { $0.position < $1.position }
        let newMembers = active.map(RemoteMapper.member)
        let me = currentMemberID ?? newMembers.first?.id ?? UUID()
        let mapper = RemoteMapper(members: newMembers, actingMemberID: me)

        members = newMembers
        family = Family(id: family?.id ?? UUID(), name: family?.name ?? L("我家"),
                        creatorID: newMembers.first?.id ?? me, memberIDs: newMembers.map(\.id), inviteCode: "")
        if let cur = currentMemberID, !newMembers.contains(where: { $0.id == cur }) {
            currentMemberID = nil   // 成员被归档了：回选人页
        }

        categories = mapper.categories(tree)
        items = apiItems.filter { $0.status != .consumed }.map(mapper.item)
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

        // 今日菜单等只存在本机，菜谱 id 却来自服务器。
        // 首次连接：之前看过演示家庭或用过本机家庭的菜单、动态、做饭记录都不属于这个家，清掉
        //（不清的话菜单里的菜指向找不到的菜谱，首页「今日菜单」只剩数字、卡片是空的）
        if firstLoad {
            menu = []; activities = []; cookHistory = [:]; cookSessions = []
        }
        // 之后每次刷新：服务器上删掉的菜谱，菜单里也跟着拿掉
        menu.removeAll { !knownRecipes.contains($0.recipeID) }

        serverHouseholdLocale = settings.defaultLocale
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
        lastSync = .now
        return true
    }

    func usesServer(_ client: APIClient) -> Bool {
        server?.baseURL == client.baseURL && server?.token == client.token && server?.session === client.session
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

    /// 服务器上一个成员都没有时，先建一个
    @MainActor
    func createServerMember(name: String, colorHex: UInt32) async throws {
        guard let client = server else { return }
        let m = try await client.createMember(API.MemberCreate(name: name, color: RemoteMapper.colorString(colorHex)))
        let member = RemoteMapper.member(m)
        members.append(member)
        if family == nil {
            family = Family(name: L("我家"), creatorID: member.id, memberIDs: [member.id], inviteCode: "")
        } else {
            family?.memberIDs.append(member.id)
        }
    }

    /// 服务器模式下校验成员的 4 位密码
    @MainActor
    func verifyServerPin(_ memberID: UUID, _ pin: String) async throws -> Bool {
        guard let client = server, let backendID = RemoteID.backendID(memberID, as: .member) else { return false }
        return try await client.verifyPin(memberID: backendID, pin: pin)
    }
}
