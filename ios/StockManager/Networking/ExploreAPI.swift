import Foundation

// AI 探索：POST /api/recipes/explore/stream（server-sent events，一条灵感一条事件）
// 和 POST /api/recipes/explore/expand（把一条灵感展开成菜谱草稿，不保存）。
// 灵感按后端原样 JSON 保存，展开时原样送回去。

extension API {

    typealias ExploreIdeaJSON = [String: JSONValue]

    struct ExploreRequest: Encodable {
        struct Structured: Encodable {
            var inventory_item_ids: [Int] = []
            var flavors: [String] = []
            var prioritize_expiring = true
            var allow_missing_ingredients = true
        }
        let mode: String
        var structured: Structured?
        var natural_language: String?
        var locale = AppLanguage.current.serverLocale
    }

    enum ExploreEvent: Equatable {
        case idea(ExploreIdeaJSON)
        case done
        case error(code: String)
    }
}

extension APIClient {

    /// 逐条收灵感。连接前就能发现的问题（AI 没开、请求不对）照普通错误抛；
    /// 生成途中失败是一条 error 事件。
    func exploreStream(_ body: API.ExploreRequest) -> AsyncThrowingStream<API.ExploreEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var r = try makeRequest("recipes/explore/stream", method: "POST", query: [], authenticated: true,
                                            body: try JSONEncoder().encode(body), accept: "text/event-stream", timeout: Self.aiTimeout)
                    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    let (bytes, response) = try await streamBytes(r)
                    if let http = response as? HTTPURLResponse, !(200..<300 ~= http.statusCode) {
                        var data = Data()
                        for try await b in bytes { data.append(b) }
                        try check(response, data: data, method: "POST", path: "recipes/explore/stream")
                    }
                    var event = "message"
                    for try await line in bytes.lines {
                        if line.hasPrefix(":") { continue }                       // 心跳
                        if line.hasPrefix("event:") { event = line.dropFirst(6).trimmingCharacters(in: .whitespaces); continue }
                        guard line.hasPrefix("data:") else { continue }
                        let data = Data(line.dropFirst(5).trimmingCharacters(in: .whitespaces).utf8)
                        switch event {
                        case "idea":
                            if let idea = try? JSONDecoder().decode(API.ExploreIdeaJSON.self, from: data) { continuation.yield(.idea(idea)) }
                        case "done":
                            continuation.yield(.done)
                        case "error":
                            let code = (try? JSONDecoder().decode([String: String].self, from: data))?["code"] ?? "ai_upstream_error"
                            continuation.yield(.error(code: code))
                        default:
                            break
                        }
                        event = "message"
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func expandIdea(_ idea: API.ExploreIdeaJSON) async throws -> API.ExpandResponse {
        struct Body: Encodable { let idea: API.ExploreIdeaJSON; var locale = AppLanguage.current.serverLocale }
        let r = try makeRequest("recipes/explore/expand", method: "POST", query: [], authenticated: true,
                                body: try JSONEncoder().encode(Body(idea: idea)), accept: "application/json", timeout: Self.aiTimeout)
        let (data, response) = try await perform(r)
        try check(response, data: data, method: "POST", path: "recipes/explore/expand")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(API.ExpandResponse.self, from: data) }
        catch { throw APIError.decoding("recipes/explore/expand：\(error.localizedDescription)") }
    }

    private func streamBytes(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        do { return try await session.bytes(for: request) }
        catch let e as URLError where e.code == .cancelled { throw CancellationError() }
        catch let e as URLError where [.notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .timedOut, .networkConnectionLost].contains(e.code) {
            throw APIError.offline
        }
    }
}
