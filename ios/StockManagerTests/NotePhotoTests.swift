import XCTest
import UIKit
@testable import StockManager

/// 购物备注照片连服务器（#146）：解码、张数、保存时发的请求、新加购物项先建再传、服务器没开照片存储。
@MainActor
final class NotePhotoTests: XCTestCase {

    struct Sent { let method: String; let path: String; let contentType: String }
    nonisolated(unsafe) static var sent: [Sent] = []
    nonisolated(unsafe) static var photosStatus = 200

    static func photo(_ id: Int, position: Int, via: Bool = false) -> String {
        #"{"id": \#(id), "product_key": "番茄", "display_name": "番茄", "sha256": "x", "width": 10, "height": 10, "byte_size": 100, "position": \#(position), "created_by_member_id": 1, "created_at": "2026-11-30T00:00:00", "via_source_item": \#(via), "image_url": "/api/note-photos/\#(id)/image", "thumb_url": "/api/note-photos/\#(id)/image?size=thumb"}"#
    }

    static let restock9 = #"{"id": 9, "name": "酱油", "category_id": null, "category": null, "quantity_value": null, "quantity_unit": null, "source_item_id": null, "status": "pending", "notes": null, "created_at": null, "done_at": null, "shopping_checked_at": null, "shopping_checked": false, "note_photo_count": 2}"#

