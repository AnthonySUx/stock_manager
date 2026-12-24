import XCTest
@testable import StockManager

/// Accounts and device sessions (#208): key derivation, sign-in, registration, account switching,
/// `X-Space-Id`, and `session_invalid`. The server is replayed by StubProtocol.
@MainActor
final class AccountTests: XCTestCase {

    private var defaults: UserDefaults!
    private var savedDefaults: UserDefaults!
    private var savedSession: URLSession!

    private static var stubSession: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: config)
    }

    override func setUp() {
        super.setUp()
        savedDefaults = SavedAccounts.defaults
        savedSession = SavedAccounts.urlSession
        defaults = UserDefaults(suiteName: "AccountTests")
        defaults.removePersistentDomain(forName: "AccountTests")
        SavedAccounts.defaults = defaults
        SavedAccounts.urlSession = Self.stubSession
    }

    override func tearDown() {
        for a in SavedAccounts.all { SessionVault.remove(a.id) }
        defaults.removePersistentDomain(forName: "AccountTests")
        SavedAccounts.defaults = savedDefaults
        SavedAccounts.urlSession = savedSession
        StubProtocol.handler = nil
        super.tearDown()
    }

    // MARK: Key derivation

    private let vectorSalt = "AAECAwQFBgcICQoLDA0ODw"

    func testKeyDerivationMatchesTheServerVectors() throws {
        let salt = try XCTUnwrap(Base64URL.decode(vectorSalt))
        XCTAssertEqual([UInt8](salt), Array(0...15))

        let fast = try AuthKeys.derive(password: "密码 pässwörd", salt: salt, iterations: 1000)
        XCTAssertEqual(Base64URL.encode(fast.authKey), "o8RSjKcfOY8KnU_i77p-tC78xAMLsYtb5McdarpIK9Q")
        XCTAssertEqual(Base64URL.encode(fast.encryptionKey), "IDM4FFZBt1EyMzsgqK8q-cqmBvMBXWyV0qfQuUZUcsI")

        let full = try AuthKeys.derive(password: "test-password", salt: salt, iterations: 600_000)
        XCTAssertEqual(Base64URL.encode(full.authKey), "pDzMLnfs20fakFDg4WOx1wlBXsS-UxJStVJB5DtONL4")
        XCTAssertEqual(Base64URL.encode(full.encryptionKey), "UaDQJoKHYY7t7ELMiRIJ2iuFxUCl9KnwvJRhJk5RC54")
    }

    func testPasswordIsNotUnicodeNormalized() throws {
        let salt = try XCTUnwrap(Base64URL.decode(vectorSalt))
        let composed = try AuthKeys.derive(password: "p\u{00E4}ss", salt: salt, iterations: 1000)
        let decomposed = try AuthKeys.derive(password: "pa\u{0308}ss", salt: salt, iterations: 1000)
        XCTAssertNotEqual(composed.authKey, decomposed.authKey)
    }

    func testBase64URLIsUnpaddedAndRejectsOtherAlphabets() {
        XCTAssertEqual(Base64URL.encode(Data([0xFB, 0xFF])), "-_8")
        XCTAssertEqual(Base64URL.decode("-_8"), Data([0xFB, 0xFF]))
        XCTAssertNil(Base64URL.decode("+/8="))
        XCTAssertEqual(AuthKeys.randomSalt().count, 16)
    }

    // MARK: A small account server

    private static let token = String(repeating: "A", count: 43)
    private static let otherToken = String(repeating: "B", count: 43)

    /// Records every request so tests can check headers and bodies.
    private var requests: [URLRequest] = []

    private func json(_ request: URLRequest) -> [String: Any] {
        let data = request.bodyStreamData ?? request.httpBody ?? Data()
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func accountServer(password: String = "密码 pässwörd") -> (URLRequest) -> (Int, String) {
        let expected = try! AuthKeys.derive(password: password, salt: Base64URL.decode(vectorSalt)!, iterations: 1000).authKeyText
        return { [unowned self] request in
            self.requests.append(request)
            switch request.url!.path {
            case "/api/auth/prelogin":
                return (200, #"{"salt": "\#(self.vectorSalt)", "iterations": 1000}"#)
            case "/api/auth/login":
                guard self.json(request)["auth_key"] as? String == expected else {
                    return (401, #"{"code": "login_invalid", "params": {}, "detail": "Invalid login"}"#)
                }
                return (200, #"{"token": "\#(Self.token)"}"#)
            case "/api/auth/register":
                return (201, #"{"token": "\#(Self.token)"}"#)
            case "/api/account":
                return (200, #"{"id": 42, "display_name": "妈妈", "ui_locale": "zh-CN"}"#)
            case "/api/spaces":
                return (200, #"[{"id": 11, "kind": "personal", "name": "妈妈", "member_count": 1, "can_remove": true}, {"id": 12, "kind": "shared", "name": "我家", "member_count": 3, "can_remove": false}]"#)
            default:
                return ServerModeTests.household(request)
            }
        }
    }

    // MARK: Sign in and register

    func testSignInDerivesTheKeyAndSavesTheSessionInThePersonalSpace() async throws {
        StubProtocol.handler = accountServer()
        let saved = try await AccountSignIn.signIn(serverText: "stub.local", email: " Mom@Example.com ",
                                                   password: "密码 pässwörd", session: Self.stubSession)
        XCTAssertEqual(saved.accountID, 42)
        XCTAssertEqual(saved.email, "mom@example.com")
        XCTAssertEqual(saved.displayName, "妈妈")
        XCTAssertEqual(saved.lastSpaceID, 11, "the personal space comes first")
        XCTAssertEqual(SessionVault.token(for: saved.id), Self.token)
        XCTAssertEqual(SavedAccounts.all.map(\.id), [saved.id])

        let login = try XCTUnwrap(requests.first { $0.url?.path == "/api/auth/login" })
        XCTAssertNil(login.value(forHTTPHeaderField: "Authorization"), "sign-in sends no token")
        XCTAssertNil(json(login)["password"], "the password never leaves the device")
        XCTAssertNotNil(json(login)["device_name"])
        let account = try XCTUnwrap(requests.first { $0.url?.path == "/api/account" })
        XCTAssertEqual(account.value(forHTTPHeaderField: "Authorization"), "Bearer \(Self.token)")
        XCTAssertNil(account.value(forHTTPHeaderField: "X-Space-Id"))
    }

    func testWrongPasswordAndLockout() async {
        StubProtocol.handler = accountServer()
        do {
            _ = try await AccountSignIn.signIn(serverText: "stub.local", email: "mom@example.com", password: "nope", session: Self.stubSession)
            XCTFail("expected login_invalid")
        } catch {
            XCTAssertEqual(error.localizedDescription, "邮箱或密码不对")
        }
        StubProtocol.handler = { request in
            if request.url?.path == "/api/auth/prelogin" { return (200, #"{"salt": "AAECAwQFBgcICQoLDA0ODw", "iterations": 1000}"#) }
            return (429, #"{"code": "login_locked", "params": {"retry_after": 240}, "detail": "Too many attempts"}"#)
        }
        do {
            _ = try await AccountSignIn.signIn(serverText: "stub.local", email: "mom@example.com", password: "x", session: Self.stubSession)
            XCTFail("expected login_locked")
        } catch {
            XCTAssertEqual(error.localizedDescription, "请 4 分钟后再试")
        }
    }

    func testRegisterSendsAFreshSaltTheMatchingKeyAndTheCode() async throws {
        StubProtocol.handler = accountServer()
        _ = try await AccountSignIn.register(serverText: "http://stub.local:80", email: "mom@example.com", displayName: " 妈妈 ",
                                             password: "long-enough", emailCode: " 123456 ", session: Self.stubSession)
        let body = json(try XCTUnwrap(requests.first { $0.url?.path == "/api/auth/register" }))
        XCTAssertEqual(body["display_name"] as? String, "妈妈")
        XCTAssertEqual(body["email_code"] as? String, "123456")
        let salt = try XCTUnwrap((body["salt"] as? String).flatMap(Base64URL.decode))
        XCTAssertEqual(salt.count, 16)
        XCTAssertNotEqual(Base64URL.encode(salt), vectorSalt, "registration does not reuse the prelogin salt")
        let expected = try AuthKeys.derive(password: "long-enough", salt: salt, iterations: 1000).authKeyText
        XCTAssertEqual(body["auth_key"] as? String, expected)
    }

    func testRegisterWithoutCodeLeavesItOut() async throws {
        StubProtocol.handler = accountServer()
        _ = try await AccountSignIn.register(serverText: "stub.local", email: "mom@example.com", displayName: "妈妈",
                                             password: "long-enough", emailCode: "", session: Self.stubSession)
        let body = json(try XCTUnwrap(requests.first { $0.url?.path == "/api/auth/register" }))
        XCTAssertNil(body["email_code"])
    }

    func testShortPasswordIsRefusedBeforeAnyRequest() async {
        StubProtocol.handler = accountServer()
        do {
            _ = try await AccountSignIn.register(serverText: "stub.local", email: "mom@example.com", displayName: "妈妈",
                                                 password: "short", emailCode: nil, session: Self.stubSession)
            XCTFail("expected a validation error")
        } catch {
            XCTAssertTrue(requests.isEmpty)
        }
    }

    // MARK: Open, space header, switch, session_invalid

    private func save(_ id: Int, name: String, token: String, space: Int) -> SavedAccount {
        let a = SavedAccount(serverURL: "http://stub.local/api", accountID: id, email: "\(id)@example.com", displayName: name, lastSpaceID: space)
        SavedAccounts.upsert(a)
        SessionVault.save(token, for: a.id)
        return a
    }

    func testBusinessRequestsCarryTheSpaceButAccountRequestsDoNot() async throws {
        StubProtocol.handler = accountServer()
        let a = save(42, name: "妈妈", token: Self.token, space: 12)
        let store = AppStore()
        try await store.openAccount(a)
        XCTAssertEqual(store.phase, .main)
        XCTAssertEqual(store.server?.spaceID, 12)
        let items = try XCTUnwrap(requests.first { $0.url?.path == "/api/items" })
        XCTAssertEqual(items.value(forHTTPHeaderField: "X-Space-Id"), "12")
        XCTAssertNil(items.value(forHTTPHeaderField: "X-Member-Id"))
        let spaces = try XCTUnwrap(requests.first { $0.url?.path == "/api/spaces" })
        XCTAssertNil(spaces.value(forHTTPHeaderField: "X-Space-Id"))
        XCTAssertEqual(SavedAccounts.currentKeyValue, a.id)
    }

    func testSwitchingAccountNeedsNoPassword() async throws {
        StubProtocol.handler = accountServer()
        let mom = save(42, name: "妈妈", token: Self.token, space: 11)
        let dad = save(43, name: "爸爸", token: Self.otherToken, space: 12)
        let store = AppStore()
        try await store.openAccount(mom)
        requests = []
        await store.switchAccount(to: dad)
        XCTAssertEqual(store.signedInAccount?.id, dad.id)
        XCTAssertEqual(store.server?.token, Self.otherToken)
        XCTAssertEqual(store.server?.spaceID, 12)
        XCTAssertFalse(requests.contains { $0.url?.path.hasPrefix("/api/auth/") == true }, "no sign-in request")
        XCTAssertEqual(store.savedAccounts.first?.id, dad.id, "the current account is listed first")
    }

    func testSessionInvalidRemovesOnlyThatTokenAndAsksToSignInAgain() async throws {
        StubProtocol.handler = accountServer()
        let mom = save(42, name: "妈妈", token: Self.token, space: 11)
        let dad = save(43, name: "爸爸", token: Self.otherToken, space: 12)
        let store = AppStore()
        try await store.openAccount(mom)

        StubProtocol.handler = { _ in (401, #"{"code": "session_invalid", "params": {}, "detail": "Session expired"}"#) }
        let expectedToken = Self.token
        let posted = expectation(forNotification: APIClient.sessionInvalidNotification, object: nil) { note in
            note.userInfo?["token"] as? String == expectedToken
        }
        do { _ = try await store.server!.settings(); XCTFail("expected session_invalid") }
        catch { XCTAssertEqual(error as? APIError, .sessionInvalid) }
        await fulfillment(of: [posted], timeout: 1)

        store.handleSessionInvalid(token: Self.token)
        XCTAssertEqual(store.phase, .auth)
        XCTAssertEqual(store.reloginAccount?.id, mom.id, "sign-in opens with this account filled in")
        XCTAssertNil(SessionVault.token(for: mom.id))
        XCTAssertEqual(SessionVault.token(for: dad.id), Self.otherToken, "other accounts stay signed in")
        XCTAssertEqual(Set(SavedAccounts.all.map(\.id)), [mom.id, dad.id], "the entry stays so the email is remembered")
    }

    /// Business routes answer a revoked session with a plain `unauthorized` today: still a lost session.
    func testUnauthorizedOnABusinessRouteAlsoEndsTheSession() async throws {
        StubProtocol.handler = accountServer()
        let mom = save(42, name: "妈妈", token: Self.token, space: 11)
        let store = AppStore()
        try await store.openAccount(mom)
        StubProtocol.handler = { _ in (401, #"{"code": "unauthorized", "params": {}, "detail": "Missing or invalid API token"}"#) }
        do { _ = try await store.server!.items(); XCTFail("expected a lost session") }
        catch { XCTAssertEqual(error as? APIError, .sessionInvalid) }
        store.handleSessionInvalid(token: Self.token)
        XCTAssertEqual(store.phase, .auth)
        XCTAssertEqual(store.reloginAccount?.id, mom.id)
    }

    func testLoginInvalidIsNotTreatedAsAnExpiredSession() async {
        let posted = expectation(forNotification: APIClient.sessionInvalidNotification, object: nil)
        posted.isInverted = true
        StubProtocol.handler = accountServer()
        _ = try? await AccountSignIn.signIn(serverText: "stub.local", email: "mom@example.com", password: "nope", session: Self.stubSession)
        await fulfillment(of: [posted], timeout: 0.3)
    }

    func testSignOutForgetsTheAccountAndOpensTheNextOne() async throws {
        StubProtocol.handler = accountServer()
        let mom = save(42, name: "妈妈", token: Self.token, space: 11)
        let dad = save(43, name: "爸爸", token: Self.otherToken, space: 12)
        let store = AppStore()
        try await store.openAccount(mom)
        await store.signOut()
        XCTAssertTrue(requests.contains { $0.url?.path == "/api/auth/logout" })
        XCTAssertNil(SessionVault.token(for: mom.id))
        XCTAssertEqual(SavedAccounts.all.map(\.id), [dad.id])
        XCTAssertEqual(store.signedInAccount?.id, dad.id)
    }

    /// 「正在用」的提示（#282）：退出后这个登录不能用了，要在 logout 之前去掉
    func testSigningOutReleasesWhatIsInUseBeforeTheSessionEnds() async throws {
        let (store, _) = try await cookingAsMom()
        await store.signOut()
        let paths = requests.map { "\($0.httpMethod!) \($0.url!.path)" }
        let release = try XCTUnwrap(requests.firstIndex { $0.httpMethod == "DELETE" && $0.url!.path.hasPrefix("/api/stock-holds/") })
        XCTAssertLessThan(release, try XCTUnwrap(paths.firstIndex(of: "POST /api/auth/logout")))
        XCTAssertEqual(requests[release].value(forHTTPHeaderField: "Authorization"), "Bearer \(Self.token)")
        XCTAssertEqual(requests[release].value(forHTTPHeaderField: "X-Space-Id"), "11")
    }

    func testSwitchingAccountsReleasesWhatIsInUse() async throws {
        let (store, dad) = try await cookingAsMom()
        await store.switchAccount(to: dad)
        for _ in 0..<50 where !requests.contains(where: { $0.httpMethod == "DELETE" }) { try await Task.sleep(for: .milliseconds(20)) }
        let release = try XCTUnwrap(requests.first { $0.httpMethod == "DELETE" })
        XCTAssertTrue(release.url!.path.hasPrefix("/api/stock-holds/"))
        XCTAssertEqual(release.value(forHTTPHeaderField: "Authorization"), "Bearer \(Self.token)", "with the old account")
        XCTAssertEqual(store.signedInAccount?.id, dad.id)
    }

    private func cookingAsMom() async throws -> (AppStore, SavedAccount) {
        let server = accountServer()
        StubProtocol.handler = { r in
            let reply = server(r)
            return r.url!.path.hasPrefix("/api/stock-holds/") ? (r.httpMethod == "DELETE" ? (204, "") : (200, "{}")) : reply
        }
        let mom = save(42, name: "妈妈", token: Self.token, space: 11)
        let dad = save(43, name: "爸爸", token: Self.otherToken, space: 12)
        let store = AppStore()
        try await store.openAccount(mom)
        let recipe = RemoteID.uuid(.recipe, 359)
        store.startCookSession(key: CookSession.key(recipe), title: "菜", meal: nil, recipeIDs: [recipe], entryIDs: [nil],
                               deductions: [.init(itemID: RemoteID.uuid(.item, 7), amount: 3, recipeID: recipe)])
        await store.waitForPendingWrites()
        XCTAssertTrue(requests.contains { $0.httpMethod == "PUT" && $0.url!.path.hasPrefix("/api/stock-holds/") })
        return (store, dad)
    }

    func testForcedSessionChangeDiscardsQueuedWrites() async throws {
        let fallback = accountServer()
        StubProtocol.handler = { request in
            let response = fallback(request)
            return request.httpMethod == "DELETE" ? (200, #"{"message": "ok"}"#) : response
        }
        let mom = save(42, name: "妈妈", token: Self.token, space: 11)
        let dad = save(43, name: "爸爸", token: Self.otherToken, space: 12)
        let store = AppStore()
        try await store.openAccount(mom)

        let (started, start) = AsyncStream<Void>.makeStream()
        let (release, resume) = AsyncStream<Void>.makeStream()
        store.enqueue("first") { client, _ in
            try await client.deleteItem(70)
            start.yield(())
            for await _ in release { break }
        }
        for id in [71, 72] {
            store.enqueue("queued") { client, _ in try await client.deleteItem(id) }
        }
        let oldQueue = store.syncChain
        for await _ in started { break }
        store.handleSessionInvalid(token: Self.token)
        try await store.openAccount(dad)
        resume.yield(())
        await oldQueue?.value
        let writes = requests.filter { $0.httpMethod == "DELETE" }
        XCTAssertEqual(writes.map { $0.url?.path }, ["/api/items/70"])
        XCTAssertTrue(writes.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.token)" })
    }

    func testSwitchDrainsAllWritesBeforeOpeningNextAccount() async throws {
        try await exerciseSwitchWhileWriting(fail: false)
    }

    func testFailedWriteDuringSwitchKeepsCurrentAccountUntilNextAttempt() async throws {
        try await exerciseSwitchWhileWriting(fail: true)
    }

    private func exerciseSwitchWhileWriting(fail: Bool) async throws {
        let fallback = accountServer()
        StubProtocol.handler = { request in
            let response = fallback(request)
            if request.httpMethod == "DELETE" {
                return fail ? (500, "{}") : (200, #"{"message": "ok"}"#)
            }
            return response
        }
        let mom = save(42, name: "妈妈", token: Self.token, space: 11)
        let dad = save(43, name: "爸爸", token: Self.otherToken, space: 12)
        let store = AppStore()
        try await store.openAccount(mom)
        requests = []

        let (started, start) = AsyncStream<Void>.makeStream()
        let (release, resume) = AsyncStream<Void>.makeStream()
        store.enqueue("first") { client, _ in
            start.yield(())
            for await _ in release { break }
            try await client.deleteItem(70)
        }
        for id in [71, 72] {
            store.enqueue("queued") { client, _ in try await client.deleteItem(id) }
        }
        let oldQueue = store.syncChain
        for await _ in started { break }
        let switching = Task { await store.switchAccount(to: dad) }
        // 给切换任务一次运行机会，同时保持第一条写入挂起。
        await Task { @MainActor in
            XCTAssertEqual(store.signedInAccount?.id, mom.id)
            resume.yield(())
        }.value
        await switching.value
        await oldQueue?.value

        let writes = requests.filter { $0.httpMethod == "DELETE" }
        XCTAssertEqual(writes.map { $0.url?.path }, ["/api/items/70", "/api/items/71", "/api/items/72"])
        XCTAssertTrue(writes.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.token)" })
        if fail {
            XCTAssertEqual(store.signedInAccount?.id, mom.id)
            XCTAssertNotNil(store.banner)
            await store.switchAccount(to: dad)
        } else {
            let lastWrite = try XCTUnwrap(requests.lastIndex { $0.httpMethod == "DELETE" })
            let firstNextRead = try XCTUnwrap(requests.firstIndex {
                $0.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.otherToken)"
            })
            XCTAssertLessThan(lastWrite, firstNextRead)
        }
        XCTAssertEqual(store.signedInAccount?.id, dad.id)
        XCTAssertNil(store.banner)
    }

    func testOldFailureRetryCannotWriteAfterSwitch() async throws {
        let fallback = accountServer()
        StubProtocol.handler = { request in
            let response = fallback(request)
            return request.httpMethod == "DELETE" ? (500, "{}") : response
        }
        let mom = save(42, name: "妈妈", token: Self.token, space: 11)
        let dad = save(43, name: "爸爸", token: Self.otherToken, space: 12)
        let store = AppStore()
        try await store.openAccount(mom)
        store.enqueue("write") { client, _ in try await client.deleteItem(70) }
        await store.waitForPendingWrites()
        let retry = try XCTUnwrap(store.banner?.retry)
        await store.switchAccount(to: dad)
        XCTAssertNil(store.banner)
        requests = []
        retry()
        await store.waitForPendingWrites()
        XCTAssertTrue(requests.isEmpty)
    }

    func testForgettingOtherAccountLogsOutItsTokenEvenIfServerFails() async throws {
        let fallback = accountServer()
        let logout = expectation(description: "other session logged out")
        StubProtocol.handler = { request in
            let response = fallback(request)
            if request.url?.path == "/api/auth/logout" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(Self.otherToken)")
                logout.fulfill()
                return (500, "{}")
            }
            return response
        }
        let mom = save(42, name: "妈妈", token: Self.token, space: 11)
        let dad = save(43, name: "爸爸", token: Self.otherToken, space: 12)
        let store = AppStore()
        try await store.openAccount(mom)
        store.forgetAccount(dad)
        XCTAssertEqual(SavedAccounts.all.map(\.id), [mom.id])
        XCTAssertNil(SessionVault.token(for: dad.id))
        await fulfillment(of: [logout], timeout: 2)
        XCTAssertEqual(store.signedInAccount?.id, mom.id)
        XCTAssertNil(store.banner)
    }
}
