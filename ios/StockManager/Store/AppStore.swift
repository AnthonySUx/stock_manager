import SwiftUI
import Observation

enum AppPhase: Hashable { case auth, familySetup, profilePicker, main }
enum AppTab: Hashable { case home, inventory, shopping, recipes, settings }
enum RecipeSegment: String, CaseIterable, Hashable {
    case library = "菜谱库", explore = "探索"
    var title: String { LD(rawValue) }
}

struct ToastAction { let label: String; let run: () -> Void }

struct Toast: Identifiable {
    let id = UUID()
    var text: String
    var symbol: String
    var isError = false
    var action: ToastAction?
}

/// 一道菜的扣库存一样都没扣成，等用户确认后只记做过
struct CookOffer {
    let recipeID: Int
    let name: String
    let note: String?
    let mealID: Int?
}

/// 一次没写进服务器的做饭请求
struct FailedCook {
    let label: String
    let reason: String
    let retry: () -> Void
}

enum CookBannerKind { case failed, offer }

struct NetworkBanner: Identifiable {
    let id = UUID()
    var message: String
    var retry: (() -> Void)?
    /// 按钮上的字，默认「重试」
    var actionTitle = L("重试")
    var reedit: SheetRoute?
}

enum AppError: LocalizedError {
    case offline, server
    var errorDescription: String? {
        switch self {
        case .offline: return L("网络好像断开了。检查一下 Wi‑Fi 或蜂窝数据，然后点重试。")
        case .server: return L("服务器暂时不可用，不是你的问题。稍等一会儿再试。")
        }
    }
}

enum Route: Hashable {
    case item(UUID)
    case inventoryList(StatusFilter)
    case attentionStock
    case recipe(UUID)
    case recommendations
    case cookware
    case family
    case account
    case reminders
    case categories
    case timezone
    case theme
    case aiSettings
    case privacy
    case export
    case mealPlan
    /// 餐计划从某一天开始的 7 天（日历里点一顿饭）
    case mealPlanFrom(Date)
    case calendar
    case wishes
    case locations
    case activity
    case server
    case notePhotos
    case language
    case trash
}

enum RecipeEditorMode: Hashable {
    case new
    case edit(UUID)
    case fork(UUID)
    case draft(Recipe)

    static var blankRecipe: Recipe {
        Recipe(name: "", emoji: "", category: "家常菜", source: .user, minutes: 20, servings: 2,
               difficulty: "简单", ingredients: [], tools: [], steps: [])
    }
}

enum SheetRoute: Identifiable {
    case recoverItem(UUID?, ItemDraft, original: ItemDraft?)
    case recoverShopping(UUID?, ShoppingDraft, NotePhotoEdits, original: ShoppingDraft?)
    case addItem(ItemDraft?)
    case editItem(UUID)
    case consume(UUID)
    case fixExpiry(UUID)
    case aiIntake
    case addShopping(ShoppingDraft?)
    case editShopping(UUID)
    case stockIn([UUID])
    case partialBuy(UUID)
    case adjustBought(UUID)
    case recipeEditor(RecipeEditorMode)
    case cook(UUID, UUID?)
    /// 从餐计划里的一顿饭开始做（按这顿饭的 id）
    case cookMeal(UUID)
    /// 放弃做饭、食材用掉了：核对扣多少（按做饭进度的 key）
    case cookLeftovers(String)
    case addToMenu(UUID, MenuOrigin)
    case menuPicker
    case memberPicker
    case enableAI
    case addCookware
    case editCookware(UUID)

