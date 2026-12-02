import Foundation

/// Local accounts have always lived in memory. Keep their data scoped to the
/// signed-in household so entering the demo does not replace a registered family.
struct LocalHouseholdSnapshot {
    let family: Family?
    let members: [Member]
    let categories: [CategoryGroup]
    let items: [InventoryItem]
    let recipes: [Recipe]
    let shopping: [ShoppingItem]
    let shoppingCategories: [ShoppingCategory]
    let cookware: [Cookware]
    let menu: [MenuEntry]
    let activities: [Activity]
    let cookHistory: [UUID: Date]
    let locations: [String]
    let history: [HistoryEntry]
    let expiringDays: Int
    let defaultThresholdDays: Int
    let nextShoppingDate: Date
    let shoppingIntervalDays: Int
    let timezoneCity: String
    let tastePrefs: [String]
    let lastSubcategoryID: UUID?
    let lastUnit: String
    let lastLocation: String
    let dismissedSuggestions: Set<UUID>

    init(_ store: AppStore) {
        family = store.family
        members = store.members
        categories = store.categories
        items = store.items
        recipes = store.recipes
        shopping = store.shopping
        shoppingCategories = store.shoppingCategories
        cookware = store.cookware
        menu = store.menu
        activities = store.activities
        cookHistory = store.cookHistory
        locations = store.managedLocations
        history = store.history
        expiringDays = store.expiringDays
        defaultThresholdDays = store.defaultThresholdDays
        nextShoppingDate = store.nextShoppingDate
        shoppingIntervalDays = store.shoppingIntervalDays
        timezoneCity = store.timezoneCity
        tastePrefs = store.tastePrefs
        lastSubcategoryID = store.lastSubcategoryID
        lastUnit = store.lastUnit
        lastLocation = store.lastLocation
        dismissedSuggestions = store.dismissedSuggestions
    }

    func restore(to store: AppStore) {
        store.family = family
        store.members = members
        store.categories = categories
        store.items = items
        store.recipes = recipes
        store.shopping = shopping
        store.shoppingCategories = shoppingCategories
        store.cookware = cookware
        store.menu = menu
        store.activities = activities
        store.cookHistory = cookHistory
        store.managedLocations = locations
        store.history = history
        store.expiringDays = expiringDays
        store.defaultThresholdDays = defaultThresholdDays
        store.nextShoppingDate = nextShoppingDate
        store.shoppingIntervalDays = shoppingIntervalDays
        store.timezoneCity = timezoneCity
        store.tastePrefs = tastePrefs
        store.lastSubcategoryID = lastSubcategoryID
        store.lastUnit = lastUnit
        store.lastLocation = lastLocation
        store.dismissedSuggestions = dismissedSuggestions
    }
}
