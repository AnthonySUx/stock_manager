import SwiftUI

struct AuthError: Error {
    enum Field { case name, email, password, code }
    let field: Field
    let message: String
}

extension AppStore {

    // MARK: Auth（家庭账号 + 选人）

    /// 演示家庭账号：登进来停在成员选择页
    func loginDemo() {
        guard !isServerMode else { return }
        let content = MockData.Content(language)
        let demo = MockData.demoFamily(language: content.language)
        resetLocalHouseholdState(content)
        apply(demo)
        demoDataLanguage = content.language
        account = Account(email: MockData.demoEmail)
        familyAccountEmail = MockData.demoEmail
        switchMember()
    }

    /// A rebuilt household has new IDs, so in-flight work must not refer to the previous fixture.
    private func resetLocalHouseholdState(_ content: MockData.Content) {
        for timer in cookTimers { timerNotifier.remove(timer) }
        cookTimers = []
        cookSessions = []
        cookNote = ""
        dismissedSuggestions = []
        discardIntake()
        explore.task?.cancel()
        explore = ExploreSession()
        pendingNotice = nil
        toast = nil
        banner = nil
        itemDraft = nil
        lastSubcategoryID = nil
        lastUnit = content.unit("个")
        lastLocation = content.name("冰箱冷藏")
        expiringDays = 2
        defaultThresholdDays = 3
        nextShoppingDate = .day(1)
        shoppingIntervalDays = 7
        timezoneCity = content.timezoneCity
        tastePrefs = [content.name("家常"), content.name("下饭")]
        recipeSegment = .library
        viewingMeal = .suggested()
        simulateOffline = false
    }

    func login(email: String, password: String) throws {
        let e = email.trimmingCharacters(in: .whitespaces).lowercased()
        guard !e.isEmpty else { throw AuthError(field: .email, message: L("请填写家庭账号（邮箱或手机号）")) }
        guard password.count >= 6 else { throw AuthError(field: .password, message: L("密码至少 6 位")) }
        guard let pw = MockData.isDemoEmail(e) ? MockData.demoPassword : accounts[e] else { throw AuthError(field: .email, message: L("没有这个家庭账号，可以先注册")) }
        guard pw == password else {
            throw AuthError(field: .password, message: MockData.isDemoEmail(e) ? L("密码不对，再试一次（演示密码 123456）") : L("密码不对，再试一次"))
        }
        let isDemo = MockData.isDemoEmail(e)
        if isDemo && (!MockData.isDemoEmail(familyAccountEmail) || demoDataLanguage != language.resolved) {
            loginDemo()
            return
        }
        account = Account(email: isDemo ? MockData.demoEmail : e)
        currentMemberID = nil      // 每次登录都先选人
    }

    /// 注册 = 建一个家庭账号 + 家庭 + 第一个成员（你自己）
    func registerFamily(familyName: String, email: String, password: String, myName: String, colorHex: UInt32, withSamples: Bool) throws {
        let n = myName.trimmingCharacters(in: .whitespaces)
        let e = email.trimmingCharacters(in: .whitespaces).lowercased()
        guard !n.isEmpty else { throw AuthError(field: .name, message: L("起个家人认得出的名字")) }
        guard e.contains("@") || (e.count == 11 && Int(e) != nil) else { throw AuthError(field: .email, message: L("填邮箱，或 11 位手机号")) }
        guard !MockData.isDemoEmail(e), accounts[e] == nil else { throw AuthError(field: .email, message: L("这个家庭账号已经注册过了，直接登录吧")) }
        guard password.count >= 6 else { throw AuthError(field: .password, message: L("密码至少 6 位")) }
        let m = Member(name: n, emoji: "", colorHex: colorHex, email: "")
        members = [m]
        accounts[e] = password
        account = Account(email: e)
        familyAccountEmail = e
        currentMemberID = m.id
        createFamily(name: familyName.trimmingCharacters(in: .whitespaces), withSamples: withSamples)
    }

    /// 退出家庭账号：回到登录页。数据留在内存里，同一账号再登能接着用
    func logout() {
        account = nil
        currentMemberID = nil
        homePath = []; inventoryPath = []; shoppingPath = []; recipesPath = []; settingsPath = []
        selectedTab = .home
    }

