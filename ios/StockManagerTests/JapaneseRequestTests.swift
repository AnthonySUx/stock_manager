import XCTest
@testable import StockManager

/// 选日语后，请求头 Accept-Language 和 AI 请求里的 locale 都是 ja（#212）
@MainActor
final class JapaneseRequestTests: XCTestCase {
    nonisolated(unsafe) private static var requests: [(String, String?, Data)] = []

    func testJapaneseRequestsUseHeaderAndExplicitLocale() async throws {
        AppLanguage.testOverride = .japanese
        defer {
            AppLanguage.testOverride = nil
            StubProtocol.handler = nil
            Self.requests = []
        }
        XCTAssertEqual(AppLanguage.current.serverLocale, "ja")

        let client = ServerModeTests.client()
        StubProtocol.handler = { request in
            let path = request.url!.path
            Self.requests.append((path, request.value(forHTTPHeaderField: "Accept-Language"), Self.body(request)))
            switch path {
            case "/api/health": return (200, #"{"status":"ok","version":"0.9.0"}"#)
            case "/api/recipes/explore/stream":
                return (200, "event: idea\ndata: {\"title\":\"卵スープ\"}\n\nevent: done\ndata: {}\n\n")
            case "/api/recipes/explore/expand": return (200, ExploreServerTests.expandReply)
            case "/api/intake/parse":
                return (200, #"{"operations":[],"unparsed_fragments":[],"locale":"ja","warnings":[]}"#)
            default: return (404, "")
            }
        }

        _ = try await client.health()
        var ideas: [API.ExploreIdeaJSON] = []
        for try await event in client.exploreStream(.init(mode: "natural_language", natural_language: "卵のスープ")) {
            if case .idea(let idea) = event { ideas.append(idea) }
        }
        XCTAssertEqual(ideas.first?["title"]?.string, "卵スープ")
        _ = try await client.expandIdea(try XCTUnwrap(ideas.first))
        _ = try await client.parseIntake(text: "卵を2個", draft: [], context: .init())
        _ = try await client.parseIntake(images: [Data([255, 216, 255, 217])], draft: [], context: .init())

        XCTAssertEqual(Self.requests.count, 5)
        for (path, language, data) in Self.requests {
            XCTAssertEqual(language, "ja", path)
            if path.hasSuffix("/health") { continue }
            let body = String(decoding: data, as: UTF8.self)
            XCTAssertTrue(body.contains(#""locale":"ja""#) || body.contains("name=\"locale\"\r\n\r\nja"), path)
        }
    }

    /// URLProtocol 里 httpBody 会被换成流，读回来
    private nonisolated static func body(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }
}