    var id: String {
        switch self {
        case .recoverItem: return "recoverItem"
        case .recoverShopping: return "recoverShopping"
        case .addItem: return "addItem"
        case .editItem(let id): return "editItem\(id)"
        case .consume(let id): return "consume\(id)"
        case .fixExpiry(let id): return "fixExpiry\(id)"
        case .aiIntake: return "ai"
        case .addShopping: return "addShopping"
        case .editShopping(let id): return "editShopping\(id)"
        case .stockIn(let ids): return "stockIn\(ids.map(\.uuidString).joined())"
        case .partialBuy(let id): return "partial\(id)"
        case .adjustBought(let id): return "adjustBought\(id)"
        case .recipeEditor(let m): return "editor\(m.hashValue)"
        case .cook(let id, _): return "cook\(id)"
        case .cookMeal(let m): return "cookMeal\(m)"
        case .cookLeftovers(let key): return "cookLeftovers\(key)"
        case .addToMenu(let id, _): return "addToMenu\(id)"
        case .menuPicker: return "menuPicker"
        case .memberPicker: return "memberPicker"
        case .enableAI: return "enableAI"
        case .addCookware: return "addCookware"
        case .editCookware(let id): return "editCookware\(id)"
        }
    }
}

@Observable
final class AppStore {

    // MARK: Session
    /// 家庭账号 → 密码（本地模拟，没有后端）
    var accounts: [String: String] = [:]
    /// 内存里这份家庭数据属于哪个家庭账号（退出登录后再登同一个账号能接着用）
    var familyAccountEmail: String?
    var demoDataLanguage: AppLanguage?
    var isDemoFamily: Bool { !isServerMode && MockData.isDemoEmail(account?.email) }
    var account: Account?
    var family: Family?
    var currentMemberID: UUID?
    var members: [Member] = []

    // MARK: Account（#208）
    /// 当前登录的账号（服务器模式）。演示家庭时为 nil
    var signedInAccount: SavedAccount?
    /// 当前账号能进的空间（个人空间在前）
    var spaces: [API.Space] = []
    /// A space is opening: the switcher shows progress and ignores more taps.
    var switchingSpace = false
    var spaceRecovery: Task<Void, Never>?
    /// 会话失效后回到登录页时预填的账号
    var reloginAccount: SavedAccount?
    /// 账号列表改了（登录、退出、会话失效）：让账号页重新读一遍
    var accountsRevision = 0

    // MARK: Server（连家里的服务器时）
    /// 非 nil = 数据来自家庭服务器；nil = 演示数据
    var server: APIClient? {
        didSet { invalidateRecommendations(.inventory) }
    }
    @ObservationIgnored var refreshingIngredientLexicon = false
    var serverIngredientLexicon: IngredientLexicon? {
        didSet {
            if oldValue !== serverIngredientLexicon { invalidateRecommendations(.inventory) }
        }
    }
    /// 家里的时区（服务器设置里的 IANA 名）。「N 天前吃过」按家里的今天算
    var serverHouseholdZone: String?
    var serverHouseholdLocale: String? {
        didSet {
            if oldValue != serverHouseholdLocale { invalidateRecommendations(.inventory) }
        }
    }

    var ingredientMatcher: Matcher.Ingredients {
        Matcher.Ingredients(lexicon: isServerMode ? (serverIngredientLexicon ?? .bundled) : .bundled,
                            householdLocale: isServerMode ? serverHouseholdLocale :
                                (demoDataLanguage ?? language).serverLocale)
    }

    /// 服务器开了哪些 AI（/api/capabilities）：文字识别、看图、语音转文字
    var serverAI: API.Capabilities.AI?
    /// 扣库存确认页上写的做饭笔记，随下一次做饭记录发出去（发完清空）
    var cookNote = ""
    /// 正在从服务器加载（首次连接、启动恢复、刷新）
    var syncing = false
    @ObservationIgnored var serverReloadWaiters: [CheckedContinuation<Void, Never>] = []
    /// 上次从服务器拉完数据的时间
    var lastSync: Date?
    /// 已经拉过步骤等详情的菜谱与其服务器版本
    var recipeDetailsLoaded: Set<UUID> = []
    var recipeDetailVersions: [UUID: String] = [:]
    var recipeListLocale: String?
    var recipeLocaleRevision = 0
    /// 这台设备新建、已经存到服务器上的记录：本机 id → 后端 id
    var createdIDs: [UUID: Int] = [:]
    /// 这台设备上新建、「新建」请求还在排队的饭（#115）。刷新时只留这些没有后端 id 的饭
    var mealsAwaitingCreate: Set<UUID> = []
    /// 写回服务器的请求排成一条队，按顺序发
    var syncChain: Task<Void, Never>?
    /// 还没发完的写入数
    var pendingWrites = 0
    var queuedWrites = 0
    @ObservationIgnored var creationIssues: [UUID: CreationIssue] = [:]
    var writeRevision = 0
    var refreshRequested = false
    var moveWrite = FormWriteIdentity()
    var writeFailureRevision = 0
    var isChangingAccount = false
    var isChangingServerContext: Bool { isChangingAccount || switchingSpace || spaceRecovery != nil }

