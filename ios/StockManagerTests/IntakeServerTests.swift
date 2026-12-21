import XCTest
@testable import StockManager

/// 连服务器时的 AI 入库：识别结果（增量操作）怎么变成待确认列表，确认时发了什么。
@MainActor
final class IntakeServerTests: XCTestCase {

    struct Sent {
        let method: String
        let path: String
        let query: String?
        let timeout: TimeInterval
        let contentType: String
        let body: Data
    }
    nonisolated(unsafe) static var sent: [Sent] = []
    nonisolated(unsafe) static var parseReply = ""
    nonisolated(unsafe) static var confirmError: String?
    nonisolated(unsafe) static var imageReply: (Int, String)?
    nonisolated(unsafe) static var results: [String: String] = [:]
    nonisolated(unsafe) static var history: [String: String] = [:]
    nonisolated(unsafe) static var detailStatuses: [String] = []
    nonisolated(unsafe) static var nextImageError: String?
    static let historicalID = "aaaaaaaa-0000-4000-8000-000000000001"
    static let otherKindID = "bbbbbbbb-0000-4000-8000-000000000002"
    static let runningID = "cccccccc-0000-4000-8000-000000000003"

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
        if method == "GET" && !path.hasPrefix("/api/ai-jobs") { return ServerModeTests.household(req) }
        sent.append(Sent(method: method, path: path, query: req.url?.query, timeout: req.timeoutInterval,
                         contentType: req.value(forHTTPHeaderField: "Content-Type") ?? "", body: body(of: req)))

