import Foundation

// Recently deleted (#208, part 4).
// Deleting stock, a shopping item, a recipe, a meal or a dining note on the server moves it to the
// space's trash for 30 days. Any member can restore it. In account mode, 撤销 after a delete restores
// the same record instead of creating a new one, so nothing is left behind in 最近删除.

/// The kinds of record the server keeps in the trash.
enum TrashKind: String, CaseIterable {
    case item, restock, recipe, meal
    case diningNote = "dining_note"

    var title: String {
        switch self {
        case .item: return L("库存")
        case .restock: return L("购物清单")
        case .recipe: return L("菜谱")
        case .meal: return L("一顿饭")
        case .diningNote: return L("在外吃过")
        }
    }

    var symbol: String {
        switch self {
        case .item: return "shippingbox"
        case .restock: return "cart"
        case .recipe: return "book"
        case .meal: return "calendar"
        case .diningNote: return "mappin.and.ellipse"
        }
    }

    /// How the app's own ids are mapped for this kind, if the app keeps such records.
    var remoteKind: RemoteID.Kind? {
        switch self {
        case .item: return .item
        case .restock: return .restock
        case .recipe: return .recipe
        case .meal, .diningNote: return nil
        }
    }
}

extension API.TrashEntry {
    var kind: TrashKind? { TrashKind(rawValue: type) }
    var deletedDate: Date? { APIDate.timestamp(deletedAt) }
}

extension AppStore {

    /// Whether deletes go to 最近删除 (account mode on a server).
    var hasTrash: Bool { isServerMode && signedInAccount != nil }

    /// The line a delete confirmation adds in account mode.
    var restorableHint: String? {
        hasTrash ? L("30 天内可以在 设置 › 最近删除 里恢复") : nil
    }

    @MainActor
    func loadTrash() async throws -> [API.TrashEntry] {
        guard let client = server else { throw AppError.server }
        await waitForPendingWrites()
        return try await client.trash()
    }

    /// Restore one record and reload the space so it shows up again.
    @MainActor
    func restoreTrash(_ entry: API.TrashEntry) async throws {
        guard let client = server else { throw AppError.server }
        try await client.restoreTrash(type: entry.type, id: entry.id)
        await refreshFromServer()
        showToast(L("已恢复「\(entry.title)」"), symbol: "arrow.uturn.backward.circle")
    }

    /// 撤销 after a delete in account mode: restore that record from the trash.
    /// Returns false when the record never reached the server; the caller then puts it back as before.
    func undoDeleteFromTrash(_ kind: TrashKind, _ id: UUID, name: String) -> Bool {
        guard hasTrash, let client = server, let remote = kind.remoteKind, let backend = backendID(id, remote) else { return false }
        Task { @MainActor in
            // The delete may still be queued: let it reach the server first.
            await waitForPendingWrites()
            guard usesServer(client) else { return }
            do {
                try await client.restoreTrash(type: kind.rawValue, id: backend)
                await refreshFromServer()
                showToast(L("已恢复「\(name)」"), symbol: "arrow.uturn.backward.circle")
            } catch APIError.sessionInvalid {
                // handleSessionInvalid went back to sign-in
            } catch {
                showToast(L("没能撤销：\(error.localizedDescription)"), symbol: "exclamationmark.triangle", error: true)
            }
        }
        return true
    }
}
