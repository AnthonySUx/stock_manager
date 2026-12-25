import SwiftUI
import UserNotifications
import AudioToolbox

/// 做饭计时（#113）。计时属于这次做饭，不属于正打开的那道菜：
/// 可以同时跑好几个、跨几道菜；换菜、关掉做饭页、App 进后台都不停。
/// 存的是「几点到」而不是倒数的秒数，App 被挂起后回来仍然准；暂停时存剩下几秒。
struct CookTimer: Identifiable, Hashable, Codable {
    let id: UUID
    var sessionKey: String
    let recipeID: UUID
    /// 第几步（从 0 数）；点计时条回到这一步
    let step: Int
    let dishName: String
    /// 例如「第 3 步 · 20～30分钟」
    let label: String
    /// 一共多长（加时会变长），用来画进度
    var duration: TimeInterval
    /// 跑着的：几点到
    var endDate: Date?
    /// 暂停着的：还剩几秒
    var pausedRemaining: TimeInterval?
    /// 到点了，等人点「知道了」
    var finished = false

    var isPaused: Bool { pausedRemaining != nil && !finished }
    var isRunning: Bool { endDate != nil && !finished }

    func remaining(at now: Date = .now) -> TimeInterval {
        if finished { return 0 }
        if let p = pausedRemaining { return p }
        return max(0, (endDate ?? now).timeIntervalSince(now))
    }

    var notificationID: String { "cook-timer-\(id.uuidString)" }

    /// 计时条和通知里的名字：「红烧肉 · 第 3 步 · 20～30分钟」
    var title: String { "\(dishName) · \(label)" }

    static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.up))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }
}

/// 到点提醒。真机用本地通知（`UNTimeIntervalNotificationTrigger`，不需要付费开发者账号）；测试换成记录用的假实现。
protocol CookTimerNotifier: AnyObject {
    func requestPermissionIfNeeded()
    func schedule(_ timer: CookTimer, after seconds: TimeInterval)
    func remove(_ timer: CookTimer)
    /// App 在前台时到点：震动，没开通知时再响一声（开了通知的话系统横幅自己会响）
    func ring()
}

protocol IntakeNotifying: AnyObject {
    func requestPermissionIfNeeded()
    func sendIntakeNotice(_ id: UUID, body: String)
    func removeIntakeNotice(_ id: UUID)
}

final class SystemCookTimerNotifier: NSObject, CookTimerNotifier, IntakeNotifying, UNUserNotificationCenterDelegate {
    private var asked = UserDefaults.standard.bool(forKey: "cookTimer.askedNotifications")
    private(set) var allowed = false
    /// 点通知时回到对应的做饭页
    var onOpen: ((String) -> Void)?
    var onOpenIntake: ((UUID) -> Void)?
    private static let intakePrefix = "ai-intake-"

    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let ok = s.authorizationStatus == .authorized
            DispatchQueue.main.async { self.allowed = ok }
        }
    }

    func requestPermissionIfNeeded() {
        guard !asked else { return }
        asked = true
        UserDefaults.standard.set(true, forKey: "cookTimer.askedNotifications")
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            DispatchQueue.main.async { self.allowed = ok }
        }
    }

    func schedule(_ timer: CookTimer, after seconds: TimeInterval) {
        let content = UNMutableNotificationContent()
        content.title = L("时间到：\(timer.dishName)")
        content.body = timer.label
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.userInfo = ["sessionKey": timer.sessionKey]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, seconds), repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: timer.notificationID, content: content, trigger: trigger))
    }

    func remove(_ timer: CookTimer) {
        let c = UNUserNotificationCenter.current()
        c.removePendingNotificationRequests(withIdentifiers: [timer.notificationID])
        c.removeDeliveredNotifications(withIdentifiers: [timer.notificationID])
    }

    func ring() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        if !allowed { AudioServicesPlayAlertSound(1005) }
    }

    func sendIntakeNotice(_ id: UUID, body: String) {
        let content = UNMutableNotificationContent()
        content.title = L("AI 入库")
        content.body = body
        content.sound = .default
        // 由系统按当前授权决定是否投递。
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: Self.intakePrefix + id.uuidString, content: content, trigger: nil)
        )
    }

    func removeIntakeNotice(_ id: UUID) {
        let center = UNUserNotificationCenter.current()
        let identifier = Self.intakePrefix + id.uuidString
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    func openNotification(identifier: String, userInfo: [AnyHashable: Any]) {
        if identifier.hasPrefix(Self.intakePrefix),
           let id = UUID(uuidString: String(identifier.dropFirst(Self.intakePrefix.count))) {
            onOpenIntake?(id)
        } else if let key = userInfo["sessionKey"] as? String {
            onOpen?(key)
        }
    }

    // App 在前台时也显示横幅、响铃
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let request = response.notification.request
        DispatchQueue.main.async {
            self.openNotification(identifier: request.identifier, userInfo: request.content.userInfo)
            done()
        }
    }
}

