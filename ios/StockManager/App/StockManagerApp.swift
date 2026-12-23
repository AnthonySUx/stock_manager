import SwiftUI

@main
struct StockManagerApp: App {
    @State private var store: AppStore
    @UIApplicationDelegateAdaptor(IntakeApplicationDelegate.self) private var intakeDelegate
    @Environment(\.scenePhase) private var scenePhase

    init() {
        AppLanguage.applySaved()
        NavBarStyle.configure()

        let store = AppStore.bootstrap()
        _store = State(initialValue: store)
        // 任何请求遇到 session_invalid：删掉那个账号的令牌，当前账号就回登录页（#208）
        NotificationCenter.default.addObserver(forName: APIClient.sessionInvalidNotification, object: nil, queue: .main) { [weak store] note in
            guard let token = note.userInfo?["token"] as? String else { return }
            MainActor.assumeIsolated { store?.handleSessionInvalid(token: token) }
        }
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let downloader = IntakeBackgroundDownloads.shared
        store.intakeInForeground = false
        store.intakePersistence = .applicationSupport
        store.intakeDownloads = downloader
        store.intakeNotifier = AppStore.systemTimerNotifier
        downloader.onResult = { [weak store] id, data, response in
            guard let store, let client = store.server ?? SavedAccounts.currentClient() else { return }
            store.receiveIntakeDownload(id, data: data, response: response, client: client)
        }
        AppStore.systemTimerNotifier.onOpenIntake = { [weak store] id in
            store?.pendingIntakeOpen = id
            store?.openIntakeNotificationIfReady()
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                // 换色卡时整棵树重建一次，让每个颜色都重新取值（导航路径存在 store 里，不会丢）
                // 换语言也重建一次：所有文字按新语言重新取
                .id("\(store.palette)-\(store.language.rawValue)")
                .environment(\.locale, store.language.locale)
                .environment(store)
                .tint(store.palette.accent)
                .preferredColorScheme(store.appearance.colorScheme)
                // 回到前台：把在后台期间完成/失败的 AI 任务提示补上
                .onChange(of: store.phase, initial: true) { _, _ in store.openIntakeNotificationIfReady() }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .background { store.updateIntakeForeground(false) }
                    if phase == .active {
                        store.updateIntakeForeground(true)
                        store.flushPendingNotice()
                        store.checkCookTimers()
                        store.refreshRecommendationDay()
                        Task { await store.refreshIngredientLexicon() }
                        Task { await store.refreshIntakeJobs() }
                        // 回到前台：距上次同步超过一分钟就刷新一次服务器数据
                        if store.isServerMode, (store.lastSync.map { Date().timeIntervalSince($0) > 60 } ?? true) {
                            Task { await store.refreshFromServer() }
                        }
                    }
                }
        }
    }
}

struct RootView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        ZStack {
            Tone.paper.ignoresSafeArea()
            switch store.phase {
            case .auth where store.syncing:
                // 启动时自动连服务器、拉数据
                VStack(spacing: Space.s) {
                    ProgressView()
                    Text("正在连接家里的服务器…").font(.subheadline).foregroundStyle(Tone.inkSoft)
                }
                .transition(.opacity)
            case .auth: AuthFlowView().transition(.opacity)
            case .familySetup: FamilySetupView().transition(.opacity)
            case .profilePicker: ProfilePickerView(isOnboarding: true).transition(.opacity)
            case .main: MainTabView().transition(.opacity)
            }
        }
        .disabled(store.isChangingServerContext)
        .animation(Motion.smooth, value: store.phase)
        .task { await store.restoreServerIfSaved() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            store.refreshRecommendationDay()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            store.refreshRecommendationDay()
        }
        // 做饭计时：App 在前台时每秒查一次，到点就提醒；点通知回到那次做饭
        .task(id: store.cookTimers.contains(where: \.isRunning)) {
            AppStore.systemTimerNotifier.onOpen = { [store] key in
                if store.sheet == nil, let s = store.cookSession(key) { store.resumeCook(s) }
            }
            while store.cookTimers.contains(where: \.isRunning), !Task.isCancelled {
                store.checkCookTimers()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .overlay(alignment: .bottom) { ToastOverlay().animation(Motion.snappy, value: store.toast?.id) }
        .overlay(alignment: .top) {
            BannerOverlay()
                .animation(Motion.snappy, value: store.banner?.id)
                .disabled(store.isChangingServerContext)
        }
        .overlay {
            if store.isChangingServerContext {
                ZStack {
                    Color.black.opacity(0.15).ignoresSafeArea()
                    ProgressView(L("正在切换…"))
                        .padding(Space.l)
                        .surface(radius: Radius.inner)
                }
            }
        }
    }
}