        if path.hasPrefix("/api/ai-jobs/"), let id = req.url?.lastPathComponent {
            if method == "DELETE" {
                if history[id]?.contains(#""status":"running""#) == true {
                    history[id] = jobJSON(id, status: "cancelled")
                } else {
                    history.removeValue(forKey: id)
                }
                results.removeValue(forKey: id)
                return (204, "")
            }
            if !detailStatuses.isEmpty {
                let status = detailStatuses.removeFirst()
                if status == "timeout" { return (504, #"{"code":"bad_gateway"}"#) }
                return (200, jobJSON(id, status: status))
            }
            if let result = results[id] { return (200, result) }
            if let result = history[id] { return (200, result) }
        }

        switch path {
        case "/api/ai-jobs":
            return (200, "[" + history.values.joined(separator: ",") + "]")
        case "/api/intake/parse-jobs":
            let id = UUID().uuidString.lowercased()
            if req.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/") == true {
                if let error = nextImageError {
                    results[id] = jobJSON(id, status: "failed", error: error)
                    nextImageError = nil
                } else if let (status, body) = imageReply {
                    guard status == 200 else { return (status, body) }
                    results[id] = jobJSON(id, result: body)
                } else {
                    results[id] = jobJSON(id, result: parseReply)
                }
            } else {
                results[id] = jobJSON(id, result: parseReply)
            }
            return (202, #"{"job_id":"\#(id)","status":"queued"}"#)
        case "/api/intake/confirm":
            if let error = confirmError { return (422, error) }
            return (201, #"{"created": [{"temporary_id": "cand_0000000a", "item_id": 80}, {"temporary_id": "cand_0000000b", "item_id": 81}], "restock_done": [3], "restock_partial": [], "warnings": []}"#)
        case "/api/speech/transcribe": return (200, #"{"transcript": "买了两盒牛奶", "duration_ms": 1800}"#)
        default: return (404, #"{"code": "not_found", "params": {}, "detail": "x"}"#)
        }
    }

    static func jobJSON(_ id: String, kind: String = "intake_parse", status: String = "succeeded",
                        result: String = "null", error: String? = nil) -> String {
        let errorValue = error.map { "\"\($0)\"" } ?? "null"
        return #"""
        {"job_id":"\#(id)","kind":"\#(kind)","status":"\#(status)","member_id":1,"error_code":\#(errorValue),
         "created_at":"2026-12-01T08:00:00.123456Z","started_at":"2026-12-01T08:00:01Z",
         "finished_at":null,"expires_at":null,"result":\#(result)}
        """#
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
        Self.confirmError = nil
        Self.imageReply = nil
        Self.results = [:]
        Self.history = [:]
        Self.detailStatuses = []
        Self.nextImageError = nil
        StubProtocol.handler = Self.handler
    }

    override func tearDown() async throws {
        StubProtocol.handler = nil
        UserDefaults.standard.set(savedMember, forKey: "server.memberID")
    }

    private func connected(persistence: IntakePersistence? = nil, downloads: IntakeDownloading? = nil,
                           notifier: IntakeNotifying? = nil, foreground: Bool = true) async throws -> AppStore {
        UserDefaults.standard.set(1, forKey: "server.memberID")
        let store = AppStore()
        store.intakePersistence = persistence
        store.intakeDownloads = downloads
        store.intakeNotifier = notifier
        store.intakeInForeground = foreground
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
        Self.detailStatuses = ["queued", "running", "timeout", "running"]
        store.intake.text = "番茄2个，抽纸1提"
        store.startIntakeParse()
        await store.intake.task?.value

        let parse = try XCTUnwrap(Self.sent.first { $0.path == "/api/intake/parse-jobs" })
        XCTAssertTrue(parse.contentType.hasPrefix("application/json"))
        let body = json(parse.body)
        XCTAssertEqual((body["input"] as? [String: Any])?["text"] as? String, "番茄2个，抽纸1提")
        XCTAssertEqual(((body["draft"] as? [String: Any])?["items"] as? [Any])?.count, 0)
        XCTAssertNotNil((body["context"] as? [String: Any])?["purchase_date"])

        let job = try XCTUnwrap(store.intake.jobs.first)
        XCTAssertEqual(job.stepNumber, 1)
        let polls = Self.sent.filter { $0.query == "wait=25" }
        XCTAssertEqual(polls.count, 5)
        XCTAssertTrue(polls.allSatisfy { $0.timeout > 25 && $0.path.hasSuffix(job.id.uuidString.lowercased()) })
        XCTAssertEqual(Self.sent.filter { $0.path == "/api/intake/parse-jobs" }.count, 1)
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

    func testConfirmUnitMismatchMarksTheMatchingReviewRow() async throws {
        let store = try await connected()
        let category = RemoteID.uuid(.category, 9)
        var excluded = AICandidate(name: "抽纸", qty: "1", unit: "包", subcategoryID: category, expiryDays: nil, needsReview: nil)
        excluded.include = false
        var rice = AICandidate(name: "米", qty: "2", unit: "kg", subcategoryID: category, expiryDays: nil, needsReview: nil)
        rice.temporaryID = "cand_0000000a"
        rice.matchedRestockID = 3
        rice.restockAction = "partial"
        let tea = AICandidate(name: "茶", qty: "1", unit: "包", subcategoryID: category, expiryDays: nil, needsReview: nil)
        store.intake.candidates = [excluded, rice, tea]
        Self.confirmError = #"""
        {"code":"restock_unit_mismatch","params":{"index":0,"temporary_id":"cand_0000000a","field":"restock_action",
         "restock_quantity":500,"restock_unit":"g","purchased_quantity":2,"purchased_unit":"kg"}}
        """#

        let ok = await store.confirmServerIntake(store.intake.candidates.filter(\.include), client: store.server!)
        XCTAssertFalse(ok)
        XCTAssertNil(store.intake.candidates[0].restockUnitMismatch)
        XCTAssertEqual(store.intake.candidates[1].restockUnitMismatch,
                       "清单上是 500g，这次是 2kg，单位不同。请改成和清单相同的单位。")
        XCTAssertNil(store.intake.candidates[2].restockUnitMismatch)
        XCTAssertNil(store.banner)
        store.intake.candidates[1].unit = "g"
        XCTAssertNil(store.intake.candidates[1].restockUnitMismatch)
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

        let parse = try XCTUnwrap(Self.sent.first { $0.path == "/api/intake/parse-jobs" })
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

        let requests = Self.sent.filter { $0.path == "/api/intake/parse-jobs" }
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

        let supplement = try multipartDraft(XCTUnwrap(Self.sent.last { $0.path == "/api/intake/parse-jobs" }))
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

    func testInterruptedPhotoStepPreservesTextDraftAndRetriesOnlyPhotos() async throws {
        let store = try await connected()
        let session = store.intake
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        session.text = "番茄2个"
        session.addPhotos([IntakePhoto(image: image)])
        Self.nextImageError = "job_interrupted"
        Self.imageReply = (200, #"""
        {"operations":[{"op":"update","temporary_id":"cand_0000000a","changes":{"quantity_value":5}}]}
        """#)

        store.startIntakeParse()
        await session.task?.value

        let failure = APIErrorText.text(code: "job_interrupted", status: 500, fallback: "")
        XCTAssertEqual(failure, "服务器重启了，识别中断。")
        XCTAssertEqual(session.state, .failed(failure))
        XCTAssertEqual(session.interruptedStep, .photos)
        XCTAssertEqual(session.progress, 0.5)
        XCTAssertEqual(session.text, "")
        XCTAssertEqual(session.photos.count, 1)
        XCTAssertEqual(session.draft.item("cand_0000000a")?["quantity_value"]?.number, 2)
        XCTAssertEqual(session.candidates.map(\.name), ["番茄", "抽纸"])

        store.startIntakeParse()
        await session.task?.value

        let submissions = Self.sent.filter { $0.path == "/api/intake/parse-jobs" }
        XCTAssertEqual(submissions.count, 3)
        XCTAssertEqual(submissions.filter { $0.contentType.hasPrefix("application/json") }.count, 1)
        for submission in submissions.dropFirst() {
            let draft = try multipartDraft(submission)
            XCTAssertEqual(draft.first?["name"] as? String, "番茄")
        }
        XCTAssertEqual(session.jobs.map(\.stepNumber), [1, 2, 2])
        XCTAssertEqual(Set(session.jobs.map(\.roundID)).count, 1)
        XCTAssertEqual(Set(session.jobs.map(\.id)).count, 3)
        XCTAssertEqual(session.phase, .review)
        XCTAssertEqual(session.candidates.first?.qty, "5")
        XCTAssertNil(session.interruptedStep)
    }

    func testFailedJobUsesExistingErrorMapping() async throws {
        let store = try await connected()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { _ in }
        store.intake.addPhotos([IntakePhoto(image: image)])
        Self.nextImageError = "ai_upstream_error"
        store.startIntakeParse()
        await store.intake.task?.value
        XCTAssertEqual(store.intake.state, .failed(APIErrorText.text(code: "ai_upstream_error", status: 500, fallback: "")))
        XCTAssertNil(store.intake.interruptedStep)
        XCTAssertEqual(store.intake.photos.count, 1)
    }

    func testRemoteCancelledStatusReturnsToInput() async throws {
        let store = try await connected()
        Self.detailStatuses = ["cancelled"]
        store.intake.text = "番茄"
        store.startIntakeParse()
        await store.intake.task?.value
        XCTAssertEqual(store.intake.phase, .input)
        XCTAssertEqual(store.intake.state, .idle)
        XCTAssertEqual(store.intake.text, "番茄")
        XCTAssertTrue(store.intake.candidates.isEmpty)
    }

    func testCancelSendsDeleteForCurrentJobAndStopsRemainingSteps() async throws {
        let store = try await connected()
        let image = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { _ in }
        Self.detailStatuses = Array(repeating: "running", count: 8)
        let session = store.intake
        session.text = "番茄"
        session.addPhotos([IntakePhoto(image: image)])
        store.startIntakeParse()
        let task = try XCTUnwrap(session.task)

        for _ in 0..<200 {
            if session.activeJobID != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let id = try XCTUnwrap(session.activeJobID)
        store.cancelIntakeParse()
        await task.value

        let deletes = Self.sent.filter { $0.method == "DELETE" }
        XCTAssertEqual(deletes.map(\.path), ["/api/ai-jobs/\(id.uuidString.lowercased())"])
        XCTAssertEqual(Self.sent.filter { $0.path == "/api/intake/parse-jobs" }.count, 1)
        XCTAssertEqual(session.phase, .input)
        XCTAssertEqual(session.state, .idle)
        XCTAssertEqual(session.text, "番茄")
        XCTAssertEqual(session.photos.count, 1)
    }

    func testDiscardDuringRecognitionDeletesCurrentJobAndClearsSession() async throws {
        let store = try await connected()
        Self.detailStatuses = Array(repeating: "running", count: 8)
        let session = store.intake
        session.text = "番茄"
        store.startIntakeParse()
        let task = try XCTUnwrap(session.task)

        for _ in 0..<200 {
            if session.activeJobID != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let id = try XCTUnwrap(session.activeJobID)
        store.discardIntake()
        let replacement = store.intake
        XCTAssertFalse(replacement === session)
        XCTAssertFalse(replacement.isUnfinished)

        await task.value
        let deletes = Self.sent.filter { $0.method == "DELETE" }
        XCTAssertEqual(deletes.map(\.path), ["/api/ai-jobs/\(id.uuidString.lowercased())"])
        XCTAssertEqual(Self.sent.last?.path, "/api/ai-jobs")
        XCTAssertTrue(store.intake === replacement)
        XCTAssertFalse(replacement.isUnfinished)
    }

    func testDiscardDuringSubmissionDeletesJobAfterAcceptance() async throws {
        let store = try await connected()
        let submitting = expectation(description: "Submission reached the server")
        let releaseResponse = DispatchSemaphore(value: 0)
        StubProtocol.handler = { request in
            let reply = Self.handler(request)
            if request.url?.path == "/api/intake/parse-jobs" {
                submitting.fulfill()
                // Keep the job ID out of the client until the test discards the session.
                _ = releaseResponse.wait(timeout: .now() + 5)
            }
            return reply
        }

        let session = store.intake
        session.text = "番茄"
        store.startIntakeParse()
        let task = try XCTUnwrap(session.task)
        do {
            defer { releaseResponse.signal() }
            await fulfillment(of: [submitting], timeout: 2)
            XCTAssertNil(session.activeJobID)
            store.discardIntake()
            XCTAssertFalse(store.intake === session)
            XCTAssertFalse(store.intake.isUnfinished)
        }

        await task.value
        let id = try XCTUnwrap(session.jobs.first?.id)
        let deletes = Self.sent.filter { $0.method == "DELETE" }
        XCTAssertEqual(deletes.map(\.path), ["/api/ai-jobs/\(id.uuidString.lowercased())"])
        XCTAssertFalse(Self.sent.contains { $0.query == "wait=25" })
        XCTAssertFalse(store.intake.isUnfinished)
    }

    func testDiscardFromReviewKeepsCompletedJobOnServer() async throws {
        let store = try await connected()
        let session = store.intake
        session.text = "番茄"
        store.startIntakeParse()
        await session.task?.value
        XCTAssertEqual(session.phase, .review)
        let id = try XCTUnwrap(session.jobs.first?.id).uuidString.lowercased()

        let refreshed = expectation(description: "Historical jobs refreshed")
        StubProtocol.handler = { request in
            let reply = Self.handler(request)
            if request.url?.path == "/api/ai-jobs" { refreshed.fulfill() }
            return reply
        }
        store.discardIntake()
        await fulfillment(of: [refreshed], timeout: 2)

        XCTAssertFalse(Self.sent.contains { $0.method == "DELETE" })
        XCTAssertNotNil(Self.results[id])
        XCTAssertFalse(store.intake === session)
        XCTAssertFalse(store.intake.isUnfinished)
    }

    func testJobDetailAcceptsLeadingJSONWhitespace() async throws {
        Self.results[Self.historicalID] = "   " + Self.jobJSON(Self.historicalID, result: Self.textParseReply)
        let detail = try await ServerModeTests.client().intakeJob(XCTUnwrap(UUID(uuidString: Self.historicalID)))
        XCTAssertEqual(detail.summary.status, .succeeded)
        XCTAssertEqual(detail.summary.created_at.timeIntervalSince1970, 1_796_112_000.123456, accuracy: 0.001)
        XCTAssertNotNil(detail.summary.started_at)
        XCTAssertEqual(detail.result?.operations.count, 6)
    }

    func testHistoricalJobsFilterIntakeAndKeepCurrentDraft() async throws {
        Self.history = [
            Self.historicalID: Self.jobJSON(Self.historicalID, result: Self.textParseReply),
            Self.otherKindID: Self.jobJSON(Self.otherKindID, kind: "recipe_parse"),
            Self.runningID: Self.jobJSON(Self.runningID, status: "running"),
        ]
        let store = try await connected()
        let session = store.intake
        session.text = "自己的输入"
        session.draft.apply(try JSONDecoder().decode(API.IntakeParseResponse.self, from: Data(Self.textParseReply.utf8)))
        let items = session.draft.items

        XCTAssertEqual(Set(store.historicalIntakeJobs.map { $0.id.uuidString.lowercased() }),
                       Set([Self.historicalID, Self.runningID]))
        let historical = try XCTUnwrap(store.historicalIntakeJobs.first { $0.status == .succeeded })
        await store.removeHistoricalIntakeJob(historical)
        XCTAssertFalse(store.historicalIntakeJobs.contains { $0.id == historical.id })
        XCTAssertTrue(Self.sent.contains { $0.path == "/api/ai-jobs/\(Self.historicalID)" && $0.method == "DELETE" })
        XCTAssertFalse(Self.sent.contains { $0.path == "/api/ai-jobs/\(Self.historicalID)" && $0.method == "GET" })
        XCTAssertNil(store.sheet)
        XCTAssertEqual(session.phase, .input)
        XCTAssertEqual(session.text, "自己的输入")
        XCTAssertEqual(session.draft.items, items)

        let running = try XCTUnwrap(store.historicalIntakeJobs.first { $0.status == .running })
        await store.removeHistoricalIntakeJob(running)
        XCTAssertEqual(store.historicalIntakeJobs.first?.status, .cancelled)
        XCTAssertTrue(Self.sent.contains { $0.path == "/api/ai-jobs/\(Self.runningID)" && $0.method == "DELETE" })
    }

    private final class DownloadRecorder: IntakeDownloading {
        var started: [(UUID, URLRequest)] = []
        var cancelled: [UUID] = []

        func start(_ request: URLRequest, jobID: UUID) { started.append((jobID, request)) }
        func cancel(jobID: UUID) { cancelled.append(jobID) }
    }

    private final class NoticeRecorder: IntakeNotifying {
        var delivered: [(UUID, String)] = []
        func requestPermissionIfNeeded() {}
        func sendIntakeNotice(_ id: UUID, body: String) { delivered.append((id, body)) }
        func removeIntakeNotice(_ id: UUID) {}
    }

    private func makePersistence() -> IntakePersistence {
        IntakePersistence(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    private func photo() -> IntakePhoto {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image {
            UIColor.red.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        return IntakePhoto(image: image)
    }

    private func savedSession(_ persistence: IntakePersistence, id: UUID,
                              steps: [IntakeParseStep] = [.text], nextIndex: Int = 0,
                              photoPending: Bool = false) throws -> IntakeSession {
        let session = IntakeSession()
        let round = IntakeParseRound(steps: steps, nextIndex: nextIndex)
        session.round = round
        session.jobs = [.init(id: id, roundID: round.id, stepNumber: nextIndex + 1)]
        session.activeJobID = id
        session.state = .running
        session.phase = .parsing
        session.text = "还没识别的文字"
        session.draft.apply(try JSONDecoder().decode(API.IntakeParseResponse.self, from: Data(Self.textParseReply.utf8)))
        var candidate = AICandidate(server: try XCTUnwrap(session.draft.items.first), question: nil, categoryExists: { _ in true })
        candidate.name = "手动修改的番茄"
        candidate.include = false
        session.candidates = [candidate]
        if photoPending { session.addPhotos([photo()]) }
        try session.preparePhotos()
        try persistence.save(session, server: ServerModeTests.client().baseURL)
        return session
    }

    func testSavedIntakeRoundTripsDraftCandidatesAndPreparedPhotos() throws {
        let persistence = makePersistence()
        defer { persistence.clear() }
        let id = UUID()
        let session = try savedSession(persistence, id: id, steps: [.text, .photos], nextIndex: 1, photoPending: true)

        let restored = try XCTUnwrap(persistence.load(server: ServerModeTests.client().baseURL))
        XCTAssertEqual(restored.id, session.id)
        XCTAssertEqual(restored.draft.items, session.draft.items)
        XCTAssertEqual(restored.draft.questions, session.draft.questions)
        XCTAssertEqual(restored.draft.unparsed, session.draft.unparsed)
        XCTAssertEqual(restored.candidates.first?.id, session.candidates.first?.id)
        XCTAssertEqual(restored.candidates.first?.name, "手动修改的番茄")
        XCTAssertEqual(restored.candidates.first?.include, false)
        XCTAssertEqual(restored.candidates.first?.edited, .name)
        XCTAssertEqual(restored.round?.id, session.round?.id)
        XCTAssertEqual(restored.round?.steps, [.text, .photos])
        XCTAssertEqual(restored.round?.nextIndex, 1)
        XCTAssertEqual(restored.activeJobID, id)
        XCTAssertEqual(restored.jobs.first?.stepNumber, 2)
        XCTAssertEqual(restored.text, session.text)
        let image = try XCTUnwrap(restored.photos.first)
        let jpeg = try XCTUnwrap(image.preparedJPEG)
        XCTAssertEqual(image.id, session.photos.first?.id)
        XCTAssertEqual(jpeg, session.photos.first?.preparedJPEG)
        XCTAssertEqual(jpeg.prefix(2), Data([0xff, 0xd8]))
        let files = try FileManager.default.contentsOfDirectory(atPath: persistence.directory.path)
        XCTAssertEqual(Set(files), ["session.json", "\(image.id.uuidString).jpg"])
        let json = try String(contentsOf: persistence.directory.appendingPathComponent("session.json"), encoding: .utf8)
        XCTAssertFalse(json.contains(jpeg.base64EncodedString()))
        XCTAssertFalse(json.contains(ServerModeTests.client().token))
    }

    func testCorruptOrOldIntakeSnapshotIsDiscardedWithItsPhotos() throws {
        let persistence = makePersistence()
        defer { persistence.clear() }
        let path = persistence.directory.appendingPathComponent("session.json")
        let client = ServerModeTests.client()
        for invalid in ["corrupt JSON", "old version"] {
            _ = try savedSession(persistence, id: UUID(), photoPending: true)
            if invalid == "old version" {
                var snapshot = json(try Data(contentsOf: path))
                snapshot["version"] = 0
                try JSONSerialization.data(withJSONObject: snapshot).write(to: path)
            } else {
                try Data(invalid.utf8).write(to: path)
            }
            XCTAssertNil(persistence.load(server: client.baseURL))
            XCTAssertFalse(FileManager.default.fileExists(atPath: persistence.directory.path))
        }
    }

    private func deliver(_ body: String, id: UUID, to store: AppStore, status: Int = 200) throws {
        let client = try XCTUnwrap(store.server)
        let request = try client.intakeResultDownload(id)
        let response = try XCTUnwrap(HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: status,
                                                    httpVersion: nil, headerFields: nil))
        store.receiveIntakeDownload(id, data: Data(body.utf8), response: response, client: client)
    }

    func testBackgroundRunningRedownloadsAndSuccessIsAppliedOnce() async throws {
        let persistence = makePersistence()
        defer { persistence.clear() }
        let id = UUID()
        _ = try savedSession(persistence, id: id)
        let downloads = DownloadRecorder()
        let notices = NoticeRecorder()
        let store = try await connected(persistence: persistence, downloads: downloads, notifier: notices, foreground: false)
        let first = try XCTUnwrap(downloads.started.first?.1)
        XCTAssertTrue(first.url?.path.hasSuffix("/result-download") == true)
        XCTAssertEqual(first.value(forHTTPHeaderField: "Authorization"), "Bearer \(ServerModeTests.client().token)")
        XCTAssertEqual(first.value(forHTTPHeaderField: "Accept-Language"), AppLanguage.current.serverLocale)
        let jobID = id.uuidString.lowercased()
        try deliver("   " + Self.jobJSON(jobID, status: "running"), id: id, to: store)
        XCTAssertEqual(downloads.started.map(\.0), [id, id])
        XCTAssertEqual(store.intake.activeJobID, id)

        let success = Self.jobJSON(jobID, result: Self.textParseReply)
        try deliver(success, id: id, to: store)
        XCTAssertEqual(store.intake.phase, .review)
        XCTAssertNil(store.intake.activeJobID)
        XCTAssertEqual(store.intake.candidates.map(\.name), ["手动修改的番茄", "抽纸"])
        store.intake.candidates[0].name = "新编辑"
        try deliver(success, id: id, to: store)
        XCTAssertEqual(store.intake.candidates.first?.name, "新编辑")
        XCTAssertEqual(notices.delivered.map(\.0), [store.intake.id])
        XCTAssertEqual(persistence.load(server: ServerModeTests.client().baseURL)?.phase, .review)
    }

    func testBackgroundTextResultPersistsBeforePhotosResumeInForeground() async throws {
        let persistence = makePersistence()
        defer { persistence.clear() }
        let id = UUID()
        _ = try savedSession(persistence, id: id, steps: [.text, .photos], photoPending: true)
        let notices = NoticeRecorder()
        let store = try await connected(persistence: persistence, downloads: DownloadRecorder(), notifier: notices, foreground: false)
        try deliver(Self.jobJSON(id.uuidString.lowercased(), result: Self.textParseReply), id: id, to: store)
        XCTAssertFalse(Self.sent.contains { $0.method == "POST" })
        XCTAssertNil(store.intake.activeJobID)
        XCTAssertEqual(notices.delivered.first?.1, L("打开 App 继续识别剩余内容。"))
        let saved = try XCTUnwrap(persistence.load(server: ServerModeTests.client().baseURL))
        XCTAssertEqual(saved.round?.nextIndex, 1)
        XCTAssertEqual(saved.draft.items.first?["name"]?.string, "手动修改的番茄")
        XCTAssertEqual(saved.photos.count, 1)
        XCTAssertEqual(saved.text, "")

        store.updateIntakeForeground(true)
        await store.intake.task?.value
        let posted = Self.sent.filter { $0.path == "/api/intake/parse-jobs" }
        XCTAssertEqual(posted.count, 1)
        XCTAssertEqual(try multipartDraft(XCTUnwrap(posted.first)).first?["name"] as? String, "手动修改的番茄")
        XCTAssertEqual(store.intake.phase, .review)
    }

    func testStartupAppliesAlreadyCompletedJobWithoutPollingOrResubmitting() async throws {
        let persistence = makePersistence()
        defer { persistence.clear() }
        let id = UUID()
        _ = try savedSession(persistence, id: id)
        let path = id.uuidString.lowercased()
        Self.results[path] = Self.jobJSON(path, result: Self.textParseReply)
        let store = try await connected(persistence: persistence)
        await store.intake.task?.value
        XCTAssertEqual(store.intake.phase, .review)
        let checks = Self.sent.filter { $0.path == "/api/ai-jobs/\(path)" }
        XCTAssertEqual(checks.count, 1)
        XCTAssertNil(checks.first?.query)
        XCTAssertFalse(Self.sent.contains { $0.path == "/api/intake/parse-jobs" })
    }

    func testStartupLongPollsWhenRecoveredJobIsStillRunning() async throws {
        let persistence = makePersistence()
        defer { persistence.clear() }
        let id = UUID()
        _ = try savedSession(persistence, id: id)
        let path = id.uuidString.lowercased()
        Self.detailStatuses = ["running"]
        Self.results[path] = Self.jobJSON(path, result: Self.textParseReply)
        let store = try await connected(persistence: persistence)
        await store.intake.task?.value
        let checks = Self.sent.filter { $0.path == "/api/ai-jobs/\(path)" }
        XCTAssertEqual(checks.count, 2)
        XCTAssertNil(checks.first?.query)
        XCTAssertEqual(checks.last?.query, "wait=25")
        XCTAssertEqual(store.intake.phase, .review)
    }

    func testStartupExpiredJobPreservesDraftAndUnrecognizedInputs() async throws {
        let persistence = makePersistence()
        defer { persistence.clear() }
        let previous = try savedSession(persistence, id: UUID(), steps: [.text, .photos], photoPending: true)
        let store = try await connected(persistence: persistence)
        await store.intake.task?.value
        let s = store.intake
        XCTAssertEqual(s.state, .failed(L("识别结果已过期，请重新识别")))
        XCTAssertEqual(s.interruptedStep, .text)
        XCTAssertNil(s.activeJobID)
        XCTAssertEqual(s.draft.items, previous.draft.items)
        XCTAssertEqual(s.candidates.first?.name, previous.candidates.first?.name)
        XCTAssertEqual(s.text, previous.text)
        XCTAssertEqual(s.photos.first?.preparedJPEG, previous.photos.first?.preparedJPEG)
    }

    func testDiscardWhileBackgroundWaitsClearsFilesAndCancelsJobAndDownload() async throws {
        let persistence = makePersistence()
        defer { persistence.clear() }
        let id = UUID()
        _ = try savedSession(persistence, id: id, photoPending: true)
        let downloads = DownloadRecorder()
        let store = try await connected(persistence: persistence, downloads: downloads, foreground: false)
        let old = store.intake
        XCTAssertEqual(downloads.started.map(\.0), [id])

        store.discardIntake()
        await old.task?.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: persistence.directory.path))
        XCTAssertTrue(downloads.cancelled.contains(id))
        XCTAssertTrue(Self.sent.contains { $0.method == "DELETE" && $0.path == "/api/ai-jobs/\(id.uuidString.lowercased())" })
        XCTAssertFalse(store.intake.isUnfinished)
    }

    func testConfirmIntakeDeletesSnapshotAndPhotos() async throws {
        let persistence = makePersistence()
        defer { persistence.clear() }
        let store = try await connected(persistence: persistence)
        let session = store.intake
        session.state = .done
        session.phase = .review
        session.addPhotos([photo()])
        store.persistIntake()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: persistence.directory.path).count, 2)
        var candidate = AICandidate(name: "番茄", qty: "2", unit: "个", subcategoryID: RemoteID.uuid(.category, 9),
                                    expiryDays: nil, needsReview: nil)
        candidate.merge = false
        let confirmed = await store.confirmServerIntake([candidate], client: try XCTUnwrap(store.server))
        XCTAssertTrue(confirmed)
        store.persistIntake()
        XCTAssertFalse(FileManager.default.fileExists(atPath: persistence.directory.path))
    }

    func testSharedNotificationDelegateRoutesIntakeAndCookTimersIndependently() {
        let notifier = AppStore.systemTimerNotifier
        let originalCook = notifier.onOpen
        let originalIntake = notifier.onOpenIntake
        defer {
            notifier.onOpen = originalCook
            notifier.onOpenIntake = originalIntake
        }
        let id = UUID()
        var openedIntake: [UUID] = []
        var openedCook: [String] = []
        notifier.onOpen = { openedCook.append($0) }
        notifier.onOpenIntake = { openedIntake.append($0) }
        notifier.openNotification(identifier: "ai-intake-\(id.uuidString)", userInfo: ["sessionKey": "unrelated"])
        notifier.openNotification(identifier: "cook-timer-\(UUID().uuidString)", userInfo: ["sessionKey": "dinner"])
        XCTAssertEqual(openedIntake, [id])
        XCTAssertEqual(openedCook, ["dinner"])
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