    var phase: AppPhase {
        if account == nil { return .auth }
        if family == nil { return .familySetup }
        if currentMemberID == nil { return .profilePicker }
        return .main
    }

    // MARK: Shared family data
    var categories: [CategoryGroup] = [] {
        didSet { invalidateRecommendations(.inventory) }
    }
    var items: [InventoryItem] = [] {
        didSet { invalidateRecommendations(.inventory) }
    }
    var recipes: [Recipe] = [] {
        didSet { invalidateRecommendations(.recipes) }
    }
    var cookware: [Cookware] = [] {
        didSet { invalidateRecommendations(.scores) }
    }
    var shopping: [ShoppingItem] = []
    /// 购物分类（预置几个常用的，可改可删）
    var shoppingCategories: [ShoppingCategory] = ShoppingCategory.presets()
    /// 餐计划（#115）：连服务器时来自 /api/meals，今日菜单是其中今天的那几顿
    var meals: [PlannedMeal] = []
    /// 想吃清单（#116）：还没排进餐计划、也没不采纳的。连服务器时来自 /api/wishes
    var wishes: [MealWish] = []
    /// 这台设备刚提的、还在排队上传的想吃：刷新时留着
    var wishesAwaitingCreate: Set<UUID> = []
    /// 往做完的饭里排想吃：本机先改回「打算做」，等服务器回话。都没排成才退回做完
    var pendingReopens: [UUID: PendingReopen] = [:]

    struct PendingReopen {
        /// 改回「打算做」之前这顿就有的菜
        let original: Set<UUID>
        /// 还在等服务器回话的菜
        var waiting: Set<UUID>
    }
    /// 餐计划页从服务器读过的日期段（每段 7 天，按第一天记）
    var loadedMealWeeks: Set<Date> = []
    var activities: [Activity] = []
    var cookHistory: [UUID: Date] = [:] {
        didSet { invalidateRecommendations(.scores) }
    }
    var dismissedSuggestions: Set<UUID> = []
    /// 家里管理的存放位置（可增删改，改名联动所有物品）
    var managedLocations: [String] = MockData.Content(.current).locations

    // Derived state follows the store's UI thread. Only the revision is observed.
    @ObservationIgnored var recommendationCache = RecommendationCache()
    private(set) var recommendationRevision = 0
    @ObservationIgnored var recommendationNow: () -> Date = { .now }
    @ObservationIgnored var recommendationCalendar: () -> Calendar = { .current }

    func invalidateRecommendations(_ input: RecommendationCache.Input) {
        precondition(Thread.isMainThread)
        recommendationCache.invalidate(input)
        recommendationRevision &+= 1
    }

