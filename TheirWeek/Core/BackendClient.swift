import Foundation
import Security
import CryptoKit

struct AuthSession: Codable {
    struct User: Codable {
        let id: String
        var email: String?
    }
    let access_token: String
    let refresh_token: String
    let expires_at: Double
    let user: User
    // Older Keychain sessions predate Google account login.
    var signInProvider: String?
    // Apple may supply these components only once. Persist them with the verified user's session.
    var providerName: PersonNameInput?
}

struct BackendError: LocalizedError {
    let status: Int
    let message: String
    var retryAt: Date? = nil
    var errorDescription: String? {
        guard let retryAt else { return message }
        return "\(message) Try again after \(retryAt.formatted(date: .abbreviated, time: .shortened))."
    }
}

struct AccountProviderSettings: Decodable {
    private struct External: Decodable {
        let apple: Bool?
        let google: Bool?
    }
    private let external: External

    func isEnabled(_ provider: AccountProvider) -> Bool {
        (provider == .apple ? external.apple : external.google) ?? false
    }
}

struct AppleSignInSetupError: LocalizedError {
    var errorDescription: String? { "Apple sign-in hasn’t been configured on this service." }
}

enum SecureSession {
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "TheirWeek.Auth",
         kSecAttrAccount as String: Bundle.main.object(forInfoDictionaryKey: "SupabaseHost") as? String ?? "local"]
    }
    static func read() -> AuthSession? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(AuthSession.self, from: data)
    }
    static func write(_ session: AuthSession) throws {
        let data = try JSONEncoder().encode(session)
        let changes = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as [String: Any]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(changes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw WeekError("Unlock the iPhone and try signing in again.") }
    }
    static func clear() { SecItemDelete(query as CFDictionary) }
}

