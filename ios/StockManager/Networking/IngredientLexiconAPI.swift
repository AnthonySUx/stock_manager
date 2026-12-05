import CryptoKit
import Foundation

extension APIClient {
    private struct CachedLexicon: Codable {
        let etag: String?
        let data: Data

        static func read(from url: URL) -> Self? {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(Self.self, from: data)
        }
    }

    func cachedIngredientLexicon() -> IngredientLexicon? {
        guard let entry = CachedLexicon.read(from: ingredientLexiconCacheURL()),
              let lexicon = try? IngredientLexicon(data: entry.data),
              lexicon.version > IngredientLexicon.bundled.version else { return nil }
        return lexicon
    }

    func refreshedIngredientLexicon() async throws -> IngredientLexicon {
        let path = "ingredients/lexicon"
        let url = ingredientLexiconCacheURL()
        let cached = CachedLexicon.read(from: url)
        let stored = cached.flatMap { try? IngredientLexicon(data: $0.data) }
        var request = try makeRequest(path, method: "GET", query: [], authenticated: true,
                                      body: nil, accept: "application/json", timeout: 8)
        // Handle conditional responses ourselves so a cache write and its ETag stay together.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if stored != nil { request.setValue(cached?.etag, forHTTPHeaderField: "If-None-Match") }
        let (data, response) = try await perform(request)
        try Task.checkCancellation()
        let bundled = IngredientLexicon.bundled
        if let http = response as? HTTPURLResponse, http.statusCode == 304, let stored {
            return stored.version > bundled.version ? stored : bundled
        }
        try check(response, data: data, method: "GET", path: path)
        let downloaded = try IngredientLexicon(data: data)
        let entry = CachedLexicon(etag: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag"), data: data)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entry).write(to: url, options: .atomic)
        return downloaded.version > bundled.version ? downloaded : bundled
    }

    func ingredientLexiconCacheURL() -> URL {
        let key = SHA256.hash(data: Data(baseURL.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.applicationSupportDirectory.appendingPathComponent("IngredientLexicons").appendingPathComponent(key + ".json")
    }
}
