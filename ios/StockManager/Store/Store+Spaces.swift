import SwiftUI

// Spaces (#208, part 2): switch, create, rename, invite, join, leave, remove a member.
// Every business request carries the current space as `X-Space-Id` (APIClient.spaceID).
// The member list of a space is read-only: people join with an invitation code and leave themselves.

extension AppStore {

    /// The space the app is showing.
    var currentSpace: API.Space? {
        guard let id = server?.spaceID else { return nil }
        return spaces.first { $0.id == id }
    }

    /// The personal space first, then shared spaces in the order the server lists them.
    var orderedSpaces: [API.Space] {
        spaces.filter(\.isPersonal) + spaces.filter { !$0.isPersonal }
    }

    @MainActor
    func refreshSpaces() async {
        guard let client = server, let list = try? await client.spaces(), usesServer(client) else { return }
        spaces = list
        if let name = currentSpace?.name { family?.name = name }
    }

    /// Open another space of the current account. Pending writes go out to the old space first.
    @MainActor
    func switchSpace(to id: Int) async {
        guard let old = server, old.spaceID != id, !isChangingServerContext else { return }
        switchingSpace = true
        defer { switchingSpace = false }
        guard await finishWritesBeforeLeaving() else { return }
        await switchSpace(to: id, from: old)
    }

    @MainActor
    private func switchSpace(to id: Int, from old: APIClient) async {
        do {
            try await openSpace(id, from: old)
        } catch APIError.sessionInvalid {
            handleSessionInvalid(token: old.token)
        } catch is CancellationError {
            clearFailedSpaceSession()
        } catch {
            let message = L("没能打开这个空间：\(error.localizedDescription)")
            do {
                try await openSpace(old.spaceID, from: old)
                showToast(message, symbol: "wifi.exclamationmark", error: true)
            } catch APIError.sessionInvalid {
                handleSessionInvalid(token: old.token)
            } catch {
                clearFailedSpaceSession()
            }
        }
    }

    @MainActor
    private func clearFailedSpaceSession() {
        guard server == nil, let saved = signedInAccount else { return }
        clearServerSession()
        reloginAccount = saved
    }

    @MainActor
    private func openSpace(_ id: Int?, from client: APIClient) async throws {
        rememberSpace(id)
        releaseHoldsBeforeLeaving(client)
        resetSpaceCaches()
        clearCookState()
        homePath = []; inventoryPath = []; shoppingPath = []; recipesPath = []
        try await connectServer(client.inSpace(id))
    }

    private func rememberSpace(_ id: Int?) {
        guard let saved = signedInAccount else { return }
        SavedAccounts.update(saved.id) { $0.lastSpaceID = id }
        signedInAccount?.lastSpaceID = id
    }

    /// Create a shared space and open it.
    @MainActor
    func createSpace(name: String) async throws {
        guard let client = server else { throw AppError.server }
        let space = try await client.createSpace(name: name)
        spaces.append(space)
        await switchSpace(to: space.id)
    }

    /// Join with an eight-character code and open the space.
    @MainActor
    func joinSpace(code: String) async throws {
        guard let client = server else { throw AppError.server }
        let space = try await client.joinSpace(code: code.trimmingCharacters(in: .whitespacesAndNewlines))
        if let i = spaces.firstIndex(where: { $0.id == space.id }) { spaces[i] = space } else { spaces.append(space) }
        await switchSpace(to: space.id)
    }

    @MainActor
    func renameCurrentSpace(_ name: String) async throws {
        guard let client = server, let id = client.spaceID else { throw AppError.server }
        let space = try await client.renameSpace(id, name: name)
        if let i = spaces.firstIndex(where: { $0.id == id }) { spaces[i] = space }
        family?.name = space.name
    }

    @MainActor
    func inviteCode() async throws -> String {
        guard let client = server, let id = client.spaceID else { throw AppError.server }
        return try await client.createInvite(space: id)
    }

    /// Leave the current shared space and go back to the personal space.
    @MainActor
    func leaveCurrentSpace() async throws {
        guard let client = server, let id = client.spaceID, !isChangingServerContext else { throw AppError.server }
        switchingSpace = true
        defer { switchingSpace = false }
        guard await finishWritesBeforeLeaving() else { return }
        await releaseHoldsBeforeLeaving(client)?.value
        do {
            try await client.leaveSpace(id)
        } catch {
            // 没离开成：还在做的饭重新交一次用量
            for i in cookSessions.indices where cookSessions[i].holdsDueAt != nil { cookSessions[i].holdsDueAt = .distantPast }
            throw error
        }
        guard usesServer(client) else { return }
        if let saved = signedInAccount {
            SavedAccounts.update(saved.id) { $0.memberIDs[id] = nil }
            signedInAccount?.memberIDs[id] = nil
        }
        spaces.removeAll { $0.id == id }
        if let personal = spaces.first(where: \.isPersonal) ?? spaces.first {
            await switchSpace(to: personal.id, from: client)
        }
        await refreshSpaces()
    }

    /// The member with `can_remove` removes someone else, confirmed with the password.
    @MainActor
    func removeSpaceMember(_ member: Member, keys: AuthKeys.Derived) async throws {
        guard let client = server, let id = client.spaceID,
              let backendID = RemoteID.backendID(member.id, as: .member) else { throw AppError.server }
        try await client.removeSpaceMember(space: id, member: backendID, authKey: keys.authKeyText)
        await refreshFromServer()
        await refreshSpaces()
    }

    @MainActor
    func spaceWentAway(from client: APIClient) async {
        guard usesServer(client), let id = client.spaceID else { return }
        if let spaceRecovery { await spaceRecovery.value; return }

        let name = currentSpace?.name ?? family?.name ?? ""
        // 写入失败也会走到这里，恢复任务不能等写入队列。
        let recovery = Task { @MainActor in
            defer { spaceRecovery = nil }
            do {
                let list = try await client.spaces()
                guard usesServer(client), !list.contains(where: { $0.id == id }),
                      let personal = list.first(where: \.isPersonal) else { return }
                spaces = list
                try await openSpace(personal.id, from: client)
                showToast(L("你已不在「\(name)」里了"), symbol: "person.crop.circle.badge.xmark", error: true)
            } catch APIError.sessionInvalid {
                handleSessionInvalid(token: client.token)
            } catch is CancellationError {
                clearFailedSpaceSession()
            } catch {
                clearFailedSpaceSession()
                showToast(L("没能打开这个空间：\(error.localizedDescription)"), symbol: "wifi.exclamationmark", error: true)
            }
        }
        spaceRecovery = recovery
        await recovery.value
    }
}