    /// 切换成员：回到成员选择页（不退家庭账号）
    func switchMember() {
        sheet = nil
        currentMemberID = nil
        homePath = []; inventoryPath = []; shoppingPath = []; recipesPath = []; settingsPath = []
        selectedTab = .home
    }

    // MARK: 成员进入密码（4 位数字）

    func checkPin(_ memberID: UUID, _ pin: String) -> Bool { member(memberID)?.pin == pin }

    func setPin(_ pin: String?, for memberID: UUID) {
        guard let i = members.firstIndex(where: { $0.id == memberID }) else { return }
        members[i].pin = pin
    }

    /// 在家庭里加一个成员（只是一个身份，不单独开账号）
    func addMember(name: String, colorHex: UInt32) {
        let m = Member(name: name, emoji: "", colorHex: colorHex, email: "")
        members.append(m)
        family?.memberIDs.append(m.id)
        log(L("添加了成员 \(name)"), symbol: "person.badge.plus")
    }

    // MARK: Family

    func createFamily(name: String, withSamples: Bool) {
        guard account != nil, let meMember = member(meID) ?? members.first else { return }
        let fam = Family(name: name.isEmpty ? L("\(meMember.name)的家") : name, creatorID: meMember.id, memberIDs: [meMember.id], inviteCode: MockData.newInviteCode())
        let content = MockData.Content(language)
        let sample = MockData.demoFamily(owner: meMember, language: content.language)
        resetLocalHouseholdState(content)
        categories = sample.categories
        items = withSamples ? sample.items : []
        recipes = withSamples ? sample.recipes : sample.recipes.filter { $0.source == .howToCook }
        managedLocations = sample.locations
        shoppingCategories = sample.shoppingCategories
        shopping = []; menu = []; cookware = []
        history = []
        cookHistory = [:]
        demoDataLanguage = nil
        activities = [Activity(memberID: meMember.id, text: L("创建了家庭「\(fam.name)」"), symbol: "house", date: .now)]
        family = fam
        currentMemberID = meMember.id
        loadedKeys.removeAll()
    }

    func apply(_ d: MockData.Bundle) {
        members = d.members
        family = d.family
        categories = d.categories
        items = d.items
        recipes = d.recipes
        cookware = d.cookware
        shopping = d.shopping
        shoppingCategories = d.shoppingCategories
        menu = d.menu
        activities = d.activities
        cookHistory = d.cookHistory
        managedLocations = d.locations
        for l in d.items.map(\.location) { ensureLocation(l) }
        history = d.items.prefix(12).map { HistoryEntry(name: $0.name, unit: $0.unit, subcategoryID: $0.subcategoryID, location: $0.location, lastQty: $0.quantity) }
        loadedKeys.removeAll()
    }

    func chooseMember(_ id: UUID) {
        currentMemberID = id
        homePath = []
    }

    func removeMember(_ id: UUID) {
        guard isCreator, id != meID else { return }
        let name = memberName(id)
        family?.memberIDs.removeAll { $0 == id }
        log(L("将 \(name) 移出了家庭"), symbol: "person.badge.minus")
    }

    func transferCreator(to id: UUID) {
        guard isCreator else { return }
        family?.creatorID = id
        log(L("把管理权交给了 \(memberName(id))"), symbol: "crown")
    }

    /// 解散家庭（只有创建者、且只剩自己时）：回到「建家庭」
    func leaveFamily() {
        guard let fam = family, fam.memberIDs.count <= 1, isCreator else { return }
        family = nil
        homePath = []; inventoryPath = []; shoppingPath = []; recipesPath = []; settingsPath = []
        selectedTab = .home
    }

    func regenerateInvite() {
        family?.inviteCode = MockData.newInviteCode()
    }

    // MARK: Cookware

    func addCookware(names: [String], quantity: Int?, note: String) {
        for n in names where !n.isEmpty && !hasTool(n) {
            cookware.append(Cookware(name: n, quantity: quantity, note: note, addedBy: meID))
        }
        log(L("添加了厨具：\(names.joined(separator: listSep))"), symbol: "frying.pan")
    }

    // MARK: Today's menu

    var activeMenu: [MenuEntry] { menu.filter { !$0.isRejected } }
    var rejectedMenu: [MenuEntry] { menu.filter(\.isRejected) }

