import Foundation

// Accounts, device sessions and spaces (#208). API details: docs/app/accounts.md.
// The household token, X-Member-Id and profile PINs are no longer used.

enum AccountAPI {
    /// Account and space endpoints: the server rejects X-Space-Id scoping there, so the client leaves it off.
    static func isAccountPath(_ path: String) -> Bool {
        let p = path.hasPrefix("/api/") ? String(path.dropFirst(5)) : path
        return p.hasPrefix("auth/") || p == "account" || p.hasPrefix("account/") || p == "spaces" || p.hasPrefix("spaces/")
    }

    /// Shown in the server's session list and security emails.
    static var deviceName: String {
        let name = ProcessInfo.processInfo.hostName.replacingOccurrences(of: ".local", with: "")
        let base = name.isEmpty ? "iPhone" : name
        return String("\(AppInfo.displayName) · \(base)".prefix(100))
    }
}

extension API {
    struct EmailBody: Encodable { let email: String }
    struct EmailCodeRequest: Encodable { let email: String; let purpose: String }
    struct Prelogin: Decodable { let salt: String; let iterations: Int }
    struct LoginBody: Encodable { let email: String; let authKey: String; let deviceName: String }
    struct RegisterBody: Encodable {
        let email: String
        let authKey: String
        let deviceName: String
        let displayName: String
        let salt: String
        var emailCode: String?
    }
    struct ResetBody: Encodable {
        let email: String
        let emailCode: String
        let authKey: String
        let salt: String
        let deviceName: String
    }
    struct SessionToken: Decodable { let token: String }

    struct AccountInfo: Decodable, Hashable {
        let id: Int
        let displayName: String
        let uiLocale: String
    }
    struct AccountPatch: Encodable {
        var displayName: String?
        var uiLocale: String?
    }
    struct AuthKeyBody: Encodable { let authKey: String }
    struct PasswordChange: Encodable { let currentAuthKey: String; let authKey: String; let salt: String }
    struct EmailChange: Encodable { let email: String; let authKey: String }
    struct CodeBody: Encodable { let emailCode: String }
    struct SpaceName: Encodable { let name: String }
    struct JoinBody: Encodable { let code: String }
    struct Invite: Decodable { let code: String }

    struct Space: Decodable, Hashable, Identifiable {
        let id: Int
        /// personal | shared
        let kind: String
        let name: String
        let memberCount: Int
        let canRemove: Bool
        var memberId: Int? = nil
        var isPersonal: Bool { kind == "personal" }
    }
}

extension APIClient {

    // MARK: 登录与注册（不带令牌）

    func prelogin(email: String) async throws -> API.Prelogin {
        try await post("auth/prelogin", API.EmailBody(email: email), authenticated: false)
    }

    /// 202, empty body. With email delivery off the server accepts and sends nothing.
    func requestEmailCode(email: String, purpose: String) async throws {
        try await postEmpty("auth/email-code", API.EmailCodeRequest(email: email, purpose: purpose), authenticated: false)
    }

    func register(_ body: API.RegisterBody) async throws -> String {
        let r: API.SessionToken = try await post("auth/register", body, authenticated: false)
        return r.token
    }

    func login(_ body: API.LoginBody) async throws -> String {
        let r: API.SessionToken = try await post("auth/login", body, authenticated: false)
        return r.token
    }

    func resetPassword(_ body: API.ResetBody) async throws -> String {
        let r: API.SessionToken = try await post("auth/reset-password", body, authenticated: false)
        return r.token
    }

    // MARK: 当前账号

    func logout() async throws { try await postEmpty("auth/logout", Optional<API.EmailBody>.none) }
    func account() async throws -> API.AccountInfo { try await getJSON("account") }
    func updateAccount(_ body: API.AccountPatch) async throws -> API.AccountInfo { try await post("account", body, method: "PATCH") }
    func changePassword(_ body: API.PasswordChange) async throws { try await postEmpty("account/password", body) }
    func revokeOtherSessions(authKey: String) async throws { try await postEmpty("account/sessions/revoke-others", API.AuthKeyBody(authKey: authKey)) }
    func deleteAccount(authKey: String) async throws { try await postEmpty("account", API.AuthKeyBody(authKey: authKey), method: "DELETE") }
    func requestEmailChange(email: String, authKey: String) async throws { try await postEmpty("account/email", API.EmailChange(email: email, authKey: authKey)) }
    func confirmEmailChange(code: String) async throws { try await postEmpty("account/email/confirm", API.CodeBody(emailCode: code)) }

    // MARK: 空间

    func spaces() async throws -> [API.Space] { try await getJSON("spaces") }
    func createSpace(name: String) async throws -> API.Space { try await post("spaces", API.SpaceName(name: name)) }
    func renameSpace(_ id: Int, name: String) async throws -> API.Space { try await post("spaces/\(id)", API.SpaceName(name: name), method: "PATCH") }
    /// Eight characters; expires after seven days or one join.
    func createInvite(space id: Int) async throws -> String {
        let r: API.Invite = try await post("spaces/\(id)/invites", Optional<API.EmailBody>.none)
        return r.code
    }
    func joinSpace(code: String) async throws -> API.Space { try await post("spaces/join", API.JoinBody(code: code)) }
    func leaveSpace(_ id: Int) async throws { try await postEmpty("spaces/\(id)/leave", Optional<API.EmailBody>.none) }
    /// Only the member with `can_remove`; the password is confirmed with the current auth key.
    func removeSpaceMember(space id: Int, member: Int, authKey: String) async throws {
        try await postEmpty("spaces/\(id)/members/\(member)", API.AuthKeyBody(authKey: authKey), method: "DELETE")
    }

    // MARK: - Plumbing（账号接口有 204 / 202 空响应）

    private func encoded<B: Encodable>(_ body: B?) throws -> Data? {
        guard let body else { return nil }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return try encoder.encode(body)
    }

    private func getJSON<R: Decodable>(_ path: String) async throws -> R {
        let request = try makeRequest(path, method: "GET", query: [], authenticated: true, body: nil, accept: "application/json", timeout: 15)
        return try await decoded(request, path: path)
    }

    private func post<R: Decodable, B: Encodable>(_ path: String, _ body: B?, method: String = "POST", authenticated: Bool = true) async throws -> R {
        let request = try makeRequest(path, method: method, query: [], authenticated: authenticated,
                                      body: try encoded(body), accept: "application/json", timeout: 30)
        return try await decoded(request, path: path)
    }

    private func postEmpty<B: Encodable>(_ path: String, _ body: B?, method: String = "POST", authenticated: Bool = true) async throws {
        let request = try makeRequest(path, method: method, query: [], authenticated: authenticated,
                                      body: try encoded(body), accept: "application/json", timeout: 30)
        let (data, response) = try await perform(request)
        try check(response, data: data, method: method, path: path)
    }

    private func decoded<R: Decodable>(_ request: URLRequest, path: String) async throws -> R {
        let (data, response) = try await perform(request)
        try check(response, data: data, method: request.httpMethod ?? "GET", path: path)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(R.self, from: data) }
        catch { throw APIError.decoding("\(path)：\(error.localizedDescription)") }
    }
}
