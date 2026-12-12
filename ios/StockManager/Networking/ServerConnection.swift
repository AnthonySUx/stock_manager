import Foundation
import Security

// Signed-in accounts on this device (#208).
//
// · The list of accounts (server, email, display name, last space) is in UserDefaults.
// · Each account's session token is in the Keychain, device-only, readable after first unlock.
// · Switching account needs no password: the token is already there. A shared iPad works this way.
// · When the server answers `session_invalid`, only that account's token is removed; the entry stays
//   in the list so the account can sign in again with its email filled in.
// The password and the derived encryption key are never stored.

struct SavedAccount: Codable, Hashable, Identifiable {
    /// Normalized API base URL, e.g. http://192.168.1.5:8000/api
    var serverURL: String
    var accountID: Int
    var email: String
    var displayName: String
    /// Last space used on this device; restored on the next launch or switch.
    var lastSpaceID: Int?
    /// The account's own member profile in each space it has opened here: space id → member id.
    var memberIDs: [Int: Int] = [:]

    var id: String { Self.key(serverURL: serverURL, accountID: accountID) }
    var baseURL: URL? { URL(string: serverURL) }
    var serverHost: String {
        guard let url = baseURL, let host = url.host else { return serverURL }
        return url.port.map { "\(host):\($0)" } ?? host
    }
    var hasSession: Bool { SessionVault.token(for: id)?.isEmpty == false }

    static func key(serverURL: String, accountID: Int) -> String { "\(serverURL)#\(accountID)" }
}

/// Session tokens in the Keychain, one item per account.
enum SessionVault {
    private static var service: String { AppInfo.keychainService }

    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "session:\(key)"]
    }

    static func token(for key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    @discardableResult
    static func save(_ token: String, for key: String) -> Bool {
        let data = Data(token.utf8)
        let status = SecItemUpdate(query(key) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(key)
            q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    static func remove(_ key: String) { SecItemDelete(query(key) as CFDictionary) }

    /// The household token from before accounts. The app no longer uses it: delete it once.
    static func removeLegacyHouseholdToken() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: "household-token"]
        SecItemDelete(q as CFDictionary)
        UserDefaults.standard.removeObject(forKey: "server.memberID")
    }
}

/// The account list and the current account.
enum SavedAccounts {
    private static let listKey = "accounts.saved"
    private static let currentKey = "accounts.current"
    private static let serverKey = "server.apiBaseURL"
    nonisolated(unsafe) static var defaults: UserDefaults = .standard
    /// Tests swap in a stubbed session.
    nonisolated(unsafe) static var urlSession: URLSession = .shared

    static var all: [SavedAccount] {
        get {
            guard let data = defaults.data(forKey: listKey) else { return [] }
            return (try? JSONDecoder().decode([SavedAccount].self, from: data)) ?? []
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: listKey) }
    }

    static var currentKeyValue: String? {
        get { defaults.string(forKey: currentKey) }
        set { defaults.set(newValue, forKey: currentKey) }
    }

    static var current: SavedAccount? {
        guard let key = currentKeyValue else { return nil }
        return all.first { $0.id == key }
    }

    /// The server address typed last, to fill in the sign-in form.
    static var lastServerText: String {
        get { defaults.string(forKey: serverKey) ?? "" }
        set { defaults.set(newValue, forKey: serverKey) }
    }

    static func upsert(_ account: SavedAccount) {
        var list = all
        if let i = list.firstIndex(where: { $0.id == account.id }) { list[i] = account } else { list.append(account) }
        all = list
    }

    static func update(_ key: String, _ change: (inout SavedAccount) -> Void) {
        var list = all
        guard let i = list.firstIndex(where: { $0.id == key }) else { return }
        change(&list[i])
        all = list
    }

    /// Sign out: forget the token and the entry.
    static func remove(_ key: String) {
        SessionVault.remove(key)
        all = all.filter { $0.id != key }
        if currentKeyValue == key { currentKeyValue = nil }
    }

    static func client(for account: SavedAccount, session: URLSession = SavedAccounts.urlSession) -> APIClient? {
        guard let url = account.baseURL, let token = SessionVault.token(for: account.id), !token.isEmpty else { return nil }
        var c = APIClient(baseURL: url, token: token, session: session, spaceID: account.lastSpaceID)
        c.accountID = account.accountID
        return c
    }

    /// The current account's client (startup and background intake downloads).
    static func currentClient() -> APIClient? { current.flatMap { client(for: $0) } }

    /// Which account a token belongs to (to handle `session_invalid`).
    static func account(withToken token: String) -> SavedAccount? {
        all.first { SessionVault.token(for: $0.id) == token }
    }
}

/// Sign in, register and reset the password. Each returns a saved account with its token in the Keychain.
enum AccountSignIn {
    struct Problem: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static let minPasswordLength = 8

    static func validate(serverText: String, email: String) throws -> (URL, String) {
        guard let url = APIClient.normalizedURL(serverText) else { throw APIError.invalidURL }
        let e = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard e.contains("@"), e.split(separator: "@").last?.contains(".") == true else { throw Problem(message: L("邮箱格式不对")) }
        return (url, e)
    }

