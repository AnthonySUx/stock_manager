import UIKit

// 连服务器时的购物备注照片（#146）。照片在服务器上，全家都看得到；
// 演示家庭和没连服务器时仍然存在这台设备上（PhotoStore）。

/// 编辑购物项时对照片做的改动，点「保存」时一起发
struct NotePhotoEdits {
    /// 原来就有、留下来的（按现在的顺序；含来自库存物品的，那些只能看）
    var kept: [API.NotePhoto] = []
    /// 新拍 / 新选的，保存时一张一张传
    var added: [UIImage] = []
    var deleted: [Int] = []
    /// 打开时的顺序（这件自己的照片 id），用来判断要不要改顺序
    var originalOrder: [Int] = []

    var own: [API.NotePhoto] { kept.filter { !$0.viaSourceItem } }
    var ownCount: Int { own.count + added.count }
    var canAdd: Bool { ownCount < API.notePhotoLimit }
    var isEmpty: Bool { kept.isEmpty && added.isEmpty }
    var changed: Bool { !added.isEmpty || !deleted.isEmpty || own.map(\.id) != originalOrder.filter { !deleted.contains($0) } }

    init() {}
    init(loaded: [API.NotePhoto]) {
        kept = loaded
        originalOrder = loaded.filter { !$0.viaSourceItem }.map(\.id)
    }

    mutating func delete(_ photo: API.NotePhoto) {
        guard !photo.viaSourceItem else { return }
        kept.removeAll { $0.id == photo.id }
        deleted.append(photo.id)
    }

    mutating func moveToFront(_ photo: API.NotePhoto) {
        guard !photo.viaSourceItem, let i = kept.firstIndex(where: { $0.id == photo.id }) else { return }
        kept.insert(kept.remove(at: i), at: 0)
    }
}

extension AppStore {

    /// 打开购物项时取它的照片。服务器没开照片存储（503 media_unavailable）就记下来，照片入口整个藏起来
    @MainActor
    func loadNotePhotos(_ shoppingID: UUID) async -> [API.NotePhoto]? {
        guard let client = server, let bid = backendID(shoppingID, .restock) else { return nil }
        do {
            return try await client.restockPhotos(bid)
        } catch APIError.server(status: 503, code: "media_unavailable", _) {
            notePhotoStorageOff = true
            return nil
        } catch {
            return nil
        }
    }

    /// 保存购物项后发照片的改动：先删、再排顺序、再一张一张传。排在这件的新建 / 修改后面，
    /// 新加的购物项建好了才有服务器 id。失败重试时跳过已经做完的步骤
    @MainActor
    func pushNotePhotoEdits(_ edits: NotePhotoEdits, shoppingID: UUID, name: String, draft: ShoppingDraft? = nil, openedAs: ShoppingDraft? = nil) {
        guard isServerMode, edits.changed else { return }
        final class Done { var deleted: Set<Int> = []; var moved = false; var uploaded = 0 }
        let done = Done()
        let order = edits.own.map(\.id)
        let original = edits.originalOrder.filter { !edits.deleted.contains($0) }
        let jpegs = edits.added.compactMap { try? ImagePreparation.prepare($0).jpeg }
        enqueue(L("「\(name)」的备注图"), reedit: draft.map { .recoverShopping(shoppingID, $0, edits, original: openedAs) }) { client, store in
            guard let bid = store.backendID(shoppingID, .restock) else { throw SyncError.notSynced(shoppingID, name) }
            for id in edits.deleted where !done.deleted.contains(id) {
                guard store.usesServer(client), !Task.isCancelled else { return }
                do { try await client.deleteNotePhoto(id) }
                catch APIError.server(status: 404, _, _) {}   // 已经被别人删了
                done.deleted.insert(id)
            }
            if !done.moved && order != original {
                for (i, id) in order.enumerated() {
                    guard store.usesServer(client), !Task.isCancelled else { return }
                    _ = try await client.moveNotePhoto(id, to: i)
                }
                done.moved = true
            }
            while done.uploaded < jpegs.count {
                guard store.usesServer(client), !Task.isCancelled else { return }
                _ = try await client.uploadRestockPhoto(bid, jpeg: jpegs[done.uploaded])
                done.uploaded += 1
            }
            // 数量以服务器为准（含来自库存物品的）
            guard store.usesServer(client), !Task.isCancelled else { return }
            let now = try await client.restockPhotos(bid)
            guard store.usesServer(client), !Task.isCancelled else { return }
            if let i = store.shopping.firstIndex(where: { $0.id == shoppingID }) { store.shopping[i].notePhotoCount = now.count }
        }
    }
}
