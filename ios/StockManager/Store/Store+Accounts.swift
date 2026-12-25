import SwiftUI

// Accounts on this device (#208): open, switch, sign out, and handle `session_invalid`.
// Account settings (name, language, password, email, other devices, delete) call the server directly.

extension AppStore {

    /// Accounts saved on this device, the current one first.
    var savedAccounts: [SavedAccount] {
        _ = accountsRevision
        let all = SavedAccounts.all
        guard let current = signedInAccount else { return all }
        return all.sorted { a, _ in a.id == current.id }
    }

    /// Open a saved account in its last space. Its token must still be in the Keychain.
    @MainActor
    func openAccount(_ saved: SavedAccount) async throws {
        guard let client = SavedAccounts.client(for: saved) else { throw APIError.sessionInvalid }
        signedInAccount = saved
        reloginAccount = nil
        SavedAccounts.currentKeyValue = saved.id
        accountsRevision += 1
        do {
            try await connectServer(client)
        } catch APIError.server(_, let code?, _) where code == "space_not_found" || code == "space_required" {
            // The remembered space was left or removed on another device: open the personal space.
            do {
                let list = try await client.spaces()
                guard let fallback = (list.first(where: \.isPersonal) ?? list.first)?.id, fallback != client.spaceID else {
                    throw APIError.server(status: 404, code: "space_not_found", message: "")
                }
                SavedAccounts.update(saved.id) { $0.lastSpaceID = fallback }
                signedInAccount?.lastSpaceID = fallback
                try await connectServer(client.inSpace(fallback))
            } catch {
                signedInAccount = nil
                throw error
            }
        } catch {
            signedInAccount = nil
            throw error
        }
    }

    /// Startup: open the current account if its session is saved.
    @MainActor
    func restoreServerIfSaved() async {
        SessionVault.removeLegacyHouseholdToken()
        guard server == nil, account == nil, let saved = SavedAccounts.current else { return }
        guard saved.hasSession else { reloginAccount = saved; return }
        do {
            try await openAccount(saved)
        } catch APIError.sessionInvalid {
            reloginAccount = saved
        } catch is CancellationError {
        } catch {
            showToast(L("连不上服务器：\(error.localizedDescription)"), symbol: "wifi.exclamationmark", error: true)
        }
    }

    /// One tap, no password: leave the current account and open another saved one.
    @MainActor
    func switchAccount(to saved: SavedAccount) async {
        guard saved.id != signedInAccount?.id, !isChangingServerContext else { return }
        isChangingAccount = true
        defer { isChangingAccount = false }
        guard await finishWritesBeforeLeaving() else { return }
        if let client = server { releaseHoldsBeforeLeaving(client) }
        clearServerSession()
        guard saved.hasSession else { reloginAccount = saved; return }
        do {
            try await openAccount(saved)
        } catch APIError.sessionInvalid {
            reloginAccount = saved
        } catch is CancellationError {
        } catch {
            showToast(L("切换没成功：\(error.localizedDescription)"), symbol: "wifi.exclamationmark", error: true)
        }
    }

    /// Sign out of the current account on this device. Another signed-in account opens if there is one.
    @MainActor
    func signOut() async {
        guard !isChangingServerContext else { return }
        isChangingAccount = true
        defer { isChangingAccount = false }
        guard await finishWritesBeforeLeaving() else { return }
        guard let saved = signedInAccount else { clearServerSession(); return }
        if let client = server {
            await releaseHoldsBeforeLeaving(client)?.value
            try? await client.logout()
        }
        guard signedInAccount?.id == saved.id || reloginAccount?.id == saved.id else { return }
        SavedAccounts.remove(saved.id)
        accountsRevision += 1
        clearServerSession()
        if let next = SavedAccounts.all.first(where: \.hasSession) {
            try? await openAccount(next)
        }
    }

    @MainActor
    func addAnotherAccount() async {
        guard !isChangingServerContext else { return }
        isChangingAccount = true
        defer { isChangingAccount = false }
        guard await finishWritesBeforeLeaving() else { return }
        if let client = server { releaseHoldsBeforeLeaving(client) }
        clearServerSession()
    }

    @MainActor
    func finishWritesBeforeLeaving() async -> Bool {
        let client = server
        let revision = writeFailureRevision
        await waitForPendingWrites()
        return (client.map(usesServer) ?? (server == nil)) && revision == writeFailureRevision
    }

    /// Forget an account that is not the current one (its token and its entry).
    func forgetAccount(_ saved: SavedAccount) {
        guard saved.id != signedInAccount?.id else { return }
        let client = SavedAccounts.client(for: saved)
        SavedAccounts.remove(saved.id)
        accountsRevision += 1
        if let client { Task { try? await client.logout() } }
    }

    /// The server answered `session_invalid`: remove that account's token. If it is the current one,
    /// go back to sign-in with its email filled in.
    @MainActor
    func handleSessionInvalid(token: String) {
        // The token may already be gone from the Keychain (another request reported it first):
        // the current account is still recognised by its client's token.
        guard let saved = SavedAccounts.account(withToken: token) ?? (server?.token == token ? signedInAccount : nil) else { return }
        SessionVault.remove(saved.id)
        accountsRevision += 1
        guard saved.id == signedInAccount?.id else { return }
        clearServerSession()
        reloginAccount = saved
        showToast(L("登录已失效，请重新登录"), symbol: "person.crop.circle.badge.exclamationmark", error: true)
    }

    /// The account was deleted on the server: forget it here too.
    @MainActor
    func accountDeleted() async {
        guard let saved = signedInAccount else { return }
        SavedAccounts.remove(saved.id)
        accountsRevision += 1
        clearServerSession()
        if let next = SavedAccounts.all.first(where: \.hasSession) { try? await openAccount(next) }
    }

    /// The display name changed on the server.
    func accountRenamed(_ name: String) {
        guard let saved = signedInAccount else { return }
        SavedAccounts.update(saved.id) { $0.displayName = name }
        signedInAccount?.displayName = name
        accountsRevision += 1
    }

    /// A different email after a confirmed change.
    func accountEmailChanged(_ email: String) {
        guard let saved = signedInAccount else { return }
        SavedAccounts.update(saved.id) { $0.email = email }
        signedInAccount?.email = email
        account = Account(email: email)
        accountsRevision += 1
    }
}