    func isOnMenu(_ recipeID: UUID) -> Bool { activeMenu.contains { $0.recipeID == recipeID } }

    func meal(of recipeID: UUID) -> MealSlot? { activeMenu.first { $0.recipeID == recipeID }?.meal }

    /// 有餐次的菜单分组（只返回有菜的餐次）
    var menuByMeal: [(meal: MealSlot, entries: [MenuEntry])] {
        MealSlot.allCases.compactMap { m in
            let e = activeMenu.filter { $0.meal == m }
            return e.isEmpty ? nil : (m, e)
        }
    }

    /// 这一餐里还没做的菜：一进菜单就能做，不需要任何人确认；意见（reaction）也不影响
    func cookableEntries(_ meal: MealSlot) -> [MenuEntry] { activeMenu.filter { $0.meal == meal && !$0.isCooked } }

    /// 菜单上同一道菜的那一条（没驳回的）
    func activeEntry(for recipeID: UUID) -> MenuEntry? { activeMenu.first { $0.recipeID == recipeID } }

    /// 「今天做什么」那颗加号/勾：没加就加；加过了再点就取消（改主意，不是驳回：不问理由、不留驳回记录）
    func toggleMenu(_ recipeID: UUID, origin: MenuOrigin) {
        guard let e = activeEntry(for: recipeID) else { requestAddToMenu(recipeID, origin: origin); return }
        let name = recipe(recipeID)?.name ?? ""
        if e.isCooked { showToast(L("「\(name)」已经做好了"), symbol: "info.circle"); return }
        guard e.proposedBy == meID else {
            // 别人加的菜不能靠这颗勾拿下；要拿下是做饭的人在菜单里驳回
            showToast(L("「\(name)」是\(memberName(e.proposedBy))加的，要拿下请在今日菜单里驳回"), symbol: "info.circle")
            return
        }
        cancelMyMenuEntry(e.id)
    }

    /// 取消自己加的菜：直接从菜单里拿掉
    func cancelMyMenuEntry(_ id: UUID) {
        guard let i = menu.firstIndex(where: { $0.id == id }), menu[i].proposedBy == meID else { return }
        let name = recipe(menu[i].recipeID)?.name ?? ""
        commit("取消加入", toast: L("已取消加入「\(name)」")) {
            self.menu.remove(at: i)
        }
    }