    // MARK: Settings
    var expiringDays = 2 {
        didSet { invalidateRecommendations(.scores) }
    }
    var defaultThresholdDays = 3
    var nextShoppingDate: Date = .day(1)
    var shoppingIntervalDays = 7
    var timezoneCity = "上海" {
        didSet { invalidateRecommendations(.scores) }
    }
    var palette: Palette = .terracotta {
        didSet { ThemeRuntime.palette = palette }
    }
    var appearance: AppearanceMode = .system
    /// 显示语言（#74），存在这台设备上；换了以后整棵界面重建一次
    var language: AppLanguage = AppLanguage.current {
        didSet {
            AppLanguage.apply(language)
            invalidateRecommendations(isServerMode ? .scores : .inventory)
            if isServerMode && oldValue.serverLocale != language.serverLocale {
                recipeDetailsLoaded.removeAll()
                recipeDetailVersions.removeAll()
                recipeLocaleRevision += 1
                let revision = recipeLocaleRevision
                Task { @MainActor in
                    guard recipeLocaleRevision == revision else { return }
                    await refreshFromServer()
                }
            } else if isDemoFamily, demoDataLanguage != language.resolved {
                loginDemo()
            }
        }
    }
    var aiEnabled = true
    var aiConsent = true
    var simulateOffline = false {
        didSet { if simulateOffline { loadedKeys.removeAll() } }
    }
    var tastePrefs: [String] = ["家常", "下饭"] {
        didSet { invalidateRecommendations(.scores) }
    }

    // MARK: Form memory
    var lastSubcategoryID: UUID?
    var lastUnit = "个"
    var lastLocation = L("冰箱冷藏")
    var history: [HistoryEntry] = []

    // MARK: Navigation
    var selectedTab: AppTab = .home
    var homePath: [Route] = []
    var inventoryPath: [Route] = []
    var shoppingPath: [Route] = []
    var recipesPath: [Route] = []
    var settingsPath: [Route] = []
    var recipeSegment: RecipeSegment = .library
    var demoGrouping: String?
    var demoHomeAnchor: String?
    /// 首页今日菜单正在看的餐次（默认是当前时间对应的那一餐）
    var viewingMeal: MealSlot = .suggested()
    var sheet: SheetRoute?
    /// 仅用于截图演示：直接打开统一烹饪的第几步
    var demoMealStage = 0

    // MARK: 没做完的事（主页「继续」）和 AI 任务
    /// 加库存填到一半被关掉的草稿
    var itemDraft: (draft: ItemDraft, at: Date)?
    var intake = IntakeSession()
    @ObservationIgnored var intakePersistence: IntakePersistence?
    @ObservationIgnored var intakeDownloads: IntakeDownloading?
    @ObservationIgnored var intakeNotifier: IntakeNotifying?
    @ObservationIgnored var intakeInForeground = true
    @ObservationIgnored var didRestoreIntake = false
    @ObservationIgnored var pendingIntakeOpen: UUID?
    var intakeJobs: [API.JobSummary] = []
    var intakeJobDeletions: Set<UUID> = []
    @ObservationIgnored var intakeJobsRevision = UUID()
    /// 做到一半的饭（中途暂停的烹饪）
    var cookSessions: [CookSession] = []
    /// 服务器说正在被用着的库存（#282）：库存的服务器 id → 哪几次做饭各用多少
    var stockUses: [Int: [StockUse]] = [:]
    /// 已经结束、还没告诉服务器的做饭（断网时留着，下次刷新再发）
    var pendingReleases: Set<UUID> = []
    @ObservationIgnored var releasesDueAt = Date.distantPast
    /// 排队中的写入里有几个是「正在用」：不显示「正在保存」
    @ObservationIgnored var quietWrites = 0
    /// 做饭计时（`Store/CookTimers.swift`），跨几道菜、App 进后台也不停
    var cookTimers: [CookTimer] = []
    /// 连服务器时：家里是否已经设置过厨具（settings.kitchen_equipment_configured）。设置过、一件都没选也算
    var serverEquipmentConfigured = false {
        didSet { invalidateRecommendations(.scores) }
    }
    /// 服务器没开照片存储（503 media_unavailable）：购物备注照片的入口都藏起来
    var notePhotoStorageOff = false
    @ObservationIgnored var timerNotifier: CookTimerNotifier = AppStore.systemTimerNotifier
    @ObservationIgnored static let systemTimerNotifier = SystemCookTimerNotifier()
    var explore = ExploreSession()
    /// AI 入库弹窗 / 探索页是否正开着：开着就不用再弹「好了」的提示
    var intakeVisible = false
    var exploreVisible = false
    /// 在后台期间完成/失败的任务提示，回到前台再弹
    var pendingNotice: PendingNotice?

