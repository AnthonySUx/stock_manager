import XCTest
@testable import StockManager

/// 连服务器时的 AI 探索和菜谱封面。
@MainActor
final class ExploreServerTests: XCTestCase {

    struct Sent { let method: String; let path: String; let body: Data }
    nonisolated(unsafe) static var sent: [Sent] = []
    nonisolated(unsafe) static var streamReply = ""

    static let goodStream = """
    : ping

    event: idea
    data: {"idea_id": "a", "title": "番茄蛋花汤", "description": "番茄煮出汤，蛋花一飘就好。", "source_type": "ai_idea", "recipe_id": null, "matched_ingredients": ["鸡蛋"], "missing_ingredients": ["番茄"], "estimated_time_minutes": 15, "can_expand_to_recipe": true}

    event: idea
    data: {"idea_id": "b", "title": "西红柿炒鸡蛋", "description": null, "reason": "家里就有这道", "source_type": "existing_recipe", "recipe_id": 359, "matched_ingredients": ["鸡蛋"], "missing_ingredients": [], "estimated_time_minutes": null}

    event: done
    data: {"mode": "ai", "input_mode": "structured", "locale": "zh-CN", "warnings": [], "count": 2}

    """

    static let expandReply = #"""
    {"recipe_draft": {"title": "番茄蛋花汤", "category": null, "description": "清爽", "difficulty": "简单", "servings": "2人份",
      "cook_time_minutes": 15, "raw_markdown": "# 番茄蛋花汤",
      "ingredients": [{"ingredient_name": "番茄", "quantity": "2", "unit": "个", "is_optional": false, "is_seasoning": false, "sort_order": 0},
                      {"ingredient_name": "盐", "quantity": "适量", "unit": null, "is_optional": false, "is_seasoning": true, "sort_order": 1}],
      "steps": [{"step_number": 1, "instruction": "番茄切块煮开"}, {"step_number": 2, "instruction": "淋蛋液"}],
      "equipment": []},
     "draft_hash": "\#(String(repeating: "a", count: 64))", "locale": "zh-CN", "warnings": []}
    """#

    static func handler(_ req: URLRequest) -> (Int, String) {
        let method = req.httpMethod ?? "GET"
        let path = req.url!.path
        if method == "GET" {
            if path == "/api/photos/5/image" {
                return (200, "PNG")   // 由 imageHandler 处理；这里不会走到
            }
            return ServerModeTests.household(req)
        }
        sent.append(Sent(method: method, path: path, body: body(of: req)))
        switch path {
        case "/api/recipes/explore/stream": return (200, streamReply)
        case "/api/recipes/explore/expand": return (200, expandReply)
        case "/api/recipes":
            return (201, #"{"id": 401, "source_type": "ai_saved", "source_name": "AI", "source_url": null, "license_name": null, "title": "番茄蛋花汤", "category": "soup", "description": null, "difficulty": null, "servings": null, "cook_time_minutes": 15, "is_user_created": true, "base_recipe_id": null, "is_favorite": false, "has_been_cooked": false, "ingredients": [], "steps": [], "equipment": [], "missing_equipment": [], "created_at": null}"#)
        default: return (404, #"{"code": "not_found", "params": {}, "detail": "x"}"#)
        }
    }

    private static func body(of req: URLRequest) -> Data {
        if let b = req.httpBody { return b }
        guard let stream = req.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        return data
    }

    private var savedMember: Any?

    override func setUp() async throws {
        savedMember = UserDefaults.standard.object(forKey: "server.memberID")
        Self.sent = []
        Self.streamReply = Self.goodStream
        StubProtocol.handler = Self.handler
    }

    override func tearDown() async throws {
        StubProtocol.handler = nil
        UserDefaults.standard.set(savedMember, forKey: "server.memberID")
    }

    private func connected() async throws -> AppStore {
        UserDefaults.standard.set(1, forKey: "server.memberID")
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        return store
    }

    private func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    // MARK: 灵感

    func testStreamedIdeasArriveOneByOne() async throws {
        let store = try await connected()
        store.explore.selected = ["鸡蛋"]
        store.explore.tasteText = "清淡"
        store.startExploreIdeas()
        await store.explore.task?.value

        XCTAssertEqual(store.explore.ideas.map(\.title), ["番茄蛋花汤", "西红柿炒鸡蛋"])
        XCTAssertEqual(store.explore.ideas[0].minutes, 15)
        XCTAssertEqual(store.explore.ideas[0].missing, ["番茄"])
        XCTAssertNil(store.explore.ideas[0].existingRecipe)
        XCTAssertEqual(store.explore.ideas[1].existingRecipe, RemoteID.uuid(.recipe, 359), "existing recipes open instead of expanding")
        XCTAssertEqual(store.explore.ideas[1].pitch, "家里就有这道")
        XCTAssertEqual(store.explore.ideaEnds.count, 2)
        XCTAssertTrue(store.explore.streamText.hasPrefix("好的，用上 鸡蛋，口味偏 清淡，给你几个想法："))
        XCTAssertTrue(store.explore.streamText.contains("1. 番茄蛋花汤 —— 番茄煮出汤"))
        XCTAssertFalse(store.explore.streaming)
        XCTAssertEqual(store.explore.state, .done)

        let req = json(try XCTUnwrap(Self.sent.first { $0.path == "/api/recipes/explore/stream" }).body)
        XCTAssertEqual(req["mode"] as? String, "structured")
        let structured = try XCTUnwrap(req["structured"] as? [String: Any])
        XCTAssertEqual(structured["inventory_item_ids"] as? [Int], [7], "selected stock is sent by id")
        XCTAssertEqual(structured["flavors"] as? [String], ["清淡"])
        XCTAssertNil(req["natural_language"])
    }

    func testWrittenIdeaIsSentAsNaturalLanguage() async throws {
        let store = try await connected()
        store.explore.idea = "想喝汤"
        store.explore.selected = ["鸡蛋"]
        let req = store.exploreRequest(store.explore)
        XCTAssertEqual(req.mode, "natural_language")
        XCTAssertNil(req.structured)
        XCTAssertEqual(req.natural_language, "想喝汤\n想用上：鸡蛋")
    }

    func testErrorEventFailsTheRun() async throws {
        Self.streamReply = "event: error\ndata: {\"code\": \"ai_upstream_error\"}\n\n"
        let store = try await connected()
        store.explore.selected = ["鸡蛋"]
        store.startExploreIdeas()
        await store.explore.task?.value
        XCTAssertTrue(store.explore.ideas.isEmpty)
        XCTAssertEqual(store.explore.state, .failed("AI 服务暂时出错，稍后再试"))
        XCTAssertTrue(store.explore.streamText.contains("没能生成"))
    }

    // MARK: 展开 → 保存

    private func expanded() async throws -> (AppStore, Recipe) {
        let store = try await connected()
        store.startExploreIdeas()
        await store.explore.task?.value
        store.expandExploreIdea(store.explore.ideas[0])
        await store.explore.task?.value
        let expand = try XCTUnwrap(Self.sent.first { $0.path == "/api/recipes/explore/expand" })
        let idea = try XCTUnwrap(json(expand.body)["idea"] as? [String: Any])
        XCTAssertEqual(idea["idea_id"] as? String, "a", "the idea goes back as the server sent it")
        return (store, try XCTUnwrap(store.explore.draft))
    }

    func testExpandMapsTheDraft() async throws {
        let (_, d) = try await expanded()
        XCTAssertEqual(d.name, "番茄蛋花汤")
        XCTAssertEqual(d.category, "未分类", "no category yet: the user picks one before saving")
        XCTAssertEqual(d.ingredients.map(\.name), ["番茄", "盐"])
        XCTAssertEqual(d.ingredients[0].amount, 2)
        XCTAssertEqual(d.steps.map(\.text), ["番茄切块煮开", "淋蛋液"])
        XCTAssertTrue(d.fromAIDraft)
        XCTAssertNotNil(d.aiDraft)
    }

    func testUnchangedDraftIsSavedAsTheDraftWithItsHash() async throws {
        let (store, d) = try await expanded()
        var r = d
        r.category = "汤"
        XCTAssertTrue(store.commit("保存菜谱", toast: nil) { store.saveRecipe(r) })
        await store.waitForPendingWrites()
        let body = json(try XCTUnwrap(Self.sent.first { $0.path == "/api/recipes" }).body)
        XCTAssertEqual(body["ai_draft_hash"] as? String, String(repeating: "a", count: 64))
        XCTAssertEqual(body["category"] as? String, "soup")
        XCTAssertEqual(body["servings"] as? String, "2人份", "draft text, not the app's rounded version")
        XCTAssertEqual(body["raw_markdown"] as? String, "# 番茄蛋花汤")
        XCTAssertEqual((body["ingredients"] as? [[String: Any]])?[1]["is_seasoning"] as? Bool, true)
    }

    func testEditedDraftIsSavedWithoutTheHash() async throws {
        let (store, d) = try await expanded()
        var r = d
        r.category = "汤"
        r.steps.append(RecipeStep(text: "撒葱花"))
        XCTAssertTrue(store.commit("保存菜谱", toast: nil) { store.saveRecipe(r) })
        await store.waitForPendingWrites()
        let body = json(try XCTUnwrap(Self.sent.first { $0.path == "/api/recipes" }).body)
        XCTAssertNil(body["ai_draft_hash"])
        XCTAssertEqual((body["steps"] as? [Any])?.count, 3)
    }

    // MARK: 封面

    func testCoverMapping() throws {
        let photo = #"{"id": 5, "recipe_id": 359, "origin": "upload", "group": "cover", "width": 800, "height": 600, "image_url": "/api/photos/5/image", "thumb_url": "/api/photos/5/image?size=thumb"}"#
        func summary(_ mode: String) throws -> API.RecipeSummary {
            let s = #"{"id": 359, "source_type": "user", "source_name": "User", "title": "番茄炒蛋", "category": "vegetable_dish", "difficulty": null, "cook_time_minutes": null, "is_user_created": true, "base_recipe_id": null, "is_favorite": false, "has_been_cooked": false, "equipment": [], "missing_equipment": [], "cover_mode": "\#(mode)", "cover": \#(photo), "created_at": null}"#
            let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
            return try d.decode(API.RecipeSummary.self, from: Data(s.utf8))
        }
        let mapper = RemoteMapper(members: [], actingMemberID: UUID())
        let chosen = mapper.recipe(summary: try summary("chosen"))
        XCTAssertEqual(chosen.serverCover, "/api/photos/5/image")
        XCTAssertEqual(chosen.serverCoverThumb, "/api/photos/5/image?size=thumb")
        XCTAssertNil(mapper.recipe(summary: try summary("none")).serverCover, "cover_mode none shows no photo")
    }

    func testCoverIsFetchedWithTheTokenAndCached() async throws {
        let png = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { ctx in
            UIColor.blue.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        nonisolated(unsafe) var auth: [String?] = []
        StubProtocol.dataHandler = { req in
            auth.append(req.value(forHTTPHeaderField: "Authorization"))
            return (200, png)
        }
        defer { StubProtocol.dataHandler = nil; RemotePhotos.client = nil }
        RemotePhotos.client = ServerModeTests.client()
        await Task.yield()
        await RemotePhotos.shared.load("/api/photos/5/image?size=thumb")
        await RemotePhotos.shared.load("/api/photos/5/image?size=thumb")
        XCTAssertNotNil(RemotePhotos.shared.image("/api/photos/5/image?size=thumb"))
        XCTAssertEqual(auth, ["Bearer t0ken"], "fetched once, with the household token")
    }
}