extension AppStore {

    func cookTimers(in key: String) -> [CookTimer] { cookTimers.filter { $0.sessionKey == key } }

    /// 开一个计时。第一次开时请求通知权限
    @discardableResult
    func startCookTimer(sessionKey: String, recipe: Recipe, step: Int, seconds: TimeInterval, label: String, now: Date = .now) -> CookTimer {
        timerNotifier.requestPermissionIfNeeded()
        let t = CookTimer(id: UUID(), sessionKey: sessionKey, recipeID: recipe.id, step: step, dishName: recipe.name,
                          label: L("第 \(step + 1) 步 · \(label)"), duration: seconds, endDate: now.addingTimeInterval(seconds))
        cookTimers.append(t)
        timerNotifier.schedule(t, after: seconds)
        saveCookState()
        return t
    }

    func pauseCookTimer(_ id: UUID, now: Date = .now) {
        guard let i = cookTimers.firstIndex(where: { $0.id == id }), cookTimers[i].isRunning else { return }
        cookTimers[i].pausedRemaining = cookTimers[i].remaining(at: now)
        cookTimers[i].endDate = nil
        timerNotifier.remove(cookTimers[i])
        saveCookState()
    }

    func resumeCookTimer(_ id: UUID, now: Date = .now) {
        guard let i = cookTimers.firstIndex(where: { $0.id == id }), let left = cookTimers[i].pausedRemaining else { return }
        cookTimers[i].endDate = now.addingTimeInterval(left)
        cookTimers[i].pausedRemaining = nil
        timerNotifier.schedule(cookTimers[i], after: left)
        saveCookState()
    }

    /// 加时：跑着的往后推、暂停的多存几秒、到点了的重新开始跑
    func extendCookTimer(_ id: UUID, by seconds: TimeInterval = 60, now: Date = .now) {
        guard let i = cookTimers.firstIndex(where: { $0.id == id }) else { return }
        var t = cookTimers[i]
        timerNotifier.remove(t)
        if t.finished {
            t.finished = false
            t.endDate = now.addingTimeInterval(seconds)
            t.duration = seconds
        } else if let p = t.pausedRemaining {
            t.pausedRemaining = p + seconds
            t.duration += seconds
        } else if let end = t.endDate {
            t.endDate = end.addingTimeInterval(seconds)
            t.duration += seconds
        }
        cookTimers[i] = t
        if t.isRunning { timerNotifier.schedule(t, after: t.remaining(at: now)) }
        saveCookState()
    }

    /// 取消，或到点后点「知道了」：去掉计时和它的通知
    func cancelCookTimer(_ id: UUID) {
        guard let t = cookTimers.first(where: { $0.id == id }) else { return }
        timerNotifier.remove(t)
        cookTimers.removeAll { $0.id == id }
        saveCookState()
    }

    func cancelCookTimers(_ sessionKey: String) {
        for t in cookTimers where t.sessionKey == sessionKey { timerNotifier.remove(t) }
        cookTimers.removeAll { $0.sessionKey == sessionKey }
        saveCookState()
    }