    /// 点 reaction：没表态 → 挂上；点同一个 → 撤掉；点别的 → 改成那个
    func react(_ entryID: UUID, _ r: MenuReaction) {
        guard let i = menu.firstIndex(where: { $0.id == entryID }) else { return }
        let me = meID
        commit("表态", toast: nil) {
            if self.menu[i].reactions[me] == r { self.menu[i].reactions[me] = nil } else { self.menu[i].reactions[me] = r }
        }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /// 加入今日菜单：先选餐次（统一走 AddToMenuSheet）
    func requestAddToMenu(_ recipeID: UUID, origin: MenuOrigin) {
        if isOnMenu(recipeID) { showToast(L("已经在今日菜单里了"), symbol: "info.circle"); return }
        sheet = .addToMenu(recipeID, origin)
    }

    func propose(_ recipeID: UUID, origin: MenuOrigin, meal: MealSlot = .suggested()) {
        guard !isOnMenu(recipeID), let r = recipe(recipeID) else {
            showToast(L("已经在今日菜单里了"), symbol: "info.circle")
            return
        }
        commit("加入今日菜单", toast: L("已加入\(meal.title)，全家可见")) {
            self.menu.append(MenuEntry(recipeID: recipeID, meal: meal, proposedBy: self.meID, proposedAt: .now, origin: origin))
            self.log(L("提议\(meal.title)吃「\(r.name)」"), symbol: "fork.knife")
        }
    }

    func confirmMenu(_ id: UUID) {
        guard let i = menu.firstIndex(where: { $0.id == id }) else { return }
        let name = recipe(menu[i].recipeID)?.name ?? ""
        commit("确认菜单", toast: L("已确认「\(name)」")) {
            self.menu[i].status = .confirmed(by: self.meID)
            self.log(L("确认了\(self.menu[i].meal.title)吃「\(name)」"), symbol: "checkmark.circle")
        }
    }

    func rejectMenu(_ id: UUID, reason: String) -> Bool {
        guard let i = menu.firstIndex(where: { $0.id == id }) else { return false }
        let name = recipe(menu[i].recipeID)?.name ?? ""
        return commit("驳回菜单", toast: L("已驳回「\(name)」，记录已保留")) {
            self.menu[i].status = .rejected(by: self.meID, reason: reason, at: .now)
            self.log(L("驳回了「\(name)」：\(reason)"), symbol: "hand.raised")
        }
    }

    func withdrawMenu(_ id: UUID) {
        guard let i = menu.firstIndex(where: { $0.id == id }) else { return }
        let name = recipe(menu[i].recipeID)?.name ?? ""
        commit("撤回提议", toast: L("已撤回「\(name)」")) {
            self.menu.remove(at: i)
            self.log(L("撤回了「\(name)」的提议"), symbol: "arrow.uturn.backward")
        }
    }

    func restoreMenu(_ id: UUID) {
        guard let i = menu.firstIndex(where: { $0.id == id }) else { return }
        commit("重新提议", toast: L("已重新放回今日菜单")) {
            self.menu[i].status = .proposed
            self.menu[i].proposedBy = self.meID
            self.menu[i].proposedAt = .now
        }
    }

    // MARK: Data

    func deleteAllData() {
        items = []; shopping = []; menu = []; cookHistory = [:]
        recipes.removeAll { $0.source == .user }
        cookware = []
        history = []
        log(L("删除了家庭的全部库存、购物清单和自建菜谱"), symbol: "trash")
    }

    func resetDemo() {
        guard isDemoFamily else { return }
        loginDemo()
        currentMemberID = members.first?.id
        showToast(L("已恢复演示数据"))
    }

    func exportText() -> String {
        var lines: [String] = [L("\(AppInfo.displayName) · 数据导出"), L("家庭：\(family?.name ?? "-")"), L("导出时间：\(Date().formatted(date: .numeric, time: .shortened))"), ""]
        lines.append(L("【库存 \(items.count) 项】"))
        for i in items { lines.append(L("\(i.name)\t\(qtyText(i.quantity, i.unit))\t\(categoryPath(i.subcategoryID))\t\(i.location)\t\(expiryLabel(i) ?? "无过期日")")) }
        lines.append(""); lines.append(L("【购物清单 \(shopping.count) 项】"))
        for s in shopping { lines.append(L("\(s.isDone ? "[已买]" : "[待买]") \(s.name) \(s.quantity.map { s.quantityText($0) } ?? s.unit)\t\(s.source.label)")) }
        lines.append(""); lines.append(L("【菜谱 \(recipes.count) 道】"))
        for r in recipes { lines.append("\(r.name)\t\(r.source.rawValue)\t\(r.ingredients.map(\.name).joined(separator: listSep))") }
        lines.append(""); lines.append(L("【厨具 \(cookware.count) 件】"))
        lines.append(cookware.map(\.name).joined(separator: listSep))
        return lines.joined(separator: "\n")
    }
}

// MARK: - Shopping

struct ShoppingDraft {
    var name = ""
    var quantity = ""
    var unit = ""
    var note = ""
    var source: ShoppingSource = .manual
    var linkedItemID: UUID?
    /// 「现在就要买」：从菜谱缺料、备菜缺口进来的会带上
    var forToday = false
    var categoryID: UUID?
}

extension AppStore {

    var pendingShopping: [ShoppingItem] { shopping.filter { !$0.isDone } }
    /// 待买里「现在就要买」的一组
    var buyNowShopping: [ShoppingItem] { pendingShopping.filter(\.forToday) }
    /// 待买里日常的那一组
    var laterShopping: [ShoppingItem] { pendingShopping.filter { !$0.forToday } }

    /// 日常待买按分类分组：分类顺序 = 用户排的顺序，最后是「未分类」；空分类不显示
    var laterShoppingGroups: [(category: ShoppingCategory?, items: [ShoppingItem])] {
        let later = laterShopping
        var out: [(ShoppingCategory?, [ShoppingItem])] = shoppingCategories.compactMap { c in
            let its = later.filter { $0.categoryID == c.id }
            return its.isEmpty ? nil : (c, its)
        }
        let none = later.filter { id in id.categoryID == nil || !shoppingCategories.contains { $0.id == id.categoryID } }
        if !none.isEmpty { out.append((nil, none)) }
        return out
    }

