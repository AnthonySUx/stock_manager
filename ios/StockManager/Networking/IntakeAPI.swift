import Foundation

// AI 入库和语音转文字。
// 候选项按原样 JSON 保存（[String: JSONValue]），这样多批照片时可以把草稿原样送回去，
// 不会因为 App 没建模的字段（小票原文、店名、印刷日期等）丢信息。
// 这几个接口的字段名都按后端原样写（snake_case），编解码不用自动转换：
// 自动转换会连字典的键一起改。

extension API {

    typealias IntakeCandidateJSON = [String: JSONValue]

    struct IntakeContext: Encodable {
        var locale: String? = AppLanguage.current.serverLocale
        var timezone: String?
        var purchase_date: String?
    }

    struct IntakeDraft: Encodable { var items: [IntakeCandidateJSON] }

    struct IntakeTextRequest: Encodable {
        struct Input: Encodable { var type = "text"; let text: String }
        let input: Input
        let draft: IntakeDraft
        let context: IntakeContext
    }

    struct IntakeDraftPayload: Encodable {
        let draft: IntakeDraft
        let context: IntakeContext
    }

    enum IntakeOperation: Decodable {
        case add(IntakeCandidateJSON)
        case update(id: String, changes: [String: JSONValue])
        case delete(id: String)
        case clarify(ids: [String], question: String)
        case unknown

        private enum Keys: String, CodingKey { case op, candidate, temporary_id, changes, temporary_ids, question }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            switch try c.decode(String.self, forKey: .op) {
            case "add": self = .add(try c.decode(IntakeCandidateJSON.self, forKey: .candidate))
            case "update": self = .update(id: try c.decode(String.self, forKey: .temporary_id),
                                          changes: try c.decode([String: JSONValue].self, forKey: .changes))
            case "delete": self = .delete(id: try c.decode(String.self, forKey: .temporary_id))
            case "clarify": self = .clarify(ids: try c.decode([String].self, forKey: .temporary_ids),
                                            question: try c.decode(String.self, forKey: .question))
            default: self = .unknown
            }
        }
    }

    struct IntakeParseResponse: Decodable {
        let operations: [IntakeOperation]
        var unparsed_fragments: [String] = []
        var warnings: [JSONValue] = []

        private enum Keys: String, CodingKey { case operations, unparsed_fragments, warnings }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            operations = try c.decode([IntakeOperation].self, forKey: .operations)
            unparsed_fragments = try c.decodeIfPresent([String].self, forKey: .unparsed_fragments) ?? []
            warnings = try c.decodeIfPresent([JSONValue].self, forKey: .warnings) ?? []
        }
    }

    enum JobStatus: String, Decodable {
        case queued, running, succeeded, failed, cancelled

        var isActive: Bool { self == .queued || self == .running }
    }

    struct JobAccepted: Decodable {
        let job_id: UUID
        let status: JobStatus
    }

    struct JobSummary: Decodable, Identifiable {
        let job_id: UUID
        let kind: String
        let status: JobStatus
        let member_id: Int?
        let error_code: String?
        let created_at: Date
        let started_at: Date?
        let finished_at: Date?
        let expires_at: Date?

        var id: UUID { job_id }
    }

    struct JobDetail: Decodable {
        let summary: JobSummary
        let result: IntakeParseResponse?

        private enum Keys: String, CodingKey { case result }

        init(from decoder: Decoder) throws {
            summary = try JobSummary(from: decoder)
            let fields = try decoder.container(keyedBy: Keys.self)
            result = try fields.decodeIfPresent(IntakeParseResponse.self, forKey: .result)
        }
    }

    struct IntakeConfirmDefaults: Encodable {
        var owner_member_id: Int?
        var location: String?
    }

    struct IntakeConfirmItem: Encodable, Equatable {
        let temporary_id: String
        var name: String?
        var category_id: Int?
        var quantity_value: Double?
        var quantity_unit: String?
        var purchase_date: String?
        var unopened_expiration_date: String?
        var owner_member_id: Int?
        var location: String?
        var notes: String?
        var raw_name: String?
        var store_name: String?
        var specificity: String?
        var matched_restock_id: Int?
        var restock_action: String?
    }

    struct IntakeConfirmRequest: Encodable {
        let defaults: IntakeConfirmDefaults
        let items: [IntakeConfirmItem]
    }

    struct IntakeRestockUnitMismatch: Error, Decodable {
        let index: Int
        let temporary_id: String
        let restock_quantity: Double
        let restock_unit: String
        let purchased_quantity: Double
        let purchased_unit: String

        var reviewMessage: String {
            func amount(_ quantity: Double, _ unit: String) -> String {
                let number = quantity.formatted(.number.locale(AppLanguage.current.resolved.locale)
                    .grouping(.never).precision(.fractionLength(0...3)))
                return qtyText(number, unit, value: quantity)
            }
            let listed = amount(restock_quantity, restock_unit)
            let purchased = amount(purchased_quantity, purchased_unit)
            return L("清单上是 \(listed)，这次是 \(purchased)，单位不同。请改成和清单相同的单位。")
        }
    }

    struct IntakeConfirmResponse: Decodable {
        struct Created: Decodable { let temporary_id: String; let item_id: Int }
        let created: [Created]
        var restock_done: [Int] = []
        var restock_partial: [Int] = []
    }

    struct Transcription: Decodable {
        let transcript: String
        let duration_ms: Int
    }
}

