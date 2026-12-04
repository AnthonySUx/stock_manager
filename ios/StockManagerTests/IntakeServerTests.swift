import XCTest
@testable import StockManager

/// 连服务器时的 AI 入库：识别结果（增量操作）怎么变成待确认列表，确认时发了什么。
@MainActor
final class IntakeServerTests: XCTestCase {

    struct Sent { let method: String; let path: String; let contentType: String; let body: Data }
    nonisolated(unsafe) static var sent: [Sent] = []
    nonisolated(unsafe) static var parseReply = ""
    nonisolated(unsafe) static var imageReply: (Int, String)?

    /// 鸡蛋（分类 9、印刷日期、匹配到待买的番茄？不，匹配到 3 号番茄）、一项没分类的抽纸、一项被删掉的
    static let textParseReply = #"""
    {"operations": [
      {"op": "add", "candidate": {"temporary_id": "cand_0000000a", "name": "番茄", "raw_name": "番茄 2个", "quantity_value": 2, "quantity_unit": "个",
        "category_id": 9, "unopened_expiration_date": null, "suggested_unopened_expiration_date": "2026-12-06", "expiration_source": "estimated",
        "confidence": 0.9, "source": {"input_kind": "text"}, "matched_restock_id": 3, "restock_action": "done", "location": "冰箱"}},
      {"op": "add", "candidate": {"temporary_id": "cand_0000000b", "name": "抽纸", "quantity_value": 1, "quantity_unit": "提",
        "category_id": null, "confidence": 0.8, "source": {"input_kind": "text"}, "notes": "原木"}},
      {"op": "add", "candidate": {"temporary_id": "cand_0000000c", "name": "谢谢惠顾", "confidence": 0.2, "source": {"input_kind": "text"}}},
      {"op": "update", "temporary_id": "cand_0000000b", "changes": {"quantity_value": 3}},
      {"op": "delete", "temporary_id": "cand_0000000c", "reason_code": "non_product_line"},
      {"op": "clarify", "temporary_ids": ["cand_0000000b"], "question_code": "ambiguous_quantity", "question": "是 3 提还是 3 包？"}
    ], "unparsed_fragments": ["还有点别的"], "locale": "zh-CN", "warnings": []}
    """#

    static func handler(_ req: URLRequest) -> (Int, String) {
        let method = req.httpMethod ?? "GET"
        let path = req.url!.path
        if method == "GET" { return ServerModeTests.household(req) }
        sent.append(Sent(method: method, path: path, contentType: req.value(forHTTPHeaderField: "Content-Type") ?? "", body: body(of: req)))
        switch path {
        case "/api/intake/parse":
            if req.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/") == true, let imageReply {
                return imageReply
            }
            return (200, parseReply)
        case "/api/intake/confirm":
            return (201, #"{"created": [{"temporary_id": "cand_0000000a", "item_id": 80}, {"temporary_id": "cand_0000000b", "item_id": 81}], "restock_done": [3], "restock_partial": [], "warnings": []}"#)
        case "/api/speech/transcribe": return (200, #"{"transcript": "买了两盒牛奶", "duration_ms": 1800}"#)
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
        Self.parseReply = Self.textParseReply
        Self.imageReply = nil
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

    // MARK: 草稿

    func testDraftAppliesAddUpdateDeleteAndClarify() throws {
        let reply = try JSONDecoder().decode(API.IntakeParseResponse.self, from: Data(Self.textParseReply.utf8))
        var book = IntakeDraftBook()
        book.apply(reply)
        XCTAssertEqual(book.items.compactMap { $0["temporary_id"]?.string }, ["cand_0000000a", "cand_0000000b"])
        XCTAssertEqual(book.item("cand_0000000b")?["quantity_value"]?.number, 3)
        XCTAssertEqual(book.questions["cand_0000000b"], "是 3 提还是 3 包？")
        XCTAssertEqual(book.unparsed, ["还有点别的"])
    }

    func testCandidateMapping() throws {
        let today = APIDate.formatter.date(from: "2026-11-29")!
        let tomato: API.IntakeCandidateJSON = [
            "temporary_id": .string("cand_0000000a"), "name": .string("番茄"), "quantity_value": .number(2), "quantity_unit": .string("个"),
            "category_id": .number(9), "unopened_expiration_date": .null, "suggested_unopened_expiration_date": .string("2026-12-06"),
            "confidence": .number(0.9), "matched_restock_id": .number(3), "restock_action": .string("done"),
        ]
        let c = AICandidate(server: tomato, question: nil, categoryExists: { _ in true }, today: today)
        XCTAssertEqual(c.name, "番茄")
        XCTAssertEqual(c.qty, "2")
        XCTAssertEqual(c.subcategoryID, RemoteID.uuid(.category, 9))
        XCTAssertEqual(c.expiryDays, 7, "suggested date is used when nothing is printed")
        XCTAssertNil(c.needsReview)
        XCTAssertEqual(c.matchedRestockID, 3)
        XCTAssertEqual(c.restockAction, "done")

        let unsure: API.IntakeCandidateJSON = ["temporary_id": .string("cand_0000000b"), "name": .string("抽纸"), "quantity_value": .number(1),
                                               "quantity_unit": .string("提"), "category_id": .number(404), "confidence": .number(0.9)]
        let u = AICandidate(server: unsure, question: nil, categoryExists: { _ in false }, today: today)
        XCTAssertNil(u.subcategoryID, "unknown category ids are dropped")
        XCTAssertEqual(u.needsReview, "选一个分类")
        XCTAssertNil(u.expiryDays, "no date stays 「不填」")
        XCTAssertEqual(AICandidate(server: unsure, question: "几提？", categoryExists: { _ in true }).needsReview, "几提？")
    }

    func testConfirmItemKeepsServerFieldsAndUsesEdits() {
        var c = AICandidate(name: "小番茄", qty: "3", unit: "盒", subcategoryID: RemoteID.uuid(.category, 9), expiryDays: nil, needsReview: nil)
        c.temporaryID = "cand_0000000a"
        c.matchedRestockID = 3
        c.restockAction = "done"
        let original: API.IntakeCandidateJSON = ["raw_name": .string("番茄 2个"), "store_name": .string("盒马"), "location": .string("冰箱"),
                                                 "notes": .null, "specificity": .string("specific")]
        let item = AppStore.confirmItem(c, original: original, fallbackID: "cand_ffffffff")
        XCTAssertEqual(item.temporary_id, "cand_0000000a")
        XCTAssertEqual(item.name, "小番茄")
        XCTAssertEqual(item.category_id, 9)
        XCTAssertEqual(item.quantity_value, 3)
        XCTAssertEqual(item.quantity_unit, "盒")
        XCTAssertEqual(item.unopened_expiration_date, "infinite")
        XCTAssertEqual(item.location, "冰箱")
        XCTAssertEqual(item.raw_name, "番茄 2个")
        XCTAssertEqual(item.store_name, "盒马")
        XCTAssertEqual(item.specificity, "specific")
        XCTAssertEqual(item.matched_restock_id, 3)
        XCTAssertEqual(item.restock_action, "done")
    }

    // MARK: 识别 → 确认

    func testTextParseThenConfirm() async throws {
        let store = try await connected()
        store.intake.text = "番茄2个，抽纸1提"
        store.startIntakeParse()
        await store.intake.task?.value

        let parse = try XCTUnwrap(Self.sent.first { $0.path == "/api/intake/parse" })
        XCTAssertTrue(parse.contentType.hasPrefix("application/json"))
        let body = json(parse.body)
        XCTAssertEqual((body["input"] as? [String: Any])?["text"] as? String, "番茄2个，抽纸1提")
        XCTAssertEqual(((body["draft"] as? [String: Any])?["items"] as? [Any])?.count, 0)
        XCTAssertNotNil((body["context"] as? [String: Any])?["purchase_date"])

        XCTAssertEqual(store.intake.phase, .review)
        XCTAssertEqual(store.intake.candidates.map(\.name), ["番茄", "抽纸"])
        XCTAssertEqual(store.intake.candidates[1].qty, "3")
        XCTAssertEqual(store.intake.candidates[1].needsReview, "是 3 提还是 3 包？")

        // 抽纸没分类：服务器要分类，确认前先拦下
        let blocked = await store.confirmServerIntake(store.intake.candidates, client: store.server!)
        XCTAssertFalse(blocked)
        XCTAssertNil(Self.sent.first { $0.path == "/api/intake/confirm" })

        store.intake.candidates[1].subcategoryID = RemoteID.uuid(.category, 9)
        let ok = await store.confirmServerIntake(store.intake.candidates, client: store.server!)
        XCTAssertTrue(ok)
        let confirm = try XCTUnwrap(Self.sent.first { $0.path == "/api/intake/confirm" })
        let cb = json(confirm.body)
        XCTAssertEqual((cb["defaults"] as? [String: Any])?["owner_member_id"] as? Int, 1)
        let items = try XCTUnwrap(cb["items"] as? [[String: Any]])
        XCTAssertEqual(items.map { $0["temporary_id"] as? String }, ["cand_0000000a", "cand_0000000b"])
        XCTAssertEqual(items[0]["matched_restock_id"] as? Int, 3)
        XCTAssertEqual(items[0]["restock_action"] as? String, "done")
        XCTAssertEqual(items[0]["raw_name"] as? String, "番茄 2个")
        XCTAssertEqual(items[1]["notes"] as? String, "原木")
        XCTAssertEqual(items[1]["quantity_value"] as? Double, 3)
        XCTAssertNil(Self.sent.first { $0.path == "/api/items" }, "new stock goes through intake/confirm, not one POST per item")
    }

    func testEmptyResultIsAFailureWithTheUnparsedText() async throws {
        Self.parseReply = #"{"operations": [], "unparsed_fragments": ["asdf"], "locale": "zh-CN", "warnings": []}"#
        let store = try await connected()
        store.intake.text = "asdf"
        store.startIntakeParse()
        await store.intake.task?.value
        XCTAssertEqual(store.intake.phase, .input)
        XCTAssertEqual(store.intake.state, .failed("没认出要入库的东西（没看懂：asdf）"))
        XCTAssertEqual(store.intake.text, "asdf", "what you wrote is kept")
    }

    func testPhotosAreSentAsMultipart() async throws {
        let store = try await connected()
        let img = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { ctx in
            UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        store.intake.addPhotos([IntakePhoto(image: img), IntakePhoto(image: img)])
        store.startIntakeParse()
        await store.intake.task?.value

        let parse = try XCTUnwrap(Self.sent.first { $0.path == "/api/intake/parse" })
        XCTAssertTrue(parse.contentType.hasPrefix("multipart/form-data; boundary="))
        let text = String(decoding: parse.body, as: UTF8.self)
        XCTAssertTrue(text.contains(#"name="payload""#))
        XCTAssertEqual(text.components(separatedBy: #"name="images"; filename="#).count - 1, 2)
        XCTAssertTrue(text.contains("Content-Type: image/jpeg"))
        XCTAssertEqual(store.intake.candidates.count, 2)
    }

    func testMixedRequestsReuseDraftAndKeepEditedReviewFields() async throws {
        let store = try await connected()
        let session = store.intake
        let photo = IntakePhoto(image: UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        })
        Self.imageReply = (200, #"""
        {"operations": [
          {"op":"update", "temporary_id":"cand_0000000a",
           "changes":{"unopened_expiration_date":"2026-12-20", "expiration_source":"printed"}},
          {"op":"add", "candidate":{"temporary_id":"cand_0000000d", "name":"牛奶", "quantity_value":2,
           "quantity_unit":"盒", "confidence":0.9, "source":{"input_kind":"product_closeup"}}}
        ]}
        """#)
        session.text = "番茄2个，抽纸1提"
        session.addPhotos([photo, photo])
        store.startIntakeParse()
        await session.task?.value

        let requests = Self.sent.filter { $0.path == "/api/intake/parse" }
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(requests.first?.contentType.hasPrefix("application/json") == true)
        let second = try XCTUnwrap(requests.last)
        XCTAssertTrue(second.contentType.hasPrefix("multipart/form-data"))
        let draft = try multipartDraft(second)
        XCTAssertEqual(draft.compactMap { $0["temporary_id"] as? String }, ["cand_0000000a", "cand_0000000b"])
        XCTAssertEqual(draft.last?["quantity_value"] as? Double, 3)
        XCTAssertEqual(session.candidates.map(\.name), ["番茄", "抽纸", "牛奶"])
        XCTAssertEqual(session.draft.item("cand_0000000a")?["expiration_source"]?.string, "printed")

        let original = try XCTUnwrap(session.candidates.first)
        session.candidates[0].name = "小番茄"
        session.candidates[0].qty = "8"
        session.candidates[0].unit = "盒"
        session.candidates[0].subcategoryID = nil
        session.candidates[0].expiryDays = nil
        session.candidates[0].include = false
        session.candidates[0].merge = false
        session.continueAdding()
        Self.imageReply = (200, #"""
        {"operations": [
           {"op":"update", "temporary_id":"cand_0000000a", "changes":{"name":"番茄", "quantity_value":2,
            "quantity_unit":"个", "category_id":9, "unopened_expiration_date":"2026-12-24", "expiration_source":"printed"}},
           {"op":"add","candidate":{"temporary_id":"cand_0000000e","name":"豆腐","quantity_value":1,
            "quantity_unit":"盒","confidence":0.9,"source":{"input_kind":"receipt"}}}
        ]}
        """#)
        session.addPhotos([photo])
        store.startIntakeParse()
        await session.task?.value

        let supplement = try multipartDraft(XCTUnwrap(Self.sent.last))
        let sentEdit = try XCTUnwrap(supplement.first)
        XCTAssertEqual(sentEdit["name"] as? String, "小番茄")
        XCTAssertEqual(sentEdit["quantity_value"] as? Double, 8)
        XCTAssertEqual(sentEdit["quantity_unit"] as? String, "盒")
        XCTAssertTrue(sentEdit["category_id"] is NSNull)
        XCTAssertEqual(sentEdit["unopened_expiration_date"] as? String, "infinite")
        XCTAssertEqual(session.candidates.map(\.name), ["小番茄", "抽纸", "牛奶", "豆腐"])
        let edited = try XCTUnwrap(session.candidates.first)
        XCTAssertEqual(edited.id, original.id)
        XCTAssertEqual(edited.qty, "8")
        XCTAssertEqual(edited.unit, "盒")
        XCTAssertNil(edited.subcategoryID)
        XCTAssertNil(edited.expiryDays)
        XCTAssertFalse(edited.include)
        XCTAssertFalse(edited.merge)
    }

    private func multipartDraft(_ request: Sent) throws -> [[String: Any]] {
        let body = String(decoding: request.body, as: UTF8.self)
        let payload = try XCTUnwrap(body.components(separatedBy: "\r\n").first { $0.hasPrefix("{") })
        let parsed = json(Data(payload.utf8))
        return try XCTUnwrap((parsed["draft"] as? [String: Any])?["items"] as? [[String: Any]])
    }

    func testTranscribeSendsWavAndFeature() async throws {
        let result = try await ServerModeTests.client().transcribe(wav: Data("RIFF0000WAVE".utf8), feature: "stock_intake")
        XCTAssertEqual(result.transcript, "买了两盒牛奶")
        let sent = try XCTUnwrap(Self.sent.first)
        XCTAssertEqual(sent.path, "/api/speech/transcribe")
        let text = String(decoding: sent.body, as: UTF8.self)
        XCTAssertTrue(text.contains(#"name="audio"; filename="recording.wav""#))
        XCTAssertTrue(text.contains("Content-Type: audio/wav"))
        XCTAssertTrue(text.contains("name=\"feature\"\r\n\r\nstock_intake\r\n"))
    }
}