    // MARK: Feedback
    var toast: Toast?
    var savingID: UUID?
    var queuedSuccess: Toast?
    var saveFailed = false
    var formToRecover: SheetRoute?
    private var collectingFeedback = false
    private var stagedToast: Toast?
    var banner: NetworkBanner?
    /// 「仍然记为做过」横幅里等着的菜：一顿饭里几道菜都没扣成功时合在一条横幅里，点一次全记上（#113）
    var cookOffers: [CookOffer] = []
/// 做好了、但没写进服务器的几道菜（或放弃时用掉的几样食材）：合在一条横幅里，一次重试
    var failedCooks: [FailedCook] = []
    /// 现在显示的是哪一组做饭横幅
    var cookBanner: (id: UUID, kind: CookBannerKind)?
    var loadedKeys: Set<String> = []

    var aiReady: Bool { aiEnabled && aiConsent }

    // MARK: - Bootstrap (launch arguments for demo / screenshots)

    static func bootstrap() -> AppStore {
        let s = AppStore()
        s.accounts = MockData.accounts()
        let args = ProcessInfo.processInfo.arguments
        func arg(_ k: String) -> String? {
            guard let i = args.firstIndex(of: k), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        if args.contains("-demo") {
            s.loginDemo()
            if !args.contains("-picker") { s.currentMemberID = s.members.first?.id }
        }
        if args.contains("-noCookware") { s.cookware = [] }
        if args.contains("-offline") { s.simulateOffline = true }
        if let t = arg("-tab") {
            s.selectedTab = ["home": .home, "inventory": .inventory, "shopping": .shopping, "recipes": .recipes, "settings": .settings][t] ?? .home
        }
        if let p = arg("-palette"), let pal = Palette(rawValue: p) { s.palette = pal }
        if let screen = arg("-screen") { s.openDemoScreen(screen) }
        if let g = arg("-group") { s.demoGrouping = g }
        if let a = arg("-homeAnchor") { s.demoHomeAnchor = a }
        if let m = arg("-meal"), let v = ["breakfast": MealSlot.breakfast, "lunch": .lunch, "dinner": .dinner][m] { s.viewingMeal = v }
        return s
    }

    func openDemoScreen(_ screen: String) {
        switch screen {
        case "recipe":
            selectedTab = .recipes
            if let r = recipes.first(where: { $0.name == "青椒肉丝" }) { recipesPath = [.recipe(r.id)] }
        case "recipe2":
            selectedTab = .recipes
            if let r = recipes.first(where: { $0.name == "烤箱蜜汁鸡翅" }) { recipesPath = [.recipe(r.id)] }
        case "item":
            selectedTab = .inventory
            if let i = items.first(where: { $0.name == "土鸡蛋" }) { inventoryPath = [.item(i.id)] }
        case "recs": selectedTab = .home; homePath = [.recommendations]
        case "expiring": selectedTab = .home; homePath = [.inventoryList(.expiringSoon)]
        case "explore": selectedTab = .recipes; recipeSegment = .explore
        case "family": selectedTab = .settings; settingsPath = [.family]
        case "cookware": selectedTab = .settings; settingsPath = [.cookware]
        case "locations": selectedTab = .settings; settingsPath = [.locations]
        case "server": selectedTab = .settings; settingsPath = [.server]
        case "mealPrep":
            if let m = demoCookMeal { sheet = .cookMeal(m) }
        case "mealCook":
            if let m = demoCookMeal { sheet = .cookMeal(m); demoMealStage = 2 }
        case "menuPicker": selectedTab = .home; sheet = .menuPicker
        case "mealDeduct":
            if let m = demoCookMeal { sheet = .cookMeal(m); demoMealStage = 1 }
        case "categories": selectedTab = .settings; settingsPath = [.categories]
        case "theme": selectedTab = .settings; settingsPath = [.theme]
        case "reminders": selectedTab = .settings; settingsPath = [.reminders]
        case "mealPlan": selectedTab = .home; homePath = [.mealPlan]
        case "ai": sheet = .aiIntake
        case "addItem": sheet = .addItem(nil)
        case "editItem":
            if let i = items.first(where: { $0.name == "土鸡蛋" }) { sheet = .editItem(i.id) }
        case "noteEdit":
            selectedTab = .shopping
            if let it = shopping.first(where: { $0.name == "香菜" }) { sheet = .editShopping(it.id) }
        case "fixExpiry":
            if let it = expiredItems.first { sheet = .fixExpiry(it.id) }
        case "consume":
            if let i = items.first(where: { $0.name == "土鸡蛋" }) { sheet = .consume(i.id) }
        case "cookOats":
            if let r = recipes.first(where: { $0.name == "周屿的燕麦早餐碗" }) { sheet = .cook(r.id, nil) }
        case "cook":
            if let r = recipes.first(where: { $0.name == "青椒肉丝" }) { sheet = .cook(r.id, nil) }
        case "editor":
            if let r = recipes.first(where: { $0.name == "番茄炒蛋" }) { sheet = .recipeEditor(.edit(r.id)) }
        case "editorText":
            if let r = recipes.first(where: { $0.name == "周屿的燕麦早餐碗" }) { sheet = .recipeEditor(.edit(r.id)) }
        case "recipeText":
            if let r = recipes.first(where: { $0.name == "周屿的燕麦早餐碗" }) { selectedTab = .recipes; recipesPath = [.recipe(r.id)] }
        default: break
        }
    }

    // MARK: - Feedback helpers

    func showToast(_ text: String, symbol: String = "checkmark.circle.fill", error: Bool = false, action: ToastAction? = nil) {
        let t = Toast(text: text, symbol: symbol, isError: error, action: action)
        if collectingFeedback && !error {
            stagedToast = t
            return
        }
        presentToast(t)
    }

    private func presentToast(_ t: Toast) {
        let error = t.isError
        let action = t.action
        withAnimation(Motion.snappy) { toast = t }
        UINotificationFeedbackGenerator().notificationOccurred(error ? .error : .success)
        DispatchQueue.main.asyncAfter(deadline: .now() + (action == nil ? 2 : 4)) { [weak self] in
            if self?.toast?.id == t.id { withAnimation(Motion.snappy) { self?.toast = nil } }
        }
    }

    func showSaveToast(_ text: String, symbol: String = "checkmark.circle.fill", action: ToastAction? = nil) {
        queueFeedback(Toast(text: text, symbol: symbol, action: action))
    }

    // 一批写入共用一个提示，失败后不能被后续成功覆盖。
    func queueFeedback(_ success: Toast?) {
        guard isServerMode && queuedWrites > quietWrites else {
            if let success { presentToast(success) }
            return
        }
        guard !saveFailed else { return }
        if savingID == nil {
            let saving = Toast(text: L("正在保存"), symbol: "arrow.triangle.2.circlepath")
            savingID = saving.id
            toast = saving
        }
        if let success, success.action != nil || queuedSuccess?.action == nil {
            queuedSuccess = success
        }
        if let action = success?.action {
            toast?.action = ToastAction(label: action.label) { [weak self] in
                self?.queuedSuccess = nil
                self?.toast?.action = nil
                action.run()
            }
        }
    }

    func finishSaving() {
        if let savingID, toast?.id == savingID {
            if let queuedSuccess, !saveFailed { presentToast(queuedSuccess) }
            else { toast = nil }
        }
        queuedSuccess = nil
        savingID = nil
        saveFailed = false
    }

    /// 联网时返回 true 只表示已接受操作，最终结果由写入队列通知。
    @discardableResult
    func commit(_ what: String, toast success: String? = L("已保存"), reedit: SheetRoute? = nil, _ change: @escaping () -> Void) -> Bool {
        guard !isChangingServerContext else { return false }
        // 连服务器时：库存和购物清单的改动先在本机生效，再按差异写回服务器（Store+Sync.swift）
        if server != nil && Self.isSyncedWrite(what) {
            let before = syncSnapshot()
            formToRecover = reedit
            collectingFeedback = true
            defer {
                formToRecover = nil
                stagedToast = nil
                collectingFeedback = false
            }
            withAnimation(Motion.snappy) { change() }
            collectingFeedback = false
            // commit 总在主线程调用：当场检查并排进写入队列，紧接着的下一个改动一定排在它后面
            if let problem = MainActor.assumeIsolated({ pushChanges(since: before, what: what) }) {
                // 写不了：撤回本机改动，表单保持打开，说明原因
                withAnimation(Motion.snappy) {
                    restore(before)
                    banner = NetworkBanner(message: problem, retry: nil)
                }
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                return false
            }
            queueFeedback(stagedToast ?? success.map { Toast(text: $0, symbol: "checkmark.circle.fill") })
            return true
        }
        // 还没接上的（做饭扣库存、改菜谱、改设置等）先拦下；只存在本机的（菜单、做饭进度等）照常
        if server != nil && !Self.localOnlyWrites.contains(what) {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            withAnimation(Motion.snappy) {
                banner = NetworkBanner(message: L("「\(LD(what))」要写回家里的服务器，这一步还在接入，这次没有保存。"), retry: nil)
            }
            return false
        }
        if simulateOffline {
            withAnimation(Motion.snappy) {
                banner = NetworkBanner(message: L("网络连接不上，「\(LD(what))」还没保存。你填的内容都还在，恢复网络后点重试。"), retry: { [weak self] in
                    guard let self else { return }
                    if self.commit(what, toast: success, change) { self.banner = nil }
                })
            }
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            return false
        }
        withAnimation(Motion.snappy) { change() }
        if let success { showToast(success) }
        return true
    }

    func load(_ key: String) async throws {
        try await Task.sleep(nanoseconds: 350_000_000)
        if simulateOffline { throw AppError.offline }
        _ = await MainActor.run { loadedKeys.insert(key) }
    }

    // MARK: - Members

    var meID: UUID { currentMemberID ?? family?.creatorID ?? members.first?.id ?? UUID() }
    var me: Member? { member(meID) }
    var familyMembers: [Member] {
        guard let family else { return [] }
        return family.memberIDs.compactMap { member($0) }
    }
    var isCreator: Bool { family?.creatorID == meID }

    func member(_ id: UUID?) -> Member? {
        guard let id else { return nil }
        return members.first { $0.id == id }
    }
    func memberName(_ id: UUID?) -> String { member(id)?.name ?? L("全家") }

    func log(_ text: String, symbol: String) {
        activities.insert(Activity(memberID: meID, text: text, symbol: symbol, date: .now), at: 0)
    }

    // MARK: - Categories

    func sub(_ id: UUID?) -> (group: CategoryGroup, sub: Subcategory)? {
        guard let id else { return nil }
        for g in categories { if let s = g.subs.first(where: { $0.id == id }) { return (g, s) } }
        return nil
    }

    func subID(named name: String) -> UUID? {
        for g in categories { if let s = g.subs.first(where: { $0.name == name || $0.presetName == name }) { return s.id } }
        return nil
    }

    func categoryPath(_ id: UUID?) -> String {
        guard let p = sub(id) else { return L("未分类") }
        return "\(p.group.name) › \(p.sub.name)"
    }


    func entersRecipes(_ item: InventoryItem) -> Bool { sub(item.subcategoryID)?.sub.entersRecipes ?? false }

    /// 可选的位置：管理列表在前；万一有物品用着列表外的位置，也补在后面，不会凭空消失
    var locations: [String] {
        var seen = managedLocations
        for l in items.map(\.location) where !l.isEmpty && !seen.contains(l) { seen.append(l) }
        return seen
    }
}