struct MainTabView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        // 每个 Tab 有独立的导航栈，路径存在 store 里：iPad 切 Tab 不丢导航深度
        TabView(selection: $store.selectedTab) {
            NavigationStack(path: $store.homePath) { HomeView().withRoutes() }
                .tabItem { Label("首页", systemImage: "sun.horizon") }
                .tag(AppTab.home)
            NavigationStack(path: $store.inventoryPath) { InventoryView().withRoutes() }
                .tabItem { Label("库存", systemImage: "refrigerator") }
                .tag(AppTab.inventory)
            NavigationStack(path: $store.shoppingPath) { ShoppingView().withRoutes() }
                .tabItem { Label("购物", systemImage: "basket") }
                .badge(store.pendingShopping.count)
                .tag(AppTab.shopping)
            NavigationStack(path: $store.recipesPath) { RecipesView().withRoutes() }
                .tabItem { Label("菜谱", systemImage: "book.closed") }
                .tag(AppTab.recipes)
            NavigationStack(path: $store.settingsPath) { SettingsView().withRoutes() }
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
        .sheet(item: $store.sheet) { route in
            SheetHost(route: route)
                .disabled(store.isChangingServerContext)
                .environment(store)
                .tint(store.palette.accent)
                .preferredColorScheme(store.appearance.colorScheme)
        }
    }
}

struct SheetHost: View {
    let route: SheetRoute
    var body: some View {
        switch route {
        case .recoverItem(let id, let draft, let original):
            ItemFormView(mode: id.map(ItemFormView.Mode.edit) ?? .add(nil), recoveredDraft: draft, recoveredOriginal: original)
        case .recoverShopping(let id, let draft, let photos, let original):
            ShoppingFormView(mode: id.map(ShoppingFormView.Mode.edit) ?? .add(nil), recovered: (draft, photos, original))
        case .addItem(let draft): ItemFormView(mode: .add(draft))
        case .editItem(let id): ItemFormView(mode: .edit(id))
        case .consume(let id): ConsumeSheet(itemID: id)
        case .fixExpiry(let id): FixExpirySheet(itemID: id)
        case .aiIntake: AIIntakeView()
        case .addShopping(let d): ShoppingFormView(mode: .add(d))
        case .editShopping(let id): ShoppingFormView(mode: .edit(id))
        case .stockIn(let ids): StockInSheet(shoppingIDs: ids)
        case .partialBuy(let id): PartialBuySheet(shoppingID: id)
        case .adjustBought(let id): AdjustBoughtSheet(shoppingID: id)
        case .recipeEditor(let mode): RecipeEditorView(mode: mode)
        case .cook(let id, let entry): CookFlowView(recipeID: id, menuEntryID: entry)
        case .cookMeal(let meal): MealCookView(mealID: meal)
        case .cookLeftovers(let key): CookLeftoversView(sessionKey: key)
        case .addToMenu(let id, let origin): AddToMenuSheet(recipeID: id, origin: origin)
        case .menuPicker: MenuPickerSheet()
        case .memberPicker: NavigationStack { MemberOrAccountPicker() }
        case .enableAI: NavigationStack { AISettingsView(asSheet: true) }
        case .addCookware: AddCookwareSheet()
        case .editCookware(let id): EditCookwareSheet(cookwareID: id)
        }
    }
}

extension View {
    func withRoutes() -> some View {
        navigationDestination(for: Route.self) { RouteView(route: $0) }
    }
}

struct RouteView: View {
    let route: Route
    var body: some View {
        switch route {
        case .item(let id): ItemDetailView(itemID: id)
        case .inventoryList(let s): InventoryView(preset: s)
        case .attentionStock: AttentionStockView()
        case .recipe(let id): RecipeDetailView(recipeID: id)
        case .recommendations: RecommendationsView()
        case .cookware: CookwareListView()
        case .family: FamilyOrSpaceView()
        case .account: AccountRouteView()
        case .reminders: RemindersView()
        case .categories: CategoriesView()
        case .timezone: TimezoneView()
        case .theme: ThemeView()
        case .language: LanguageView()
        case .aiSettings: AISettingsView(asSheet: false)
        case .privacy: PrivacyView()
        case .export: ExportView()
        case .mealPlan: MealPlanView()
        case .mealPlanFrom(let day): MealPlanView(start: day)
        case .calendar: HouseholdCalendarView()
        case .wishes: WishListView()
        case .activity: ActivityView()
        case .trash: TrashView()
        case .server: ServerConnectionView()
        case .locations: LocationsView()
        case .notePhotos: NotePhotoProductsView()
        }
    }
}
