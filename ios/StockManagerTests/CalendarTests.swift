import XCTest
@testable import StockManager

/// 家庭日历和「N 天前吃过」（#189）：月份范围、每天的小标记、事件的读法和顺序，以及按家里的今天算天数。
@MainActor
final class CalendarTests: XCTestCase {

    private var requests: [URLRequest] = []
    private var calendarBody = ""

    override func tearDown() {
        StubProtocol.handler = nil
        super.tearDown()
    }

    // MARK: 月份

    func testAMonthIsOneRequestFromItsFirstToItsLastDay() {
        let dec = AppStore.monthRange(year: 2026, month: 12)
        XCTAssertEqual(dec.from, "2026-12-01")
        XCTAssertEqual(dec.to, "2026-12-31")
        XCTAssertEqual(dec.days.count, 31)
        XCTAssertEqual(AppStore.monthRange(year: 2028, month: 2).days.count, 29, "leap year")
        XCTAssertEqual(AppStore.monthRange(year: 2027, month: 2).to, "2027-02-28")
        XCTAssertLessThanOrEqual(dec.days.count, 62, "fits the server's 62-day limit")
    }

    func testTheFirstDayLandsUnderItsWeekday() {
        // 2026-12-01 是星期二
        XCTAssertEqual(AppStore.leadingBlanks(year: 2026, month: 12, firstWeekday: 1), 2, "weeks starting on Sunday")
        XCTAssertEqual(AppStore.leadingBlanks(year: 2026, month: 12, firstWeekday: 2), 1, "weeks starting on Monday")
        // 2026-11-01 是星期日
        XCTAssertEqual(AppStore.leadingBlanks(year: 2026, month: 11, firstWeekday: 1), 0)
        XCTAssertEqual(AppStore.leadingBlanks(year: 2026, month: 11, firstWeekday: 2), 6)
    }

