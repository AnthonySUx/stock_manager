import os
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

    private var host = ""

    override func setUp() {
        super.setUp()
        host = "\(UUID().uuidString.lowercased()).stub.local"
    }

    private func client() -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ClientStubProtocol.self]
        return APIClient(baseURL: URL(string: "http://\(host)/api")!, token: "t0ken", session: URLSession(configuration: config))
    }

    override func tearDown() {
        ClientStubProtocol.stubs.withLock { $0[host] = nil }
        super.tearDown()
    }

    private func stub(headers: [String: String] = [:], handler: @escaping (URLRequest) -> (Int, String)) {
        ClientStubProtocol.stubs.withLock { $0[host] = (headers, handler) }
    }

    func testHealthIsSentWithoutTokenAndSettingsWithToken() async throws {
        var seen: [String: String?] = [:]
        stub { req in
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
        stub { _ in (401, #"{"code":"unauthorized","params":{},"detail":"Missing or invalid API token"}"#) }
        do { _ = try await client().settings(); XCTFail("expected 401") }
        catch { XCTAssertEqual(error as? APIError, .sessionInvalid, "a 401 on a request with a session token") }

        stub { _ in (404, #"{"code":"recipe_not_found","params":{},"detail":"Recipe not found"}"#) }
        do { _ = try await client().recipe(1); XCTFail("expected 404") }
        catch { XCTAssertEqual(error as? APIError, .server(status: 404, code: "recipe_not_found", message: "Recipe not found")) }
    }

    @MainActor
    func testIngredientLexiconRevalidatesAndSelectsTheNewerVersion() async throws {
        let network = client()
        let cache = network.ingredientLexiconCacheURL()
        defer { try? FileManager.default.removeItem(at: cache) }
        let bundled = IngredientLexicon.bundled.version

        stubIngredientLexicon(version: bundled + 1)
        let refreshed = try await network.refreshedIngredientLexicon()
        XCTAssertEqual(refreshed.version, bundled + 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.path))

        stub { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "W/\"new\"")
            return (304, "")
        }
        let revalidated = try await network.refreshedIngredientLexicon()
        XCTAssertEqual(revalidated.version, bundled + 1)

        stubIngredientLexicon(version: bundled - 1)
        let older = try await network.refreshedIngredientLexicon()
        XCTAssertEqual(older.version, bundled)
    }

    @MainActor
    func testConnectUsesNewerCachedLexiconWhenLexiconRequestFails() async throws {
        let network = client()
        defer { try? FileManager.default.removeItem(at: network.ingredientLexiconCacheURL()) }
        let version = IngredientLexicon.bundled.version + 1
        stubIngredientLexicon(version: version)
        _ = try await network.refreshedIngredientLexicon()

        stub { request in
            if request.url?.path == "/api/ingredients/lexicon" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "W/\"new\"")
                return (503, "")
            }
            return ServerModeTests.household(request)
        }
        let store = AppStore()
        try await store.connectServer(network)
        XCTAssertEqual(store.serverIngredientLexicon?.version, version)
        XCTAssertEqual(store.ingredientMatcher.lexicon.version, version)

        // A failed household connection still clears the server session.
        stub { _ in (503, "") }
        do {
            try await store.connectServer(network)
            XCTFail("Expected household connection to fail")
        } catch {
            XCTAssertNil(store.serverIngredientLexicon)
            XCTAssertFalse(store.isServerMode)
        }
    }

    func testCachedIngredientLexiconIgnoresOlderAndEqualVersions() async throws {
        let network = client()
        defer { try? FileManager.default.removeItem(at: network.ingredientLexiconCacheURL()) }
        let bundled = IngredientLexicon.bundled.version
        for version in [bundled - 1, bundled] {
            stubIngredientLexicon(version: version)
            _ = try await network.refreshedIngredientLexicon()
            stub { _ in
                XCTFail("Reading the lexicon cache must be local")
                return (503, "")
            }
            XCTAssertNil(network.cachedIngredientLexicon())
        }
    }

    func testCachedIngredientLexiconIgnoresCorruptData() throws {
        let network = client()
        let cache = network.ingredientLexiconCacheURL()
        defer { try? FileManager.default.removeItem(at: cache) }
        try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        let invalidLexicon = try JSONEncoder().encode(["data": Data("not a lexicon".utf8)])
        for contents in [Data("not JSON".utf8), invalidLexicon] {
            try contents.write(to: cache)
            XCTAssertNil(network.cachedIngredientLexicon())
        }
    }

    @MainActor
    func testFailedIngredientLexiconRefreshPreservesRecommendations() async throws {
        let network = client()
        defer { try? FileManager.default.removeItem(at: network.ingredientLexiconCacheURL()) }
        stubIngredientLexicon(version: IngredientLexicon.bundled.version + 1)
        let refreshed = try await network.refreshedIngredientLexicon()
        let store = AppStore()
        store.server = network
        store.serverIngredientLexicon = refreshed
        let revision = store.recommendationRevision

        stub { _ in (503, "") }
        await store.refreshIngredientLexicon()
        XCTAssertTrue(store.serverIngredientLexicon === refreshed)
        XCTAssertEqual(store.recommendationRevision, revision)
    }

    private func stubIngredientLexicon(version: Int) {
        stub(headers: ["ETag": "W/\"new\""]) { request in
            XCTAssertEqual(request.url?.path, "/api/ingredients/lexicon")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer t0ken")
            let document = """
            {"version":\(version),"concepts":[{"id":"one","names":{"zh-CN":{"name":"一","aliases":[]}}}],"substitutes":[],"form_fit":[]}
            """
            return (200, document)
        }
    }

    func testPhotoPathsResolveAgainstTheHost() async throws {
        var path = ""
        var query: String?
        stub { req in
            path = req.url!.path
            query = req.url!.query
            return (500, "")
        }
        _ = try? await client().image(path: "/api/photos/3/image?size=thumb")
        XCTAssertEqual(path, "/api/photos/3/image")
        XCTAssertEqual(query, "size=thumb")
    }
}

/// 每次测试独占一个主机。晚到的请求只查自己的桩，不能进入其他测试的断言。
private final class ClientStubProtocol: StubProtocol {
    typealias Stub = (headers: [String: String], handler: (URLRequest) -> (Int, String))
    static let stubs = OSAllocatedUnfairLock(initialState: [String: Stub]())

    override func startLoading() {
        guard let host = request.url?.host?.lowercased(),
              let stub = Self.stubs.withLock({ $0[host] }) else {
            finish(503, "")
            return
        }
        let (status, body) = stub.handler(request)
        finish(status, body, headers: stub.headers)
    }
}

/// 最小的请求打桩：handler 返回 (状态码, 响应体)
class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, String))?
    /// 设了就直接以这个错误失败（模拟取消、断网）
    nonisolated(unsafe) static var failure: URLError?
    nonisolated(unsafe) static var requestFailure: ((URLRequest) -> URLError?)?
    /// 设了就用它回二进制内容（图片）
    nonisolated(unsafe) static var dataHandler: ((URLRequest) -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    nonisolated(unsafe) static var deferResponse: ((URLRequest, @escaping () -> Void) -> Bool)?

    override func startLoading() {
        if let failure = Self.failure ?? Self.requestFailure?(request) {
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
        if Self.deferResponse?(request, { self.finish(status, body) }) == true { return }
        finish(status, body)
    }

    fileprivate func finish(_ status: Int, _ body: String, headers: [String: String] = [:]) {
        var headers = headers
        headers["Content-Type"] = "application/json"
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