    func shoppingCategory(_ id: UUID?) -> ShoppingCategory? { shoppingCategories.first { $0.id == id } }

    func addShoppingCategory(_ name: String) -> UUID {
        let c = ShoppingCategory(name: name)
        shoppingCategories.append(c)
        return c.id
    }

    func renameShoppingCategory(_ id: UUID, to name: String) {
        guard let i = shoppingCategories.firstIndex(where: { $0.id == id }) else { return }
        shoppingCategories[i].name = name
    }

    /// 删分类：物品不删，落回「未分类」
    func deleteShoppingCategory(_ id: UUID) {
        shoppingCategories.removeAll { $0.id == id }
        for i in shopping.indices where shopping[i].categoryID == id { shopping[i].categoryID = nil }
    }

    func moveShopping(_ itemID: UUID, to categoryID: UUID?) {
        guard let i = shopping.firstIndex(where: { $0.id == itemID }) else { return }
        shopping[i].categoryID = categoryID
    }

    /// 新加物品时按名字猜一个分类（只在有同名预置分类时生效，猜不到就未分类）
    func guessShoppingCategory(for name: String) -> UUID? {
        let sub = ingredientMatcher.guessSubcategoryName(name) ?? ""
        let map: [String: String] = ["蔬菜": "蔬菜水果", "水果": "蔬菜水果", "菌菇": "蔬菜水果",
                                     "肉禽": "肉蛋水产", "水产": "肉蛋水产", "蛋奶": "肉蛋水产", "豆制品": "肉蛋水产",
                                     "主食": "粮油调味", "调味": "粮油调味", "干货": "粮油调味",
                                     "纸品": "日用品", "厨房耗材": "日用品", "洗涤": "日用品", "洗护": "日用品", "口腔": "日用品", "清洁工具": "日用品"]
        guard let target = map[sub] else { return nil }
        return shoppingCategories.first { $0.name == target }?.id
    }

    /// 清单外补登一件：直接记成「已买」，返回它的 ID（随后进入库审核）
    func addOffListBought(name: String, qty: Double, unit: String) -> UUID {
        var s = ShoppingItem(name: name, quantity: nil, unit: unit, source: .manual, boughtQty: qty, isDone: true, addedBy: meID, doneBy: meID)
        s.offList = true
        s.reconciled = true
        s.categoryID = guessShoppingCategory(for: name)
        shopping.insert(s, at: 0)
        log(L("补登了清单外买的 \(name) \(qtyText(qty, unit))"), symbol: "plus.circle")
        return s.id
    }
    var doneShopping: [ShoppingItem] { shopping.filter(\.isDone) }

    func shoppingItem(_ id: UUID) -> ShoppingItem? { shopping.first { $0.id == id } }

    /// 已在清单（未买）里的同名项
    func pendingShopping(named name: String) -> ShoppingItem? {
        pendingShopping.first { ingredientMatcher.sameIngredient($0.matchName, name) }
    }

    /// 清单上（未买）所有和这个名字算同一样东西的
    func pendingShoppingMatches(_ name: String) -> [ShoppingItem] {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return [] }
        return pendingShopping.filter { ingredientMatcher.sameIngredient($0.matchName, n) }
    }