    func testEveryWeekdayHasItsOwnHeaderEvenWhenLettersRepeat() {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "en_US")
        cal.firstWeekday = 1
        XCTAssertEqual(AppStore.weekdayHeaders(cal).map(\.symbol), ["S", "M", "T", "W", "T", "F", "S"])
        XCTAssertEqual(Set(AppStore.weekdayHeaders(cal).map(\.id)).count, 7, "a repeated ID leaves a header blank")
        cal.firstWeekday = 2
        XCTAssertEqual(AppStore.weekdayHeaders(cal).map(\.symbol), ["M", "T", "W", "T", "F", "S", "S"])
    }

    func testMarkersShowOnlyWhatHappened() {
        XCTAssertEqual(CalendarMarker.markers(API.CalendarSummary()), [])
        XCTAssertEqual(CalendarMarker.markers(API.CalendarSummary(cooked: 2, expiring: 1)), [.cooked, .expiring])
        XCTAssertEqual(CalendarMarker.markers(API.CalendarSummary(cooked: 1, purchased: 3, expiring: 1, mealsPlanned: 2, dining: 1)),
                       [.cooked, .planned, .dining, .purchased, .expiring])
    }

    // MARK: N 天前吃过

    func testLastCookedTextCountsFromTheHouseholdsToday() {
        let today = "2026-12-19"
        XCTAssertEqual(AppStore.lastCookedText("2026-12-19", isRecipe: true, today: today), L("今天吃过"))
        XCTAssertEqual(AppStore.lastCookedText("2026-12-16", isRecipe: true, today: today), L("\(3) 天前吃过"))
        XCTAssertEqual(AppStore.lastCookedText(nil, isRecipe: true, today: today), L("还没做过"))
        XCTAssertNil(AppStore.lastCookedText(nil, isRecipe: false, today: today), "free text shows nothing")
        XCTAssertEqual(AppStore.lastCookedText("2026-12-20", isRecipe: true, today: today), L("今天吃过"), "a phone clock behind the server")
        XCTAssertEqual(AppStore.days(from: "2026-12-31", to: "2027-01-02"), 2, "across a year")
        XCTAssertEqual(AppStore.days(from: "2027-03-27", to: "2027-03-29"), 2, "across a daylight-saving change")
    }

    func testTheHouseholdsTodayFollowsItsTimeZoneNotThePhones() {
        let store = AppStore()
        let instant = ISO8601DateFormatter().date(from: "2026-12-19T12:00:00Z")!
        store.serverHouseholdZone = "Pacific/Kiritimati"   // UTC+14
        XCTAssertEqual(store.householdToday(now: instant), "2026-12-20")
        store.serverHouseholdZone = "Pacific/Pago_Pago"    // UTC-11
        XCTAssertEqual(store.householdToday(now: instant), "2026-12-19")
        store.serverHouseholdZone = nil
        store.timezoneCity = "东京"
        XCTAssertEqual(store.householdTimeZone.identifier, "Asia/Tokyo", "falls back to the chosen city")
    }

    func testACookOnThisDeviceCountsBeforeTheNextRefresh() {
        let store = AppStore()
        let recipe = UUID()
        let entry = MenuEntry(recipeID: recipe, proposedBy: nil, lastCookedOn: "2026-12-01")
        XCTAssertEqual(store.lastCooked(entry), "2026-12-01")
        store.cookHistory[recipe] = .now
        XCTAssertEqual(store.lastCooked(entry), store.householdToday(), "the later of the two")
        XCTAssertEqual(store.lastCookedText(entry), L("今天吃过"))
        store.cookHistory[recipe] = ISO8601DateFormatter().date(from: "2026-11-01T12:00:00Z")
        XCTAssertEqual(store.lastCooked(entry), "2026-12-01", "an older local cook does not win")
        XCTAssertNil(store.lastCookedText(MenuEntry(recipeID: nil, text: "想出去吃", proposedBy: nil)))
    }

    func testServerMealEntriesKeepLastCookedOnRecipesOnly() throws {
        let store = AppStore()
        let json = #"""
        {"id": 1, "date": "2026-12-19", "slot": "dinner", "status": "planned", "note": null, "created_by_member_id": 1, "entries": [
          {"id": 10, "position": 0, "recipe_id": 359, "text": null, "title": "西红柿炒鸡蛋", "last_cooked_on": "2026-12-16", "cooked": false, "votes": []},
          {"id": 11, "position": 1, "recipe_id": null, "text": "想出去吃", "title": "想出去吃", "last_cooked_on": "2026-12-10", "cooked": false, "votes": []}]}
        """#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let meal = try XCTUnwrap(store.serverMeal(try decoder.decode(API.Meal.self, from: Data(json.utf8))))
        XCTAssertEqual(meal.dishes.map(\.lastCookedOn), ["2026-12-16", nil], "free text never shows a last-cooked day")
    }

    // MARK: 读日历

    func testTheMonthIsReadInOneRequestAndEventsKeepTheServersOrder() async throws {
        calendarBody = #"""
        {"days": [
          {"date": "2026-12-01", "events": [], "summary": {}},
          {"date": "2026-12-02", "events": [
             {"kind": "expiring", "count": 7, "items": [{"id": 5, "name": "牛奶", "label": "全脂"}]},
             {"kind": "meal", "meal_id": 3, "slot": "dinner", "status": "done", "entries": [{"recipe_id": 359, "title": "西红柿炒鸡蛋"}, {"recipe_id": null, "title": "米饭"}]},
             {"kind": "cooked", "recipe_id": 359, "title": "西红柿炒鸡蛋", "meal_id": 3},
             {"kind": "something_new", "x": 1},
             {"kind": "dining", "note_id": 8, "title": "火锅", "place": "楼下", "rating": 4},
             {"kind": "purchased", "count": 2, "items": []},
             {"kind": "needed_now", "count": 1, "items": [{"id": 9, "name": "鸡蛋", "label": null}]}
           ], "summary": {"cooked": 1, "expiring": 7, "meals_planned": 1, "dining": 1, "purchased": 2}}
        ], "totals": {"cooked": 1, "purchased": 2, "expiring": 7, "meals_planned": 1, "dining": 1},
           "top_recipes": [{"recipe_id": 359, "title": "西红柿炒鸡蛋", "count": 1}]}
        """#
        let store = try await connected()
        let month = try await store.loadCalendar(year: 2026, month: 12)

        let calendarRequests = requests.filter { $0.url?.path == "/api/calendar" }
        XCTAssertEqual(calendarRequests.count, 1)
        let query = URLComponents(url: try XCTUnwrap(calendarRequests.first?.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query.first { $0.name == "from" }?.value, "2026-12-01")
        XCTAssertEqual(query.first { $0.name == "to" }?.value, "2026-12-31")

        XCTAssertEqual(month.days.first?.summary, API.CalendarSummary(), "missing counts read as 0")
        let events = month.days[1].events
        XCTAssertEqual(events.count, 7, "an unknown kind does not break the day")
        guard case .inventory("expiring", 7, let items) = events[0] else { return XCTFail("\(events[0])") }
        XCTAssertEqual(items.first?.label, "全脂")
        guard case .meal(3, "dinner", "done", let entries) = events[1] else { return XCTFail("\(events[1])") }
        XCTAssertEqual(entries.map(\.title), ["西红柿炒鸡蛋", "米饭"])
        XCTAssertEqual(events[2], .cooked(recipeId: 359, title: "西红柿炒鸡蛋", mealId: 3))
        XCTAssertEqual(events[3], .unknown)
        XCTAssertEqual(events[4], .dining(noteId: 8, title: "火锅", place: "楼下", rating: 4))
        guard case .inventory("purchased", 2, _) = events[5], case .inventory("needed_now", 1, _) = events[6] else {
            return XCTFail("order changed")
        }
        XCTAssertEqual(month.days[1].summary.mealsPlanned, 1)
        XCTAssertEqual(month.topRecipes.first?.count, 1)
    }

    func testARangeErrorShowsTheUsualMessage() async throws {
        calendarStatus = 422
        calendarBody = #"{"code": "calendar_range_invalid", "params": {"max_days": 62}, "detail": "x"}"#
        let store = try await connected()
        do {
            _ = try await store.loadCalendar(year: 2026, month: 12)
            XCTFail("should throw")
        } catch {
            XCTAssertEqual(error.localizedDescription, L("一次最多看 62 天的日历"))
        }
    }
    private var calendarStatus = 200

    func testWithoutAServerThereIsNoCalendarToRead() async {
        let store = AppStore()
        do {
            _ = try await store.loadCalendar(year: 2026, month: 12)
            XCTFail("should throw")
        } catch {}
    }

    // MARK: 工具

    private func connected() async throws -> AppStore {
        StubProtocol.handler = { [unowned self] request in
            self.requests.append(request)
            if request.url?.path == "/api/calendar" { return (self.calendarStatus, self.calendarBody) }
            return ServerModeTests.household(request)
        }
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        requests.removeAll()
        return store
    }
}
