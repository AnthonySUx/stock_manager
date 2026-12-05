import CryptoKit
import Foundation

extension APIClient {
    private struct CachedLexicon: Codable {
        let etag: String?
        let data: Data
    }

    func refreshedIngredientLexicon(cacheURL: URL? = nil) async throws -> IngredientLexicon {
        let path = "ingredients/lexicon"
        let url = try cacheURL ?? ingredientLexiconCacheURL()
        let cached = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(CachedLexicon.self, from: $0) }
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

    private func ingredientLexiconCacheURL() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let key = SHA256.hash(data: Data(baseURL.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return support.appendingPathComponent("IngredientLexicons").appendingPathComponent(key + ".json")
    }
}
