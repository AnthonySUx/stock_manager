import Foundation

// MARK: - 家庭日历（#189）和「N 天前吃过」
//
// 日历的数据都来自服务器（GET /api/calendar），一次读一个月。日子是家里的日子，服务器已经算好，原样显示。
// 「N 天前吃过」按家里的今天算：服务器设置里的时区，没有就用设置里选的城市，再没有用手机的。

extension AppStore {

    /// 家里的时区
    var householdTimeZone: TimeZone {
        serverHouseholdZone.flatMap(TimeZone.init(identifier:))
            ?? TimezoneCity.iana[timezoneCity].flatMap(TimeZone.init(identifier:))
            ?? .current
    }

    /// 家里的今天，"yyyy-MM-dd"
    func householdToday(now: Date = .now) -> String { Self.dayString(now, in: householdTimeZone) }

    static func dayString(_ date: Date, in zone: TimeZone) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// 两个 "yyyy-MM-dd" 之间差几天（to - from）。按 UTC 读，不受夏令时影响
    static func days(from: String, to: String) -> Int? {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        guard let a = f.date(from: String(from.prefix(10))), let b = f.date(from: String(to.prefix(10))) else { return nil }
        return Int((b.timeIntervalSince(a) / 86_400).rounded())
    }

    /// 「今天吃过」「3 天前吃过」「还没做过」。一句话的菜（没有菜谱）不显示
    static func lastCookedText(_ day: String?, isRecipe: Bool, today: String) -> String? {
        guard isRecipe else { return nil }
        guard let day, let n = days(from: day, to: today) else { return L("还没做过") }
        // 手机时间不准时可能算出负数：当作今天
        return n <= 0 ? L("今天吃过") : L("\(n) 天前吃过")
    }

    /// 一道菜上次做是哪天：服务器给的，和这台设备上刚做过的（还没刷新）取更晚的那个
    func lastCooked(_ entry: MenuEntry) -> String? {
        guard let rid = entry.recipeID else { return nil }
        let here = cookHistory[rid].map { Self.dayString($0, in: householdTimeZone) }
        switch (entry.lastCookedOn, here) {
        case let (a?, b?): return max(a, b)
        case let (a, b): return a ?? b
        }
    }

    func lastCookedText(_ entry: MenuEntry) -> String? {
        Self.lastCookedText(lastCooked(entry), isRecipe: entry.recipeID != nil, today: householdToday())
    }

    // MARK: 日历

    /// 一个月的第一天到最后一天（"yyyy-MM-dd"），不超过 31 天，一次请求读得完
    static func monthRange(year: Int, month: Int) -> (from: String, to: String, days: [String]) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let first = cal.date(from: DateComponents(year: year, month: month, day: 1))!
        let count = cal.range(of: .day, in: .month, for: first)!.count
        let days = (1...count).map { String(format: "%04d-%02d-%02d", year, month, $0) }
        return (days[0], days[count - 1], days)
    }

    /// 这个月第一天是星期几，前面要空几格（按手机设置的一周第一天）
    static func leadingBlanks(year: Int, month: Int, firstWeekday: Int = Calendar.current.firstWeekday) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let first = cal.date(from: DateComponents(year: year, month: month, day: 1))!
        let weekday = cal.component(.weekday, from: first)   // 1 = 星期日
        return (weekday - firstWeekday + 7) % 7
    }

    struct WeekdayHeader: Identifiable {
        let id: String
        let symbol: String
    }

    /// 一周七天的标题，从手机设置的一周第一天开始。按位置认，不按文字：英文缩写 T、S 各有两个，按文字会少画两天
    static func weekdayHeaders(_ calendar: Calendar = .current) -> [WeekdayHeader] {
        let s = calendar.veryShortWeekdaySymbols
        let first = calendar.firstWeekday - 1
        return (s[first...] + s[..<first]).enumerated().map { WeekdayHeader(id: "weekday\($0.offset)", symbol: $0.element) }
    }

    @MainActor
    func loadCalendar(year: Int, month: Int) async throws -> API.CalendarResponse {
        guard let client = server else { throw APIError.invalidResponse }
        let range = Self.monthRange(year: year, month: month)
        return try await client.calendar(from: range.from, to: range.to)
    }
}

/// 日历一天的小标记：有什么就点什么
enum CalendarMarker: CaseIterable, Hashable {
    case cooked, planned, dining, purchased, expiring

    static func markers(_ s: API.CalendarSummary) -> [CalendarMarker] {
        var out: [CalendarMarker] = []
        if s.cooked > 0 { out.append(.cooked) }
        if s.mealsPlanned > 0 { out.append(.planned) }
        if s.dining > 0 { out.append(.dining) }
        if s.purchased > 0 { out.append(.purchased) }
        if s.expiring > 0 { out.append(.expiring) }
        return out
    }

    var label: String {
        switch self {
        case .cooked: return L("做了饭")
        case .planned: return L("安排了饭")
        case .dining: return L("在外吃")
        case .purchased: return L("买了东西")
        case .expiring: return L("有东西到期")
        }
    }
}
