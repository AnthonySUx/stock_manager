import Foundation

// Copy and move between spaces (#208, part 3).
// The request goes to the current space (`X-Space-Id`) with `target_space_id` set to another space
// of the same account. Queued writes go out first, so the server copies what the app shows.
// Meals are not copied here yet: the app's menu is kept on the device and has no server meal to copy.

/// What the move sheet can offer in the target space.
struct MoveTargetOptions: Equatable {
    struct Choice: Identifiable, Hashable { let id: Int; let name: String }
    var categories: [Choice] = []
    var members: [Choice] = []
    /// Locations used in the target space, most used first.
    var locations: [String] = []
}

extension AppStore {

    /// Where a record can be copied or moved: the account's other spaces, personal space first.
    var otherSpaces: [API.Space] {
        orderedSpaces.filter { $0.id != server?.spaceID }
    }

    /// Copy a recipe into another space. One tap: the result is a toast.
    @MainActor
    func copyRecipe(_ id: UUID, to space: API.Space) async {
        guard let client = server else { return }
        await waitForPendingWrites()
        guard usesServer(client) else { return }
        guard let backend = backendID(id, .recipe) else {
            showToast(L("这道菜还没存到服务器，稍后再试"), symbol: "wifi.exclamationmark", error: true)
            return
        }
        do {
            do {
                _ = try await client.copyRecipe(backend, to: space.id)
            } catch APIError.server(409, "request_already_applied", _) {
                guard usesServer(client) else { return }
                await refreshFromServer()
            }
            guard usesServer(client) else { return }
            showToast(L("已复制到「\(space.name)」"), symbol: "doc.on.doc")
        } catch APIError.sessionInvalid {
            // handleSessionInvalid went back to sign-in
        } catch {
            showToast(L("没能复制：\(error.localizedDescription)"), symbol: "exclamationmark.triangle", error: true)
        }
    }

    /// Categories, members and locations of the target space, read with that space's `X-Space-Id`.
    @MainActor
    func moveTargetOptions(space: Int) async throws -> MoveTargetOptions {
        guard let client = server else { throw AppError.server }
        let target = client.inSpace(space)
        async let treeReq = target.categoryTree()
        async let membersReq = target.members()
        async let itemsReq = target.items()
        let (tree, members, items) = try await (treeReq, membersReq, itemsReq)

        var options = MoveTargetOptions()
        for top in tree.sorted(by: { $0.sortOrder < $1.sortOrder }) {
            let kids = (top.children ?? []).sorted { $0.sortOrder < $1.sortOrder }
            options.categories += kids.map { .init(id: $0.id, name: "\(top.name) · \($0.name)") }
            options.categories.append(.init(id: top.id, name: kids.isEmpty ? top.name : L("\(top.name) · 未细分")))
        }
        options.members = members.filter { !$0.archived }.sorted { $0.position < $1.position }
            .map { .init(id: $0.id, name: $0.name) }
        var counts: [String: Int] = [:]
        for item in items where !item.status.isGone && !item.location.isEmpty { counts[item.location, default: 0] += 1 }
        options.locations = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        return options
    }

    /// Move all or part of a stock item to another space.
    /// `quantity` nil moves everything; a full move leaves only a purchase record here.
    @MainActor
    @discardableResult
    func moveItem(_ id: UUID, to space: Int, quantity: Double?, location: String,
                  categoryID: Int?, ownerID: Int?, formID: UUID? = nil) async throws -> Double {
        guard let client = server else { throw AppError.server }
        await waitForPendingWrites()
        guard usesServer(client), !isChangingServerContext else { throw CancellationError() }
        guard let backend = backendID(id, .item) else { throw AppError.server }
        let body = API.MoveItem(targetSpaceId: space, quantityValue: quantity, location: location,
                                categoryId: categoryID, ownerMemberId: ownerID)
        let writer = try moveWrite.client(for: body, form: formID ?? id, using: client)
        let movedQuantity: Double
        let requested = quantity ?? item(id)?.quantity ?? 0
        do {
            movedQuantity = try await writer.moveItem(backend, body).quantityValue
        } catch APIError.server(409, "request_already_applied", _) {
            movedQuantity = requested
        }
        guard usesServer(client) else { throw CancellationError() }
        moveWrite = FormWriteIdentity()
        await refreshFromServer()
        guard usesServer(client) else { throw CancellationError() }
        return movedQuantity
    }
}