actor BackendClient {
    nonisolated let accountEmail: String?
    nonisolated let base: URL
    nonisolated let key: String
    private let transport: URLSession
    private var session: AuthSession?
    private var generation = 0
    private var refresh: Task<AuthSession, Error>?

    init?(bundle: Bundle = .main, restoredSession: AuthSession? = SecureSession.read(), transport: URLSession? = nil) {
        guard let host = bundle.object(forInfoDictionaryKey: "SupabaseHost") as? String, !host.isEmpty,
              !host.contains("/"), let url = URL(string: "https://"+host), url.host == host,
              let key = bundle.object(forInfoDictionaryKey: "SupabasePublishableKey") as? String, !key.isEmpty else { return nil }
        accountEmail = restoredSession?.user.email
        self.base = url
        self.key = key
        self.transport = transport ?? Self.makeTransport()
        self.session = restoredSession
    }

    init(connectedTo previous: BackendClient, session: AuthSession) {
        accountEmail = session.user.email
        base = previous.base
        key = previous.key
        transport = Self.makeTransport()
        self.session = session
    }

    private static func makeTransport() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }

    #if THEIRWEEK_POSTGREST_INTEGRATION && DEBUG && targetEnvironment(simulator)
    init(fixtureURL: URL, authenticatedUser: String, accessToken: String) throws {
        guard fixtureURL.scheme == "http", fixtureURL.host == "127.0.0.1",
              fixtureURL.user == nil, fixtureURL.password == nil, fixtureURL.port != nil,
              UUID(uuidString: authenticatedUser) != nil, !accessToken.isEmpty
        else { throw WeekError("Invalid local integration fixture.") }
        accountEmail = nil
        base = fixtureURL
        key = "local-fixture"
        transport = Self.makeTransport()
        session = AuthSession(access_token: accessToken, refresh_token: "", expires_at: Date().timeIntervalSince1970 + 900,
                              user: .init(id: authenticatedUser))
    }
    #endif

    func isSignInEnabled(for provider: AccountProvider) async throws -> Bool {
        let data = try await transfer("/auth/v1/settings", method: "GET", body: nil, token: nil)
        return try JSONDecoder().decode(AccountProviderSettings.self, from: data).isEnabled(provider)
    }

    func appleSession(token: String, nonce: String, code: String, expectedUser: String? = nil) async throws -> AuthSession {
        let data = try await transfer("/auth/v1/token?grant_type=id_token", method: "POST", body: JSONEncoder().encode(["provider": "apple", "id_token": token, "nonce": nonce]), token: nil)
        var authenticated = try JSONDecoder().decode(AuthSession.self, from: data)
        do {
            if let expectedUser, authenticated.user.id != expectedUser { throw WeekError("Verify with the Apple account linked to this TheirWeek account.") }
            try Task.checkCancellation()
            let proof = try JSONEncoder().encode(["code": code])
            _ = try await transfer("/functions/v1/apple-authorization", method:"POST", body:proof, token:authenticated.access_token)
            try Task.checkCancellation()
        } catch {
            _ = try? await transfer("/auth/v1/logout?scope=local", method:"POST", body:nil, token:authenticated.access_token)
            if (error as? BackendError)?.status == 404 { throw AppleSignInSetupError() }
            throw error
        }
        authenticated.signInProvider = "apple"
        return authenticated
    }

    func googleSession(idToken: String, accessToken: String, nonce: String) async throws -> AuthSession {
        let body = try JSONEncoder().encode(["provider": "google", "id_token": idToken, "access_token": accessToken, "nonce": nonce])
        let data = try await transfer("/auth/v1/token?grant_type=id_token", method: "POST", body: body, token: nil)
        var authenticated = try JSONDecoder().decode(AuthSession.self, from: data)
        authenticated.signInProvider = "google"
        return authenticated
    }

    func discardSession(_ uncommitted: AuthSession) async {
        _ = try? await transfer("/auth/v1/logout?scope=local", method: "POST", body: nil, token: uncommitted.access_token)
    }

    func accessToken() async throws -> String {
        guard let current = session else { throw BackendError(status: 401, message: "Sign in to access the family.") }
        if current.expires_at > Date().timeIntervalSince1970 + 60 { return current.access_token }
        if let refresh { return try await refresh.value.access_token }
        let original = generation
        let job = Task<AuthSession, Error> {
            let data = try await self.transfer("/auth/v1/token?grant_type=refresh_token", method: "POST", body: JSONSerialization.data(withJSONObject: ["refresh_token":current.refresh_token]), token: nil)
            var updated = try JSONDecoder().decode(AuthSession.self, from: data)
            updated.signInProvider = current.signInProvider
            guard original == self.generation, updated.user.id == current.user.id else { throw CancellationError() }
            updated.providerName = current.providerName
            try SecureSession.write(updated)
            self.session = updated
            return updated
        }
        refresh = job
        defer { if original == generation { refresh = nil } }
        return try await job.value.access_token
    }

    func request(_ path: String, method: String = "GET", body: Data? = nil, contentType: String = "application/json",
                 for expectedUserID: String? = nil) async throws -> Data {
        let trace = WeekPerformance.signposts
        let interval = trace.beginInterval("Authenticated request", id: trace.makeSignpostID())
        defer { trace.endInterval("Authenticated request", interval) }
        let started = generation
        let token = try await accessToken()
        if let expectedUserID {
            guard started == generation, session?.user.id == expectedUserID else { throw PhotoFailure.sessionChanged }
        }
        return try await transfer(path, method: method, body: body, token: token, contentType: contentType)
    }

    func upload(_ path: String, file: URL, contentType: String) async throws {
        let relative = path.hasPrefix("/") ? path : "/" + path
        guard let url = URL(string:base.absoluteString + relative), url.host == base.host else { throw WeekError("Invalid upload address.") }
        var req = URLRequest(url:url)
        req.httpMethod = "POST"
        req.setValue(key,forHTTPHeaderField:"apikey")
        req.setValue("Bearer " + (try await accessToken()),forHTTPHeaderField:"Authorization")
        req.setValue(contentType,forHTTPHeaderField:"Content-Type")
        let (_, response) = try await transport.upload(for:req,fromFile:file)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw BackendError(status:(response as? HTTPURLResponse)?.statusCode ?? 500,message:"The upload did not finish. Retry to continue.")
        }
    }

    private func transfer(_ path: String, method: String, body: Data?, token: String?, contentType: String = "application/json") async throws -> Data {
        let relative = path.hasPrefix("/") ? path : "/" + path
        guard let url = URL(string: base.absoluteString + relative), url.host == base.host else { throw WeekError("Invalid service address.") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.httpBody = body
        req.setValue(key, forHTTPHeaderField: "apikey")
        req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await transport.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw WeekError("Service unavailable.") }
        guard (200..<300).contains(http.statusCode) else {
            let details = (try? JSONSerialization.jsonObject(with: data)) as? [String:Any]
            let error = (details?["message"] ?? details?["msg"] ?? details?["error_description"] ?? details?["error"]) as? String
            struct RetryInfo: Decodable { let retry_at: Date? }
            let retryAt = (try? JSONDecoder.familyDecoder().decode(RetryInfo.self, from: data))?.retry_at
            throw BackendError(status: http.statusCode, message: error ?? "The service could not complete this request. Please try again.", retryAt: retryAt)
        }
        return data
    }

    func signOut(installation: String? = nil) async {
        let old = session
        generation += 1
        refresh?.cancel()
        refresh = nil
        session = nil
        SecureSession.clear()
        if let old {
            if let installation, let body = try? JSONEncoder().encode(["p_installation":installation]) {
                _ = try? await transfer("/rest/v1/rpc/unregister_installation", method:"POST", body:body, token:old.access_token)
            }
            _ = try? await transfer("/auth/v1/logout?scope=local", method:"POST", body:nil, token:old.access_token)
        }
    }
}
