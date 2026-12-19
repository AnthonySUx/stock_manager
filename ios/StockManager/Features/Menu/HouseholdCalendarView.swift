import SwiftUI

// MARK: - 家庭日历（#189）：餐计划页右上角进来
//
// 一个月一页：每天几个小点（做了饭、安排了饭、在外吃、买了东西、有东西到期）。点一天，下面列出那天的事，
// 顺序照服务器给的。月底下面是这个月的合计和「本月最常做」。

struct HouseholdCalendarView: View {
    @Environment(AppStore.self) private var store
    @State private var year = 0
    @State private var month = 0
    @State private var selected: String?
    /// 读来的那个月，和它是哪个空间、哪个月份的。只在和现在看的一致时显示：翻页、换空间后不会露出别的月份或空间的数
    @State private var loaded: (key: String, data: API.CalendarResponse)?
    @State private var loading = false
    @State private var failed: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                if !store.isServerMode {
                    EmptyStateView(art: .offline, title: L("连上家里的服务器后才能看日历"))
                        .padding(.top, 60)
                } else {
                    monthCard
                    if let failed, loaded?.key != key {
                        EmptyStateView(art: .offline, title: L("日历没读出来"), message: failed,
                                       actionTitle: L("重试"), action: { Task { await load() } })
                    } else if let data {
                        // data 只在属于当前月份和空间时才有
                        if let day = selectedDay(data) { CalendarDayDetail(day: day) }
                        totals(data)
                    }
                }
            }
            .padding(Space.page)
            .readableWidth()
        }
        .background(Tone.paper)
        .navigationTitle("日历")
        .overlay(alignment: .top) { if loading { ProgressView().padding(.top, Space.xs) } }
        .task(id: key) {
            if year == 0 { setToday(); return }
            await load()
        }
        .refreshable { await load() }
    }

    /// 现在看的是哪个空间的哪个月
    private var key: String { "\(store.server?.spaceID ?? 0)-\(year)-\(month)" }

    private var data: API.CalendarResponse? { loaded?.key == key ? loaded?.data : nil }

    // MARK: 月份

    private var monthCard: some View {
        let range = AppStore.monthRange(year: max(year, 1), month: max(month, 1))
        let blanks = AppStore.leadingBlanks(year: max(year, 1), month: max(month, 1))
        let today = store.householdToday()
        let byDate = Dictionary((data?.days ?? []).map { ($0.date, $0) }, uniquingKeysWith: { a, _ in a })
        let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 7)
        return VStack(spacing: Space.s) {
            HStack {
                Button { shift(-1) } label: { Image(systemName: "chevron.left").frame(width: 36, height: 32) }
                    .accessibilityLabel("上个月")
                Spacer()
                Text(monthTitle).font(.headline).foregroundStyle(Tone.ink)
                Spacer()
                Button { shift(1) } label: { Image(systemName: "chevron.right").frame(width: 36, height: 32) }
                    .accessibilityLabel("下个月")
            }
            .font(.subheadline.weight(.bold)).foregroundStyle(Tone.inkSoft).buttonStyle(PressableStyle())

            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(weekdaySymbols, id: \.self) { s in
                    Text(s).font(.caption2.weight(.semibold)).foregroundStyle(Tone.inkFaint)
                }
                ForEach(0..<blanks, id: \.self) { _ in Color.clear.frame(height: 44) }
                ForEach(range.days, id: \.self) { d in
                    dayCell(d, day: byDate[d], isToday: d == today)
                }
            }
            legend
        }
        .padding(Space.s)
        .background(Tone.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    private func dayCell(_ date: String, day: API.CalendarDay?, isToday: Bool) -> some View {
        let isSelected = selected == date
        let markers = day.map { CalendarMarker.markers($0.summary) } ?? []
        return Button { selected = date } label: {
            VStack(spacing: 3) {
                Text("\(Int(date.suffix(2)) ?? 0)")
                    .font(.data(.body, weight: isToday ? .bold : .semibold))
                    .foregroundStyle(isToday ? Tone.accent : Tone.ink)
                HStack(spacing: 2) {
                    ForEach(markers, id: \.self) { m in m.dot(size: 5) }
                }
                .frame(height: 5)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(isSelected ? Tone.accent.opacity(0.14) : (isToday ? Tone.accent.opacity(0.06) : .clear),
                        in: RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(dayLabel(date, markers: markers, isToday: isToday))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var legend: some View {
        FlowLayout(spacing: Space.s) {
            ForEach(CalendarMarker.allCases, id: \.self) { m in
                HStack(spacing: 4) {
                    m.dot(size: 6)
                    Text(m.label).font(.caption2).foregroundStyle(Tone.inkSoft)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.xs)
        .accessibilityElement(children: .combine)
    }

    // MARK: 合计

    private func totals(_ data: API.CalendarResponse) -> some View {
        let t = data.totals
        return VStack(alignment: .leading, spacing: Space.s) {
            Text("这个月").font(.headline).foregroundStyle(Tone.ink)
            HStack(spacing: Space.m) {
                stat(t.cooked, L("次做饭"))
                stat(t.mealsPlanned, L("顿安排"))
                stat(t.dining, L("次在外吃"))
                stat(t.purchased, L("样买的"))
                stat(t.expiring, L("样到期"))
            }
            if !data.topRecipes.isEmpty {
                Text("本月最常做").font(.subheadline.weight(.semibold)).foregroundStyle(Tone.ink).padding(.top, Space.xs)
                ForEach(data.topRecipes, id: \.recipeId) { r in
                    let local = RemoteID.uuid(.recipe, r.recipeId)
                    HStack {
                        if store.recipe(local) != nil {
                            NavigationLink(value: Route.recipe(local)) { Text(r.title).foregroundStyle(Tone.ink) }
                        } else {
                            Text(r.title).foregroundStyle(Tone.ink)
                        }
                        Spacer()
                        Text(L("\(r.count) 次")).font(.data(.subheadline)).foregroundStyle(Tone.inkSoft)
                    }
                    .font(.subheadline)
                }
            }
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tone.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    private func stat(_ n: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(n)").font(.data(.title3, weight: .bold)).foregroundStyle(Tone.ink)
            Text(label).font(.caption2).foregroundStyle(Tone.inkSoft)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: 工具

    private func selectedDay(_ data: API.CalendarResponse) -> API.CalendarDay? {
        guard let selected else { return nil }
        return data.days.first { $0.date == selected }
    }

    private func setToday() {
        let today = store.householdToday()
        year = Int(today.prefix(4)) ?? 2026
        month = Int(today.dropFirst(5).prefix(2)) ?? 1
        selected = today
    }

    private func shift(_ by: Int) {
        var m = month + by, y = year
        if m < 1 { m = 12; y -= 1 }
        if m > 12 { m = 1; y += 1 }
        year = y; month = m
        // 翻到今天所在的月就选今天，别的月份先选第一天
        let today = store.householdToday()
        selected = today.hasPrefix(String(format: "%04d-%02d", y, m)) ? today : String(format: "%04d-%02d-01", y, m)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func load() async {
        guard store.isServerMode, year > 0 else { return }
        let requested = key, y = year, m = month
        loading = true
        defer { loading = false }
        failed = nil
        do {
            let result = try await store.loadCalendar(year: y, month: m)
            // 读的时候又翻了页或换了空间：这份不是现在看的，丢掉
            guard requested == key else { return }
            loaded = (requested, result)
        } catch is CancellationError {
        } catch {
            guard requested == key else { return }
            failed = error.localizedDescription
        }
    }

    private var monthTitle: String {
        var c = DateComponents(); c.year = max(year, 1); c.month = max(month, 1); c.day = 1
        let d = Calendar(identifier: .gregorian).date(from: c) ?? .now
        return d.formatted(.dateTime.year().month(.wide))
    }

    private var weekdaySymbols: [String] {
        let s = Calendar.current.veryShortWeekdaySymbols
        let first = Calendar.current.firstWeekday - 1
        return Array(s[first...] + s[..<first])
    }

    private func dayLabel(_ date: String, markers: [CalendarMarker], isToday: Bool) -> String {
        let d = APIDate.date(date).map { $0.formatted(.dateTime.month().day()) } ?? date
        let parts = [isToday ? L("今天") : nil, d].compactMap { $0 } + markers.map(\.label)
        return parts.joined(separator: listSep)
    }
}

extension CalendarMarker {
    /// 小点：安排了（还没做）的饭是空心圈，和餐计划日子条一样；其余实心，颜色各不相同（三张色卡里都分得开）
    @ViewBuilder
    func dot(size: CGFloat) -> some View {
        if self == .planned {
            Circle().strokeBorder(color, lineWidth: 1.2).frame(width: size + 1, height: size + 1)
        } else {
            Circle().fill(color).frame(width: size, height: size)
        }
    }

    var color: Color {
        switch self {
        case .cooked: Tone.accent2
        case .planned: Tone.inkSoft
        case .dining: Tone.soon
        case .purchased: Tone.fresh
        case .expiring: Tone.expired
        }
    }
}

// MARK: - 一天的事

struct CalendarDayDetail: View {
    @Environment(AppStore.self) private var store
    let day: API.CalendarDay

    var body: some View {
        let events = day.events.filter { $0 != .unknown }
        VStack(alignment: .leading, spacing: Space.s) {
            Text(title).font(.headline).foregroundStyle(Tone.ink)
            if events.isEmpty {
                Text("这天没有记录").font(.subheadline).foregroundStyle(Tone.inkSoft)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(events.enumerated()), id: \.offset) { i, e in
                        if i > 0 { RowDivider(inset: 44) }
                        row(e)
                    }
                }
                .background(Tone.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            }
        }
    }

    private var title: String {
        let d = APIDate.date(day.date) ?? .now
        return day.date == store.householdToday() ? L("今天") : d.formatted(.dateTime.month().day().weekday())
    }

    @ViewBuilder
    private func row(_ e: API.CalendarEvent) -> some View {
        switch e {
        case let .meal(_, slot, status, entries):
            let s = MealSlot(serverValue: slot)
            link(APIDate.date(day.date).map { Route.mealPlanFrom($0) }) {
                line(symbol: s?.symbol ?? "fork.knife",
                     title: "\(s?.title ?? slot) · \(Self.statusText(status))",
                     detail: entries.map(\.title).joined(separator: listSep))
            }
        case let .cooked(recipeID, title, mealID):
            let local = RemoteID.uuid(.recipe, recipeID)
            link(store.recipe(local) != nil ? Route.recipe(local) : nil) {
                line(symbol: "checkmark.circle", title: L("做了「\(title)」"), detail: mealID.map(mealName))
            }
        case let .dining(_, title, place, rating):
            // 在外吃的记录还没有单独的页面（#188），只显示
            line(symbol: "takeoutbag.and.cup.and.straw", title: title,
                 detail: [place, rating.map { String(repeating: "★", count: max(0, min($0, 5))) }].compactMap { $0 }.joined(separator: " · "))
        case let .inventory(kind, count, items):
            inventory(kind, count: count, items: items)
        case .unknown:
            EmptyView()
        }
    }

    @ViewBuilder
    private func inventory(_ kind: String, count: Int, items: [API.CalendarItem]) -> some View {
        let (symbol, text): (String, String) = switch kind {
        case "purchased": ("bag", L("买了 \(count) 样"))
        case "needed_now": ("cart", L("\(count) 样要补"))
        default: ("hourglass", L("\(count) 样到期"))
        }
        let names = items.prefix(5).map { item in item.label.map { "\(item.name)（\($0)）" } ?? item.name }
        let more = count > names.count ? L("等") : ""
        VStack(alignment: .leading, spacing: Space.xs) {
            if kind == "needed_now" {
                Button { store.selectedTab = .shopping } label: {
                    line(symbol: symbol, title: text, detail: names.joined(separator: listSep) + more, chevron: true)
                }
                .buttonStyle(PressableStyle())
            } else {
                line(symbol: symbol, title: text, detail: nil)
                // 每样东西点进去看；已经用完、这台设备上没有的只显示名字
                FlowLayout(spacing: 6) {
                    ForEach(Array(items.prefix(5).enumerated()), id: \.offset) { i, item in
                        let local = RemoteID.uuid(.item, item.id)
                        if store.items.contains(where: { $0.id == local }) {
                            NavigationLink(value: Route.item(local)) { chip(names[i], linked: true) }
                                .buttonStyle(PressableStyle())
                        } else {
                            chip(names[i], linked: false)
                        }
                    }
                    if !more.isEmpty { chip(more, linked: false) }
                }
                .padding(.leading, 44).padding(.trailing, Space.m).padding(.bottom, Space.s)
            }
        }
    }

    private func chip(_ text: String, linked: Bool) -> some View {
        Text(text).font(.caption.weight(linked ? .semibold : .regular))
            .foregroundStyle(linked ? Tone.accent : Tone.inkSoft)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Tone.wash, in: Capsule())
    }

    @ViewBuilder
    private func link<Content: View>(_ route: Route?, @ViewBuilder _ content: () -> Content) -> some View {
        if let route {
            NavigationLink(value: route) { content() }.buttonStyle(PressableStyle())
        } else {
            content()
        }
    }

    private func line(symbol: String, title: String, detail: String?, chevron: Bool? = nil) -> some View {
        HStack(alignment: .top, spacing: Space.s) {
            Image(systemName: symbol).font(.subheadline).foregroundStyle(Tone.inkSoft).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Tone.ink)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(Tone.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if chevron == true { Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Tone.inkFaint) }
        }
        .padding(.horizontal, Space.m).padding(.vertical, Space.s)
        .contentShape(Rectangle())
    }

    /// 做饭记录是为哪顿做的：同一天的那顿饭在这天的事里就写餐次
    private func mealName(_ id: Int) -> String {
        for e in day.events {
            if case let .meal(mealID, slot, _, _) = e, mealID == id {
                return L("为\(MealSlot(serverValue: slot)?.title ?? slot)做的")
            }
        }
        return L("为餐计划里的一顿做的")
    }

    static func statusText(_ status: String) -> String {
        switch status {
        case "done": return L("做完了")
        case "skipped": return L("跳过了")
        default: return L("打算做")
        }
    }
}