    /// 每秒查一次（App 在前台时）：到点的标成「时间到」。刚到点的在前台响一下；
    /// 在后台到点的（回来时已经过了好几秒）不再响，通知已经提醒过了。返回这次刚到点的
    @discardableResult
    func checkCookTimers(now: Date = .now) -> [CookTimer] {
        var fired: [CookTimer] = []
        for i in cookTimers.indices where cookTimers[i].isRunning {
            guard let end = cookTimers[i].endDate, end <= now else { continue }
            cookTimers[i].finished = true
            if now.timeIntervalSince(end) < 5 { fired.append(cookTimers[i]) }
        }
        if !fired.isEmpty { timerNotifier.ring() }
        if cookTimers.contains(where: \.finished) { saveCookState() }
        return fired
    }

    // MARK: 存在这台设备上（只在连服务器时：演示家庭重启就复原）

    static let cookStateKey = "cookState.v1"

    struct SavedCookState: Codable {
        var sessions: [CookSession]
        var timers: [CookTimer]
        /// 这台设备上新建的饭、菜和库存：本机 id → 服务器 id。重开 App 后换成服务器的 id，进度跟着换
        var createdMealIDs: [UUID: Int]? = nil
        /// 已经结束、还没告诉服务器去掉「正在用」的做饭（#282）
        var releases: Set<UUID>? = nil
    }

    func saveCookState() {
        guard isServerMode else { return }
        var created: [UUID: Int] = [:]
        for s in cookSessions {
            for id in s.localIDs {
                if let b = createdIDs[id] { created[id] = b }
            }
        }
        let state = SavedCookState(sessions: cookSessions, timers: cookTimers, createdMealIDs: created.isEmpty ? nil : created,
                                   releases: pendingReleases.isEmpty ? nil : pendingReleases)
        if state.sessions.isEmpty && state.timers.isEmpty && pendingReleases.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.cookStateKey)
        } else if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: Self.cookStateKey)
        }
    }

    /// 首次连上服务器后：把上次没做完的饭和还在跑的计时接回来。菜谱已经不在的那几道丢掉
    func restoreCookState() {
        guard cookSessions.isEmpty, cookTimers.isEmpty,
              let data = UserDefaults.standard.data(forKey: Self.cookStateKey),
              let state = try? JSONDecoder().decode(SavedCookState.self, from: data) else { return }
        pendingReleases = state.releases ?? []
        let known = Set(recipes.map(\.id))
        let created = state.createdMealIDs ?? [:]
        var renamedKeys: [String: String] = [:]
        cookSessions = state.sessions.compactMap { s in
            var s = s
            if !created.isEmpty {
                let old = s.key
                s = s.remapped(created)
                if s.key != old { renamedKeys[old] = s.key }
            }
            let current = s.portions.indices.contains(s.dish) ? s.portions[s.dish].id : nil
            let count = s.portions.count
            s.portions.removeAll { !known.contains($0.recipeID) }
            guard !s.portions.isEmpty else {
                if s.holdsDueAt != nil { pendingReleases.insert(s.cookID) }
                return nil
            }
            // 有菜丢掉了：继续做时重新交一次用量，丢掉的那道不再占着
            if s.portions.count != count { s.holdsDueAt = s.holdsDueAt.map { _ in .distantPast } }
            if let i = s.portions.firstIndex(where: { $0.id == current }) { s.dish = i } else { s.dish = 0; s.step = 0 }
            return s
        }
        let sessionKeys = Set(cookSessions.map(\.key))
        cookTimers = state.timers.map { t in
            var t = t
            if let key = renamedKeys[t.sessionKey] {
                t.sessionKey = key
                // 已排好的通知里带着旧的 key：换成新的，点通知才回得到这次做饭
                if let end = t.endDate, !t.finished, end > .now { timerNotifier.schedule(t, after: end.timeIntervalSinceNow) }
            }
            return t
        }.filter { sessionKeys.contains($0.sessionKey) && known.contains($0.recipeID) }
        checkCookTimers()
        saveCookState()
    }

    /// 断开服务器：本机存的做饭进度一起清掉，计时的通知也撤掉
    func clearCookState() {
        for t in cookTimers { timerNotifier.remove(t) }
        cookTimers = []
        pendingReleases = []
        UserDefaults.standard.removeObject(forKey: Self.cookStateKey)
    }
}