    static func handler(_ req: URLRequest) -> (Int, String) {
        let method = req.httpMethod ?? "GET"
        let path = req.url!.path
        if method != "GET" {
            sent.append(Sent(method: method, path: path, contentType: req.value(forHTTPHeaderField: "Content-Type") ?? ""))
        }
        switch (method, path) {
        case ("GET", "/api/restock"):
            return (200, #"[{"id": 3, "name": "番茄", "category_id": null, "category": null, "quantity_value": 2, "quantity_unit": "个", "source_item_id": 7, "status": "pending", "notes": null, "created_at": null, "done_at": null, "shopping_checked_at": null, "shopping_checked": false, "note_photo_count": 3}]"#)
        case ("GET", "/api/restock/3/photos"), ("GET", "/api/restock/9/photos"):
            if photosStatus == 503 { return (503, #"{"code": "media_unavailable", "params": {}, "detail": "off"}"#) }
            return (200, "[" + [photo(11, position: 0), photo(12, position: 1), photo(13, position: 0, via: true)].joined(separator: ",") + "]")
        case ("GET", _): return ServerModeTests.household(req)
        case ("POST", "/api/restock"): return (201, restock9)
        case ("POST", let p) where p.hasSuffix("/photos"): return (201, photo(20, position: 2))
        case ("PATCH", let p) where p.hasPrefix("/api/note-photos/"): return (200, photo(12, position: 0))
        case ("DELETE", let p) where p.hasPrefix("/api/note-photos/"): return (204, "")
        default: return (200, #"{"message": "ok"}"#)
        }
    }

    private var savedMember: Any?

    override func setUp() async throws {
        savedMember = UserDefaults.standard.object(forKey: "server.memberID")
        UserDefaults.standard.set(1, forKey: "server.memberID")
        Self.sent = []
        Self.photosStatus = 200
        StubProtocol.handler = Self.handler
    }

    override func tearDown() async throws {
        StubProtocol.handler = nil
        UserDefaults.standard.set(savedMember, forKey: "server.memberID")
    }

    private func connected() async throws -> AppStore {
        let store = AppStore()
        try await store.connectServer(ServerModeTests.client())
        return store
    }

    private func loaded(_ store: AppStore, _ id: UUID) async throws -> [API.NotePhoto] {
        let photos = await store.loadNotePhotos(id)
        return try XCTUnwrap(photos)
    }

    private var image: UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).image { ctx in
            UIColor.red.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        }
    }

    // MARK: 解码和张数

    func testDecodesPhotosAndTheCount() async throws {
        let store = try await connected()
        XCTAssertEqual(store.shopping.first?.notePhotoCount, 3)
        let photos = try await loaded(store, store.shopping[0].id)
        XCTAssertEqual(photos.map(\.id), [11, 12, 13])
        XCTAssertEqual(photos.map(\.viaSourceItem), [false, false, true])
        XCTAssertEqual(photos[0].thumbUrl, "/api/note-photos/11/image?size=thumb")
    }

    func testLimitCountsOnlyTheItemsOwnPhotos() async throws {
        let store = try await connected()
        var edits = NotePhotoEdits(loaded: try await loaded(store, store.shopping[0].id))
        XCTAssertEqual(edits.ownCount, 2, "the photo from the source item does not count")
        XCTAssertTrue(edits.canAdd)
        edits.added = [image]
        XCTAssertFalse(edits.canAdd)
        edits.delete(edits.kept[2])
        XCTAssertEqual(edits.kept.count, 3, "a source-item photo cannot be deleted from here")
        XCTAssertEqual(APIErrorText.text(code: "photo_limit_reached", status: 422, fallback: ""), "这样东西最多 3 张备注图，先删一张再加")
    }

    // MARK: 保存时发的请求

    func testSavingSendsDeletesMovesAndUploadsInOrder() async throws {
        let store = try await connected()
        let id = store.shopping[0].id
        var edits = NotePhotoEdits(loaded: try await loaded(store, id))
        XCTAssertFalse(edits.changed)
        edits.delete(edits.kept[0])                 // 11
        edits.added = [image]
        store.pushNotePhotoEdits(edits, shoppingID: id, name: "番茄")
        await store.waitForPendingWrites()

        XCTAssertEqual(Self.sent.map { "\($0.method) \($0.path)" }, ["DELETE /api/note-photos/11", "POST /api/restock/3/photos"])
        XCTAssertTrue(Self.sent[1].contentType.hasPrefix("multipart/form-data"))
        XCTAssertEqual(store.shopping[0].notePhotoCount, 3, "the count is refreshed from the server")
    }

    func testMovingAPhotoToTheFrontPatchesPositions() async throws {
        let store = try await connected()
        let id = store.shopping[0].id
        var edits = NotePhotoEdits(loaded: try await loaded(store, id))
        edits.moveToFront(edits.kept[1])            // 12 first
        XCTAssertTrue(edits.changed)
        store.pushNotePhotoEdits(edits, shoppingID: id, name: "番茄")
        await store.waitForPendingWrites()
        XCTAssertEqual(Self.sent.map { "\($0.method) \($0.path)" }, ["PATCH /api/note-photos/12", "PATCH /api/note-photos/11"])
    }

    func testANewItemIsCreatedBeforeItsPhotosUpload() async throws {
        let store = try await connected()
        let item = ShoppingItem(name: "酱油", quantity: nil, unit: "", addedBy: store.meID)
        XCTAssertTrue(store.commit("加购物项", toast: nil) { store.shopping.insert(item, at: 0) })
        var edits = NotePhotoEdits()
        edits.added = [image, image]
        store.pushNotePhotoEdits(edits, shoppingID: item.id, name: "酱油")
        await store.waitForPendingWrites()
        XCTAssertEqual(Self.sent.map { "\($0.method) \($0.path)" }, ["POST /api/restock", "POST /api/restock/9/photos", "POST /api/restock/9/photos"])
    }

    func testAddingAProductAgainShowsItsSavedPhotoCount() async throws {
        let store = try await connected()
        let item = ShoppingItem(name: "酱油", quantity: nil, unit: "", addedBy: store.meID)
        XCTAssertTrue(store.commit("加购物项", toast: nil) { store.shopping.insert(item, at: 0) })
        await store.waitForPendingWrites()
        XCTAssertEqual(store.shopping.first { $0.id == item.id }?.notePhotoCount, 2, "the server remembers the product's photos")
    }

    func testNothingIsSentWhenPhotosDidNotChange() async throws {
        let store = try await connected()
        let id = store.shopping[0].id
        store.pushNotePhotoEdits(NotePhotoEdits(loaded: try await loaded(store, id)), shoppingID: id, name: "番茄")
        await store.waitForPendingWrites()
        XCTAssertTrue(Self.sent.isEmpty)
    }

    // MARK: 服务器没开照片存储

    func testMediaUnavailableHidesThePhotoControls() async throws {
        Self.photosStatus = 503
        let store = try await connected()
        XCTAssertFalse(store.notePhotoStorageOff)
        let photos = await store.loadNotePhotos(store.shopping[0].id)
        XCTAssertNil(photos)
        XCTAssertTrue(store.notePhotoStorageOff)
        XCTAssertNil(store.banner, "no error is shown")
    }
}