extension APIClient {

    /// AI 识别比普通请求慢得多（看图 30–60 秒），超时放宽
    static let aiTimeout: TimeInterval = 120

    func parseIntake(text: String, draft: [API.IntakeCandidateJSON], context: API.IntakeContext) async throws -> API.IntakeParseResponse {
        try await sendIntakeText("intake/parse", text: text, draft: draft, context: context)
    }

    func parseIntake(images: [Data], draft: [API.IntakeCandidateJSON], context: API.IntakeContext) async throws -> API.IntakeParseResponse {
        try await sendIntakeImages("intake/parse", images: images, draft: draft, context: context)
    }

    func submitIntakeJob(text: String, draft: [API.IntakeCandidateJSON], context: API.IntakeContext) async throws -> API.JobAccepted {
        try await sendIntakeText("intake/parse-jobs", text: text, draft: draft, context: context)
    }

    func submitIntakeJob(images: [Data], draft: [API.IntakeCandidateJSON], context: API.IntakeContext) async throws -> API.JobAccepted {
        try await sendIntakeImages("intake/parse-jobs", images: images, draft: draft, context: context)
    }

    func intakeJob(_ id: UUID, wait: Int = 0) async throws -> API.JobDetail {
        let path = "ai-jobs/\(id.uuidString.lowercased())"
        let query = wait > 0 ? [URLQueryItem(name: "wait", value: String(wait))] : []
        let r = try makeRequest(path, method: "GET", query: query, authenticated: true,
                                body: nil, accept: "application/json", timeout: wait > 0 ? 40 : 15)
        return try await plainJSON(r, path: path)
    }

    func intakeResultDownload(_ id: UUID) throws -> URLRequest {
        try makeRequest("ai-jobs/\(id.uuidString.lowercased())/result-download", method: "GET", query: [],
                        authenticated: true, body: nil, accept: "application/json", timeout: 660)
    }

    func decodeIntakeResult(_ data: Data, response: URLResponse) throws -> API.JobDetail {
        try decodeIntakeJSON(data, response: response, method: "GET", path: "ai-jobs/result-download")
    }

    func listAIJobs() async throws -> [API.JobSummary] {
        let path = "ai-jobs"
        let r = try makeRequest(path, method: "GET", query: [], authenticated: true,
                                body: nil, accept: "application/json", timeout: 15)
        return try await plainJSON(r, path: path)
    }

    func deleteAIJob(_ id: UUID) async throws {
        let path = "ai-jobs/\(id.uuidString.lowercased())"
        let r = try makeRequest(path, method: "DELETE", query: [], authenticated: true,
                                body: nil, accept: "application/json", timeout: 15)
        let (data, response) = try await perform(r)
        try check(response, data: data, method: "DELETE", path: path)
    }

