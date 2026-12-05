import XCTest
@testable import StockManager

/// 客户端的地址处理和错误映射。请求用 URLProtocol 打桩，不连真实服务器。
final class APIClientTests: XCTestCase {

    func testNormalizedURL() {
        XCTAssertEqual(APIClient.normalizedURL("192.168.1.5:8000")?.absoluteString, "http://192.168.1.5:8000/api")
        XCTAssertEqual(APIClient.normalizedURL(" http://host:8000/ ")?.absoluteString, "http://host:8000/api")
        XCTAssertEqual(APIClient.normalizedURL("https://host/api")?.absoluteString, "https://host/api")
        XCTAssertNil(APIClient.normalizedURL(""))
        XCTAssertNil(APIClient.normalizedURL("ftp://host"))
    }

    private func client() -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return APIClient(baseURL: URL(string: "http://stub.local/api")!, token: "t0ken", session: URLSession(configuration: config))
    }

    override func tearDown() {
        StubProtocol.handler = nil
        super.tearDown()
    }

    func testHealthIsSentWithoutTokenAndSettingsWithToken() async throws {
        var seen: [String: String?] = [:]
        StubProtocol.handler = { req in
            seen[req.url!.path] = req.value(forHTTPHeaderField: "Authorization")
            let body = req.url!.path.hasSuffix("health")
                ? #"{"status":"ok","version":"0.9.0"}"#
                : #"{"expiration_reminder_days":"2","default_locale":null,"default_timezone":null,"kitchen_equipment":[],"kitchen_equipment_configured":false}"#
            return (200, body)
        }
        let c = client()
        let health = try await c.health()
        XCTAssertEqual(health.version, "0.9.0")
        _ = try await c.settings()
        XCTAssertEqual(seen["/api/health"] ?? "missing", nil)
        XCTAssertEqual(seen["/api/settings"] ?? nil, "Bearer t0ken")
    }

    func testUnauthorizedAndServerErrors() async {
        StubProtocol.handler = { _ in (401, #"{"code":"unauthorized","params":{},"detail":"Missing or invalid API token"}"#) }
        do { _ = try await client().settings(); XCTFail("expected 401") }
        catch { XCTAssertEqual(error as? APIError, .unauthorized) }

        StubProtocol.handler = { _ in (404, #"{"code":"recipe_not_found","params":{},"detail":"Recipe not found"}"#) }
        do { _ = try await client().recipe(1); XCTFail("expected 404") }
        catch { XCTAssertEqual(error as? APIError, .server(status: 404, code: "recipe_not_found", message: "Recipe not found")) }
    }

    @MainActor
    func testIngredientLexiconRevalidatesAndSelectsTheNewerVersion() async throws {
        let network = client()
        let store = AppStore()
        store.server = network
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cache = directory.appendingPathComponent("lexicon.json")
        defer {
            StubProtocol.responseHeaders = [:]
            try? FileManager.default.removeItem(at: directory)
        }
        let bundled = IngredientLexicon.bundled.version

        func response(version: Int, etag: String) {
            StubProtocol.responseHeaders = ["ETag": etag]
            StubProtocol.handler = { request in
                XCTAssertEqual(request.url?.path, "/api/ingredients/lexicon")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer t0ken")
                let document = """
                {"version":\(version),"concepts":[{"id":"one","names":{"zh-CN":{"name":"一","aliases":[]}}}],"substitutes":[],"form_fit":[]}
                """
                return (200, document)
            }
        }

        response(version: bundled + 1, etag: "W/\"new\"")
        let refreshed = try await network.refreshedIngredientLexicon(cacheURL: cache)
        XCTAssertEqual(refreshed.version, bundled + 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.path))

        StubProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "W/\"new\"")
            return (304, "")
        }
        let revalidated = try await network.refreshedIngredientLexicon(cacheURL: cache)
        XCTAssertEqual(revalidated.version, bundled + 1)

        response(version: bundled - 1, etag: "W/\"old\"")
        let older = try await network.refreshedIngredientLexicon(cacheURL: cache)
        XCTAssertEqual(older.version, bundled)

        store.serverIngredientLexicon = refreshed
        StubProtocol.handler = { _ in (503, "") }
        await store.refreshIngredientLexicon()
        XCTAssertEqual(store.ingredientMatcher.lexicon.version, bundled)
    }

    func testPhotoPathsResolveAgainstTheHost() async throws {
        var path = ""
        var query: String?
        StubProtocol.handler = { req in
            path = req.url!.path
            query = req.url!.query
            return (500, "")
        }
        _ = try? await client().image(path: "/api/photos/3/image?size=thumb")
        XCTAssertEqual(path, "/api/photos/3/image")
        XCTAssertEqual(query, "size=thumb")
    }
}

/// 最小的请求打桩：handler 返回 (状态码, 响应体)
final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, String))?
    /// 设了就直接以这个错误失败（模拟取消、断网）
    nonisolated(unsafe) static var failure: URLError?
    /// 设了就用它回二进制内容（图片）
    nonisolated(unsafe) static var dataHandler: ((URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var responseHeaders: [String: String] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let failure = Self.failure {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        if let dataHandler = Self.dataHandler {
            let (status, data) = dataHandler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "image/png"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        guard let handler = Self.handler else { return }
        let (status, body) = handler(request)
        var headers = Self.responseHeaders
        headers["Content-Type"] = "application/json"
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