    /// 加购物项时查重（#17）。连服务器时以服务器的规则为准（同名、同义词：egg = 鸡蛋，不做子串匹配，
    /// GET /api/restock/duplicates），再补上这台设备上还没传上去的；查不到服务器时只用本机的规则
    @MainActor
    func shoppingDuplicates(for name: String) async -> [ShoppingItem] {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return [] }
        var found: [ShoppingItem] = []
        if let client = server, let result = try? await client.restockDuplicates(name: n) {
            let mapper = RemoteMapper(members: members, actingMemberID: meID)
            for c in result.candidates where c.status == "pending" {
                let id = RemoteID.uuid(.restock, c.id)
                let local = shopping.first { $0.id == id || createdIDs[$0.id] == c.id }
                if let local, local.isDone { continue }
                found.append(local ?? mapper.shopping(c))
            }
        }
        for s in pendingShoppingMatches(n) where !found.contains(where: { $0.id == s.id }) { found.append(s) }
        return found
    }

    @discardableResult
    func addToShopping(name: String, qty: Double?, unit: String, source: ShoppingSource, linkedItemID: UUID? = nil,
                       silent: Bool = false, sourceName: String? = nil, unitSource: UnitSource = .stored) -> Bool {
        let matchName = sourceName ?? name
        if let existing = pendingShopping(named: matchName) {
            if !silent { showToast(L("清单里已有「\(existing.name)」"), symbol: "info.circle") }
            return false
        }
        var s = ShoppingItem(name: name, quantity: qty, unit: unit, source: source, addedBy: meID, linkedItemID: linkedItemID,
                             sourceName: sourceName, unitSource: unitSource)
        s.categoryID = guessShoppingCategory(for: matchName)
        // 菜谱缺料、备菜缺口加进来的，就是为今天这顿饭买的：加入时打上「现在就要买」
        if case .recipeGap = source { s.forToday = true }
        return commit("加入购物清单", toast: silent ? nil : L("已加入购物清单")) {
            self.shopping.insert(s, at: 0)
            self.log(L("把 \(name) 加入了购物清单"), symbol: "cart.badge.plus")
        }
    }

    func acceptSuggestion(_ s: RestockSuggestion) {
        addToShopping(name: s.item.name, qty: s.qty, unit: s.item.unit, source: .restock, linkedItemID: s.item.id)
    }

    func dismissSuggestion(_ s: RestockSuggestion) {
        dismissedSuggestions.insert(s.item.id)
        showToast(L("这次先不提醒 \(s.item.name)"), symbol: "bell.slash", action: ToastAction(label: L("撤销")) { [weak self] in
            self?.dismissedSuggestions.remove(s.item.id)
        })
    }

    /// 勾掉 = 落到「已买」。不问买齐没有；买到多少默认按清单数量，之后在已买区里调
    func markDone(_ id: UUID, done: Bool = true) {
        guard let i = shopping.firstIndex(where: { $0.id == id }) else { return }
        shopping[i].isDone = done
        shopping[i].doneBy = done ? meID : nil
        if done {
            shopping[i].boughtQty = max(shopping[i].boughtQty, shopping[i].quantity ?? 1)
            log(L("买到了 \(shopping[i].name)"), symbol: "checkmark.circle")
        } else if shopping[i].stockedQty <= 0 {
            // 移回待买：没入过库的，已买数量回到勾之前（部分买到的保留）
            shopping[i].reconciled = false
        }
    }

    /// 待买里点一下：直接落到「已买」，不弹询问；给一个撤销
    func markBought(_ id: UUID) {
        guard let before = shoppingItem(id) else { return }
        guard commit("勾选", toast: nil, { self.markDone(id) }) else { return }
        showToast(L("\(before.name) 已放进「已买」"), symbol: "checkmark.circle", action: ToastAction(label: L("撤销")) { [weak self] in
            guard let self, let i = self.shopping.firstIndex(where: { $0.id == id }) else { return }
            self.commit("撤销", toast: nil) { self.shopping[i] = before }
        })
    }

    /// 已买区「调数量」：实际买到多少
    func setBoughtQty(_ id: UUID, qty: Double) {
        guard let i = shopping.firstIndex(where: { $0.id == id }) else { return }
        shopping[i].boughtQty = max(shopping[i].stockedQty, qty)
    }

    /// 入库审核时对账：差额要 → 按原物品放回待买；不要 → 这件结束
    func settleShortfall(_ id: UUID, keepRest: Bool, shortfall: Double) {
        guard let i = shopping.firstIndex(where: { $0.id == id }) else { return }
        shopping[i].reconciled = true
        let s = shopping[i]
        guard keepRest, shortfall > 0 else { return }
        if !isServerMode, pendingShopping(named: s.matchName) != nil { return }
        var rest = ShoppingItem(name: s.name, quantity: shortfall, unit: s.unit, source: s.source, addedBy: s.addedBy, addedAt: .now,
                                note: s.note, linkedItemID: s.linkedItemID, sourceName: s.sourceName, unitSource: s.unitSource)
        rest.forToday = s.forToday
        rest.categoryID = s.categoryID
        rest.notePhotos = PhotoStore.copy(s.notePhotos, toShopping: rest.id)
        if isServerMode { shopping[i].remainderID = rest.id }
        shopping.insert(rest, at: 0)
        log(L("把 \(s.name) 还差的 \(s.quantityText(shortfall)) 放回了待买"), symbol: "arrow.uturn.backward")
    }

    func partialBuy(_ id: UUID, qty: Double) {
        guard let i = shopping.firstIndex(where: { $0.id == id }) else { return }
        shopping[i].boughtQty += qty
        if let q = shopping[i].quantity, shopping[i].boughtQty >= q { shopping[i].isDone = true; shopping[i].doneBy = meID }
        log(L("买到了部分 \(shopping[i].name)（\(shopping[i].quantityText(qty))）"), symbol: "circle.lefthalf.filled")
    }

    func deleteShopping(_ id: UUID) {
        guard let i = shopping.firstIndex(where: { $0.id == id }) else { return }
        let removed = shopping.remove(at: i)
        showToast(L("已移除 \(removed.name)"), symbol: "trash", action: ToastAction(label: L("撤销")) { [weak self] in
            guard let self else { return }
            if self.undoDeleteFromTrash(.restock, removed.id, name: removed.name) { return }
            self.commit("撤销", toast: nil) { self.shopping.insert(removed, at: min(i, self.shopping.count)) }
        })
    }

    func stockInDefaults(for row: ShoppingItem) -> (source: InventoryItem?, category: UUID?) {
        guard isServerMode else {
            let target = existingItem(named: row.name, unit: row.unit)
            return (target, target?.subcategoryID)
        }
        let linked = row.linkedItemID.flatMap { item($0) }
        // 同名批次只提供表单默认值，不能成为联网入库的合并目标。
        func validCategory(_ id: UUID?) -> UUID? {
            guard let id, backendID(id, .category) != nil else { return nil }
            return id
        }
        let category = validCategory(row.stockCategoryID) ?? validCategory(linked?.subcategoryID)
        if let linked, let category { return (linked, category) }
        let match = existingItem(named: row.name, unit: row.unit, newest: true)
        return (linked ?? match, category ?? validCategory(match?.subcategoryID) ?? validCategory(guessSubcategory(for: row.name)))
    }

    struct StockInEntry {
        let shoppingID: UUID
        var name: String
        var qty: Double
        var unit: String
        var location: String
        var expiry: Date?
        var mergeTargetID: UUID?
        var stockCategoryID: UUID?
    }

    /// 购买完成入库：按“已买未入库”数量入库，重复点击不会重复加
    /// reviewed = 从入库审核表单来的：表单里核对过的数量就是实际买到的数量
    func stockIn(_ entries: [StockInEntry], reviewed: Bool = false) -> Int {
        var count = 0
        for e in entries {
            guard let si = shopping.firstIndex(where: { $0.id == e.shoppingID }) else { continue }
            let category: UUID?
            if isServerMode {
                category = e.stockCategoryID ?? stockInDefaults(for: shopping[si]).category
                guard let category, backendID(category, .category) != nil else { continue }
            } else {
                category = nil
            }
            if reviewed, shopping[si].isDone {
                // 审核时改了数量：以审核为准（多买了就记多买的）
                shopping[si].boughtQty = shopping[si].stockedQty + e.qty
            }
            let allowed = shopping[si].unstockedQty
            guard allowed > 0, e.qty > 0 else { continue }
            let qty = min(e.qty, allowed)
            if !isServerMode, let target = e.mergeTargetID, items.contains(where: { $0.id == target }) {
                mergeInto(target, qty: qty, expiry: e.expiry)
            } else {
                if isServerMode, shopping[si].unit.isEmpty {
                    shopping[si].setUnit(e.unit.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                let row = shopping[si]
                let item = InventoryItem(name: e.name, quantity: qty, unit: isServerMode ? row.unit : e.unit, subcategoryID: category ?? guessSubcategory(for: e.name),
                                         expiry: e.expiry, location: e.location, createdBy: meID)
                if isServerMode { shopping[si].stockedItemID = item.id }
                addItem(item)
            }
            shopping[si].stockedQty += qty
            if !shopping[si].isDone, let q = shopping[si].quantity, shopping[si].boughtQty >= q { shopping[si].isDone = true }
            count += 1
        }
        return count
    }
}