    private func sendIntakeText<R: Decodable>(_ path: String, text: String, draft: [API.IntakeCandidateJSON],
                                              context: API.IntakeContext) async throws -> R {
        let body = try JSONEncoder().encode(API.IntakeTextRequest(input: .init(text: text), draft: .init(items: draft), context: context))
        let r = try makeRequest(path, method: "POST", query: [], authenticated: true, body: body,
                                accept: "application/json", timeout: Self.aiTimeout)
        return try await plainJSON(r, path: path)
    }

    /// Each request contains up to eight JPEGs and the current draft.
    private func sendIntakeImages<R: Decodable>(_ path: String, images: [Data], draft: [API.IntakeCandidateJSON],
                                                context: API.IntakeContext) async throws -> R {
        var form = MultipartForm()
        form.addField("payload", value: try JSONEncoder().encode(API.IntakeDraftPayload(draft: .init(items: draft), context: context)),
                      contentType: "application/json")
        for (i, jpeg) in images.enumerated() { form.addFile("images", filename: "photo-\(i + 1).jpg", contentType: "image/jpeg", data: jpeg) }
        let r = try multipartRequest(path, form: form, timeout: Self.aiTimeout)
        return try await plainJSON(r, path: path)
    }

    func confirmIntake(_ body: API.IntakeConfirmRequest) async throws -> API.IntakeConfirmResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let path = "intake/confirm"
        let request = try makeRequest(path, method: "POST", query: [], authenticated: true,
                                      body: try encoder.encode(body), accept: "application/json", timeout: 30)
        let (data, response) = try await perform(request)
        do {
            return try decodeIntakeJSON(data, response: response, method: "POST", path: path)
        } catch let error as APIError {
            guard case .server(422, "restock_unit_mismatch", _) = error,
                  let failure = try? JSONDecoder().decode(IntakeRestockFailure.self, from: data) else { throw error }
            throw failure.params
        }
    }

    /// 16 kHz 单声道 WAV（VoiceRecorder），feature 让后端选对提示词
    func transcribe(wav: Data, feature: String) async throws -> API.Transcription {
        var form = MultipartForm()
        form.addFile("audio", filename: "recording.wav", contentType: "audio/wav", data: wav)
        form.addField("feature", value: Data(feature.utf8))
        let r = try multipartRequest("speech/transcribe", form: form, timeout: 60)
        return try await plainJSON(r, path: "speech/transcribe")
    }

    // MARK: Plumbing

    func multipartRequest(_ path: String, form: MultipartForm, timeout: TimeInterval) throws -> URLRequest {
        var r = try makeRequest(path, method: "POST", query: [], authenticated: true, body: nil, accept: "application/json", timeout: timeout)
        r.setValue("multipart/form-data; boundary=\(form.boundary)", forHTTPHeaderField: "Content-Type")
        r.httpBody = form.finish()
        return r
    }

    private struct IntakeRestockFailure: Decodable {
        let params: API.IntakeRestockUnitMismatch
    }

    private func plainJSON<R: Decodable>(_ request: URLRequest, path: String) async throws -> R {
        let (data, response) = try await perform(request)
        return try decodeIntakeJSON(data, response: response, method: request.httpMethod ?? "POST", path: path)
    }

    private func decodeIntakeJSON<R: Decodable>(_ data: Data, response: URLResponse,
                                                method: String, path: String) throws -> R {
        try check(response, data: data, method: method, path: path)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer()
            guard let date = APIDate.timestamp(try value.decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: value, debugDescription: "Invalid API timestamp")
            }
            return date
        }
        do { return try decoder.decode(R.self, from: data) }
        catch { throw APIError.decoding("\(path)：\(error.localizedDescription)") }
    }
}

/// multipart/form-data 拼装
struct MultipartForm {
    let boundary = "Boundary-" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    private var body = Data()

    mutating func addField(_ name: String, value: Data, contentType: String? = nil) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n".utf8))
        if let contentType { body.append(Data("Content-Type: \(contentType)\r\n".utf8)) }
        body.append(Data("\r\n".utf8))
        body.append(value)
        body.append(Data("\r\n".utf8))
    }

    mutating func addFile(_ name: String, filename: String, contentType: String, data: Data) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: \(contentType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n".utf8))
    }

    func finish() -> Data { body + Data("--\(boundary)--\r\n".utf8) }
}
