import Foundation

struct RecommendationDay: Equatable {
    let calendar: Calendar
    let start: Date

    init(now: Date, calendar: Calendar) {
        self.calendar = calendar
        start = calendar.startOfDay(for: now)
    }

    func daysUntil(_ date: Date) -> Int {
        calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: date)).day ?? 0
    }

    func relativeName(_ date: Date) -> String {
        switch daysUntil(date) {
        case 0: return L("今天")
        case 1: return L("明天")
        case 2: return L("后天")
        case -1: return L("昨天")
        default: return date.monthDay
        }
    }
}

struct ScoringItem {
    let item: InventoryItem
    let canonical: Canon
    let unit: String
    let daysLeft: Int?

    var expired: Bool { (daysLeft ?? 0) < 0 }
}

struct ScoringMatch {
    let entry: ScoringItem
    let fit: Fit
    let note: String

    var match: IngredientMatch { IngredientMatch(item: entry.item, fit: fit, note: note) }
}

struct RecommendationCache {
    enum Input {
        case inventory, recipes, scores, day
    }

    struct Evaluations {
        let sorted: [RecipeEval]
        let byID: [UUID: RecipeEval]
    }

    private(set) var day: RecommendationDay?
    var inventory: [String: [ScoringItem]]?
    private(set) var evaluations: Evaluations?
    private(set) var previousByID: [UUID: RecipeEval] = [:]
    var evaluationCount = 0

    mutating func advance(to day: RecommendationDay) {
        if self.day != day {
            invalidate(.day)
            self.day = day
        }
    }

    mutating func invalidate(_ input: Input) {
        switch input {
        case .recipes:
            if let evaluations { previousByID = evaluations.byID }
        case .inventory:
            inventory = nil
            previousByID = [:]
        case .day:
            day = nil
            inventory = nil
            previousByID = [:]
        case .scores:
            previousByID = [:]
        }
        evaluations = nil
    }

    mutating func store(_ evaluations: Evaluations) {
        self.evaluations = evaluations
        previousByID = [:]
    }
}
