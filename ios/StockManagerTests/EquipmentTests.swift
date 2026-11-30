import XCTest
@testable import StockManager

/// 厨具（#131）：替代组「高压锅或蒸锅」、服务器的「设置过厨具」、厨具设置写回、菜谱厨具写回。
@MainActor
final class EquipmentTests: XCTestCase {

    struct Sent { let method: String; let path: String; let body: Data }
    nonisolated(unsafe) static var sent: [Sent] = []
    nonisolated(unsafe) static var settings = ""
    nonisolated(unsafe) static var recipeEquipment = #"[["oven"]]"#

    private var savedMember: Any?

    override func setUp() async throws {
        savedMember = UserDefaults.standard.object(forKey: "server.memberID")
        UserDefaults.standard.set(1, forKey: "server.memberID")
        Self.sent = []
        Self.settings = #"{"expiration_reminder_days": "3", "default_locale": null, "default_timezone": null, "kitchen_equipment": [], "kitchen_equipment_configured": true}"#
        Self.recipeEquipment = #"[["oven"]]"#
        StubProtocol.handler = Self.handler
    }

    override func tearDown() async throws {
        StubProtocol.handler = nil
        UserDefaults.standard.set(savedMember, forKey: "server.memberID")
    }

    static func handler(_ req: URLRequest) -> (Int, String) {
        let method = req.httpMethod ?? "GET"
        let path = req.url!.path
        switch (method, path) {
        case ("GET", "/api/settings"): return (200, settings)
        case ("GET", "/api/recipes"):
            return (200, #"""
            [{"id": 360, "source_type": "howtocook", "source_name": "HowToCook", "title": "烤鸡翅", "category": "meat_dish",
              "difficulty": null, "cook_time_minutes": null, "is_user_created": false, "base_recipe_id": null, "is_favorite": false,
              "has_been_cooked": false, "equipment": \#(recipeEquipment), "missing_equipment": [], "cover_mode": "none", "cover": null, "created_at": null}]
            """#)
        case ("GET", _): return ServerModeTests.household(req)
        default:
            sent.append(Sent(method: method, path: path, body: req.httpBody ?? req.bodyStreamData ?? Data()))
            return (200, settings)
        }
    }

    private func connected() async throws -> AppStore {
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        return store
    }

    // MARK: 替代组

    func testAlternativeGroupsSplitIntoCodes() {
        XCTAssertEqual(EquipmentCatalog.alternatives("高压锅或蒸锅"), ["高压锅", "蒸锅"])
        XCTAssertEqual(EquipmentCatalog.codes(forName: "高压锅或蒸锅"), ["pressure_cooker", "steamer"])
        XCTAssertEqual(EquipmentCatalog.codes(forName: "烤箱"), ["oven"])
        XCTAssertEqual(EquipmentCatalog.codes(forName: "炒锅"), [], "basic cookware is not recorded")
    }

    func testOwningOneAlternativeIsEnough() {
        let store = AppStore()
        store.cookware = [Cookware(name: "蒸锅", addedBy: UUID()), Cookware(name: "高压锅", addedBy: UUID())]
        XCTAssertTrue(store.hasTool("高压锅或蒸锅"))
        XCTAssertTrue(store.hasTool("空气炸锅或蒸锅"))
        XCTAssertTrue(store.hasTool("电压力锅"), "another name for the same code")
        XCTAssertFalse(store.hasTool("烤箱或空气炸锅"))
    }

    func testRecipeWriteKeepsAlternativeGroups() throws {
        let mapper = RemoteMapper(members: [], actingMemberID: UUID())
        var r = Recipe(name: "蒸排骨", emoji: "🍖", category: "荤菜", source: .user, minutes: 40, servings: 2, difficulty: "简单",
                       ingredients: [], tools: [RecipeTool(name: "高压锅或蒸锅"), RecipeTool(name: "炒锅"), RecipeTool(name: "电子秤")],
                       steps: [RecipeStep(text: "蒸")])
        XCTAssertEqual(try mapper.recipeWrite(r).equipment, [["pressure_cooker", "steamer"], ["kitchen_scale"]])
        r.tools = []
        XCTAssertEqual(try mapper.recipeWrite(r).equipment, [], "no tools clears the requirements")
    }

    // MARK: 服务器的「设置过厨具」

    func testConfiguredWithNoEquipmentStillMarksTheOvenMissing() async throws {
        let store = try await connected()
        XCTAssertTrue(store.cookware.isEmpty)
        XCTAssertTrue(store.cookwareConfigured, "configured on the server, with nothing ticked")
        let e = store.evaluate(store.recipes[0])
        XCTAssertEqual(e.missingKeyTools, ["烤箱"])
        XCTAssertEqual(e.headline, "缺烤箱")
    }

    func testNotConfiguredDoesNotFilter() async throws {
        Self.settings = #"{"expiration_reminder_days": "3", "default_locale": null, "default_timezone": null, "kitchen_equipment": [], "kitchen_equipment_configured": false}"#
        let store = try await connected()
        XCTAssertFalse(store.cookwareConfigured)
        XCTAssertEqual(store.evaluate(store.recipes[0]).missingKeyTools, [])
    }

    func testAlternativeGroupFromTheServerCountsWhenOneIsOwned() async throws {
        Self.recipeEquipment = #"[["pressure_cooker", "steamer"]]"#
        Self.settings = #"{"expiration_reminder_days": "3", "default_locale": null, "default_timezone": null, "kitchen_equipment": ["steamer"], "kitchen_equipment_configured": true}"#
        let store = try await connected()
        XCTAssertEqual(store.recipes[0].tools.map(\.name), ["电压力锅或蒸锅"])
        XCTAssertEqual(store.evaluate(store.recipes[0]).missingKeyTools, [])
    }

    // MARK: 设置写回

    func testSavingEquipmentPatchesSettingsAndMarksConfigured() async throws {
        Self.settings = #"{"expiration_reminder_days": "3", "default_locale": null, "default_timezone": null, "kitchen_equipment": [], "kitchen_equipment_configured": false}"#
        let store = try await connected()
        XCTAssertFalse(store.cookwareConfigured)
        XCTAssertTrue(store.commit("添加厨具", toast: nil) {
            store.cookware.append(Cookware(name: "烤箱", addedBy: store.meID))
            store.cookware.append(Cookware(name: "蒸笼", addedBy: store.meID))
        })
        XCTAssertTrue(store.cookwareConfigured)
        await store.waitForPendingWrites()
        let patch = try XCTUnwrap(Self.sent.first { $0.method == "PATCH" && $0.path == "/api/settings" })
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: patch.body) as? [String: Any])
        XCTAssertEqual(body["kitchen_equipment"] as? [String], ["oven", "steamer"])
    }
}
