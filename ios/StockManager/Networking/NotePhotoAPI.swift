import Foundation

// 购物备注照片（#146）：照片跟着「商品」走（名字去空格、转小写后的 product_key），
// 买完、清掉、删掉购物项都还在，下次再加同一样东西时又会出现。每样最多 3 张。
// 服务器没配照片目录时这些接口回 503 media_unavailable。

extension API {

    struct NotePhoto: Decodable, Hashable, Identifiable {
        let id: Int
        let productKey: String
        let displayName: String
        let position: Int
        let createdByMemberId: Int?
        /// 来自这件购物项的来源库存物品（名字不同的另一样东西）：只能看，不算进这件的 3 张
        let viaSourceItem: Bool
        let imageUrl: String
        let thumbUrl: String

        private enum CodingKeys: String, CodingKey {
            case id, productKey, displayName, position, createdByMemberId, viaSourceItem, imageUrl, thumbUrl
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(Int.self, forKey: .id)
            productKey = try c.decode(String.self, forKey: .productKey)
            displayName = try c.decode(String.self, forKey: .displayName)
            position = try c.decodeIfPresent(Int.self, forKey: .position) ?? 0
            createdByMemberId = try c.decodeIfPresent(Int.self, forKey: .createdByMemberId)
            viaSourceItem = try c.decodeIfPresent(Bool.self, forKey: .viaSourceItem) ?? false
            imageUrl = try c.decodeIfPresent(String.self, forKey: .imageUrl) ?? "/api/note-photos/\(id)/image"
            thumbUrl = try c.decodeIfPresent(String.self, forKey: .thumbUrl) ?? "/api/note-photos/\(id)/image?size=thumb"
        }
    }

    struct NotePhotoProduct: Decodable, Hashable, Identifiable {
        let productKey: String
        let displayName: String
        let count: Int
        var id: String { productKey }
    }

    /// 每样东西最多几张（服务器的 PHOTO_LIMIT；超过回 422 photo_limit_reached）
    static let notePhotoLimit = 3
}

extension APIClient {

    func restockPhotos(_ restockID: Int) async throws -> [API.NotePhoto] {
        try await notePhotoJSON(makeRequest("restock/\(restockID)/photos", method: "GET", query: [], authenticated: true,
                                            body: nil, accept: "application/json", timeout: 15), path: "restock/photos")
    }

    /// 一次传一张（已经 JPEG 压过，ImagePreparation）
    func uploadRestockPhoto(_ restockID: Int, jpeg: Data) async throws -> API.NotePhoto {
        var form = MultipartForm()
        form.addFile("file", filename: "note.jpg", contentType: "image/jpeg", data: jpeg)
        return try await notePhotoJSON(multipartRequest("restock/\(restockID)/photos", form: form, timeout: 60), path: "restock/photos")
    }

    func moveNotePhoto(_ photoID: Int, to position: Int) async throws -> API.NotePhoto {
        let body = try JSONSerialization.data(withJSONObject: ["position": position])
        return try await notePhotoJSON(makeRequest("note-photos/\(photoID)", method: "PATCH", query: [], authenticated: true,
                                                   body: body, accept: "application/json", timeout: 15), path: "note-photos")
    }

    func deleteNotePhoto(_ photoID: Int) async throws {
        let r = try makeRequest("note-photos/\(photoID)", method: "DELETE", query: [], authenticated: true, body: nil, accept: "application/json", timeout: 15)
        let (data, response) = try await perform(r)
        try check(response, data: data, method: "DELETE", path: "note-photos")
    }

    func notePhotoProducts() async throws -> [API.NotePhotoProduct] {
        try await notePhotoJSON(makeRequest("note-photos/products", method: "GET", query: [], authenticated: true,
                                            body: nil, accept: "application/json", timeout: 15), path: "note-photos/products")
    }

    func productNotePhotos(_ productKey: String) async throws -> [API.NotePhoto] {
        try await notePhotoJSON(makeRequest("note-photos/products/\(productKey)", method: "GET", query: [], authenticated: true,
                                            body: nil, accept: "application/json", timeout: 15), path: "note-photos/products")
    }

    private func notePhotoJSON<R: Decodable>(_ request: URLRequest, path: String) async throws -> R {
        let (data, response) = try await perform(request)
        try check(response, data: data, method: request.httpMethod ?? "GET", path: path)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(R.self, from: data) }
        catch { throw APIError.decoding("\(path)：\(error.localizedDescription)") }
    }
}