    static func checkNewPassword(_ password: String) throws {
        guard password.count >= minPasswordLength else { throw Problem(message: L("密码至少 \(minPasswordLength) 位")) }
    }

    static func signIn(serverText: String, email: String, password: String, session: URLSession = .shared) async throws -> SavedAccount {
        let (url, email) = try validate(serverText: serverText, email: email)
        guard !password.isEmpty else { throw Problem(message: L("请输入密码")) }
        let anon = APIClient(baseURL: url, token: "", session: session)
        let keys = try await keysForExisting(anon, email: email, password: password)
        let token = try await anon.login(API.LoginBody(email: email, authKey: keys.authKeyText, deviceName: AccountAPI.deviceName))
        return try await finish(url: url, email: email, token: token, session: session)
    }

    /// Registration uses a fresh salt and the server's iteration count, read from prelogin.
    static func register(serverText: String, email: String, displayName: String, password: String,
                         emailCode: String?, session: URLSession = .shared) async throws -> SavedAccount {
        let (url, email) = try validate(serverText: serverText, email: email)
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Problem(message: L("请填名字")) }
        guard name.count <= 30 else { throw Problem(message: L("名字最多 30 个字")) }
        try checkNewPassword(password)
        let anon = APIClient(baseURL: url, token: "", session: session)
        let (salt, keys) = try await freshKeys(anon, email: email, password: password)
        let code = emailCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = try await anon.register(API.RegisterBody(
            email: email, authKey: keys.authKeyText, deviceName: AccountAPI.deviceName, displayName: name,
            salt: Base64URL.encode(salt), emailCode: code?.isEmpty == false ? code : nil))
        return try await finish(url: url, email: email, token: token, session: session)
    }

    static func resetPassword(serverText: String, email: String, code: String, newPassword: String,
                              session: URLSession = .shared) async throws -> SavedAccount {
        let (url, email) = try validate(serverText: serverText, email: email)
        try checkNewPassword(newPassword)
        let anon = APIClient(baseURL: url, token: "", session: session)
        let (salt, keys) = try await freshKeys(anon, email: email, password: newPassword)
        let token = try await anon.resetPassword(API.ResetBody(
            email: email, emailCode: code.trimmingCharacters(in: .whitespacesAndNewlines), authKey: keys.authKeyText,
            salt: Base64URL.encode(salt), deviceName: AccountAPI.deviceName))
        return try await finish(url: url, email: email, token: token, session: session)
    }

    /// Keys from the account's stored salt and iteration count (sign-in and password confirmation).
    static func keysForExisting(_ client: APIClient, email: String, password: String) async throws -> AuthKeys.Derived {
        let pre = try await client.prelogin(email: email)
        guard let salt = Base64URL.decode(pre.salt) else { throw APIError.invalidResponse }
        return try await AuthKeys.deriveInBackground(password: password, salt: salt, iterations: pre.iterations)
    }

    /// A fresh random salt with the iteration count prelogin reports (the server's setting, or the account's).
    static func freshKeys(_ client: APIClient, email: String, password: String) async throws -> (Data, AuthKeys.Derived) {
        let pre = try await client.prelogin(email: email)
        let salt = AuthKeys.randomSalt()
        return (salt, try await AuthKeys.deriveInBackground(password: password, salt: salt, iterations: pre.iterations))
    }

    /// Change the password: confirm the current one, then a fresh salt with the same iteration count.
    static func changePassword(client: APIClient, email: String, current: String, new: String) async throws {
        try checkNewPassword(new)
        let old = try await keysForExisting(client, email: email, password: current)
        let (salt, fresh) = try await freshKeys(client, email: email, password: new)
        try await client.changePassword(API.PasswordChange(currentAuthKey: old.authKeyText, authKey: fresh.authKeyText,
                                                           salt: Base64URL.encode(salt)))
    }

    /// Save the token, read the account and pick a space: the last one used here, else the personal space.
    private static func finish(url: URL, email: String, token: String, session: URLSession) async throws -> SavedAccount {
        let client = APIClient(baseURL: url, token: token, session: session)
        let info = try await client.account()
        let spaces = try await client.spaces()
        let key = SavedAccount.key(serverURL: url.absoluteString, accountID: info.id)
        var saved = SavedAccounts.all.first { $0.id == key }
            ?? SavedAccount(serverURL: url.absoluteString, accountID: info.id, email: email, displayName: info.displayName)
        saved.email = email
        saved.displayName = info.displayName
        if saved.lastSpaceID == nil || !spaces.contains(where: { $0.id == saved.lastSpaceID }) {
            saved.lastSpaceID = (spaces.first(where: \.isPersonal) ?? spaces.first)?.id
        }
        SessionVault.save(token, for: key)
        SavedAccounts.upsert(saved)
        SavedAccounts.lastServerText = url.absoluteString
        return saved
    }
}
