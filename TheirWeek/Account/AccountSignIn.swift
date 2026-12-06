import AuthenticationServices
import CryptoKit
import GoogleSignIn
import Observation
import UIKit

struct GoogleAccountConfiguration {
    let clientID: String
    let serverClientID: String
    let callbackScheme: String

    static var installed: Self? { Self(info: Bundle.main.infoDictionary ?? [:]) }

    init?(info: [String: Any]) {
        guard let clientID = Self.clientID(info["GIDClientID"]),
              let serverClientID = Self.clientID(info["GIDServerClientID"]), clientID != serverClientID,
              let urlTypes = info["CFBundleURLTypes"] as? [[String: Any]] else { return nil }
        let scheme = clientID.split(separator: ".").reversed().joined(separator: ".")
        guard urlTypes.contains(where: { ($0["CFBundleURLSchemes"] as? [String])?.contains(scheme) == true }) else {
            return nil
        }
        self.clientID = clientID
        self.serverClientID = serverClientID
        callbackScheme = scheme
    }

    private static func clientID(_ value: Any?) -> String? {
        let suffix = ".apps.googleusercontent.com"
        guard let value = value as? String, value.hasSuffix(suffix) else { return nil }
        let stem = value.dropLast(suffix.count)
        guard !stem.isEmpty, stem.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            return nil
        }
        return value
    }
}

enum AccountProvider: String {
    case apple = "Apple"
    case google = "Google"
}

@MainActor @Observable
final class AccountSignIn: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private(set) var isBusy = false
    private(set) var errorMessage: String?
    @ObservationIgnored private var attempt: UUID?
    @ObservationIgnored private var nonce: String?
    @ObservationIgnored private var exchange: Task<Void, Never>?
    // The SDK owns one interactive presentation process-wide, including while a canceled route unwinds.
    private static var presentingGoogle = false
    @ObservationIgnored private var appleController: ASAuthorizationController?
    @ObservationIgnored private var appleWindow: ASPresentationAnchor?
    @ObservationIgnored private weak var owner: AppStore?

    private func begin(in store: AppStore) -> UUID? {
        guard !isBusy, let id = store.beginAccountAuthorization() else { return nil }
        owner = store
        attempt = id
        isBusy = true
        errorMessage = nil
        return id
    }

    func startApple(in store: AppStore, window: UIWindow?) {
        start(.apple, in: store, window: window)
    }

    func startGoogle(in store: AppStore, forDeletion: (() -> Void)? = nil) {
        start(.google, in: store, forDeletion: forDeletion)
    }

    private func start(_ provider: AccountProvider, in store: AppStore, window: UIWindow? = nil,
                       forDeletion: (() -> Void)? = nil) {
        #if DEBUG && targetEnvironment(simulator)
        if store.simulatesAccountSignIn { simulate(in: store); return }
        #endif
        let google = provider == .google ? GoogleAccountConfiguration.installed : nil
        guard let backend = store.backend, provider != .google || google != nil else {
            errorMessage = "\(provider.rawValue) sign-in is unavailable in this build."
            return
        }
        guard let id = begin(in: store) else { return }
        exchange = Task {
            do {
                // Read current Supabase Auth settings on tap, so dashboard changes take effect on retry.
                let enabled = try await backend.isSignInEnabled(for: provider)
                try Task.checkCancellation()
                guard enabled else {
                    throw WeekError("\(provider.rawValue) sign-in isn’t enabled for this service.")
                }
                switch provider {
                case .apple:
                    guard let window else { throw ASAuthorizationError(.notInteractive) }
                    presentApple(attempt: id, in: window)
                case .google:
                    guard let google else { throw CancellationError() }
                    let secret = UUID().uuidString + UUID().uuidString
                    let tokens = try await googleTokens(configuration: google, nonce: secret)
                    try Task.checkCancellation()
                    var session = try await backend.googleSession(idToken: tokens.id, accessToken: tokens.access, nonce: secret)
                    session.providerName = tokens.name
                    do {
                        if let forDeletion {
                            try await store.deleteAfterReauthentication(session, attempt: id)
                            forDeletion()
                        } else {
                            try store.acceptAccountSession(session, attempt: id)
                        }
                    } catch {
                        // A route change or wrong account must also retire the newly issued remote session.
                        Task { await backend.discardSession(session) }
                        throw error
                    }
                    finish(id)
                }
            } catch { finish(id, error: error) }
        }
    }

    private func googleTokens(configuration: GoogleAccountConfiguration, nonce: String) async throws -> (id: String, access: String, name: PersonNameInput?) {
        guard !Self.presentingGoogle else { throw WeekError("Close the current Google sign-in and try again.") }
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.keyWindow
        guard var presenter = window?.rootViewController else { throw ASAuthorizationError(.notInteractive) }
        while let presented = presenter.presentedViewController { presenter = presented }

        let sdk = GIDSignIn.sharedInstance
        sdk.configuration = GIDConfiguration(clientID: configuration.clientID, serverClientID: configuration.serverClientID)
        Self.presentingGoogle = true
        defer {
            // Supabase owns the app session. Release the SDK's separate credentials after this exchange.
            sdk.signOut()
            Self.presentingGoogle = false
        }
        let result = try await sdk.signIn(withPresenting: presenter, hint: nil, additionalScopes: nil, nonce: Self.hashNonce(nonce))
        guard let idToken = result.user.idToken?.tokenString, !idToken.isEmpty,
              !result.user.accessToken.tokenString.isEmpty else { throw URLError(.badServerResponse) }
        let profile = result.user.profile
        return (idToken, result.user.accessToken.tokenString,
                PersonNameInput.providerName(givenName: profile?.givenName, familyName: profile?.familyName))
    }

    private static func hashNonce(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func presentApple(attempt: UUID, in window: UIWindow) {
        let secret = UUID().uuidString + UUID().uuidString
        nonce = secret
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = [.fullName, .email]
        request.state = attempt.uuidString
        request.nonce = Self.hashNonce(secret)
        let controller = ASAuthorizationController(authorizationRequests: [request])
        appleWindow = window
        appleController = controller
        controller.presentationContextProvider = self
        controller.delegate = self
        controller.performRequests()
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        appleWindow ?? ASPresentationAnchor()
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        guard appleController === controller, let id = attempt, let nonce, let store = owner else { return }
        appleController = nil
        appleWindow = nil
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              credential.state == id.uuidString,
              let token = credential.identityToken.flatMap({ String(data: $0, encoding: .utf8) }),
              let code = credential.authorizationCode.flatMap({ String(data: $0, encoding: .utf8) }),
              let backend = store.backend else {
            finish(id, error: URLError(.badServerResponse))
            return
        }
        let name = PersonNameInput.providerName(givenName: credential.fullName?.givenName,
                                                familyName: credential.fullName?.familyName)
        exchange = Task {
            do {
                var session = try await backend.appleSession(token: token, nonce: nonce, code: code)
                session.providerName = name
                do {
                    try store.acceptAccountSession(session, attempt: id)
                } catch {
                    Task { await backend.discardSession(session) }
                    throw error
                }
                finish(id)
            } catch { finish(id, error: error) }
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        guard appleController === controller, let id = attempt else { return }
        finish(id, error: error)
    }

    #if DEBUG && targetEnvironment(simulator)
    private func simulate(in store: AppStore) {
        guard let id = begin(in: store) else { return }
        exchange = Task {
            do {
                let delayed = ProcessInfo.processInfo.environment["TW_TEST_DELAY_SIGN_IN"] == "1"
                try await Task.sleep(for: delayed ? .seconds(8) : .milliseconds(750))
                try store.acceptSimulatedAccount(attempt: id)
                finish(id)
            } catch { finish(id, error: error) }
        }
    }
    #endif

    static func message(for error: Error?) -> String? {
        guard let error, !(error is CancellationError),
              (error as? ASAuthorizationError)?.code != .canceled,
              (error as? GIDSignInError)?.code != .canceled else { return nil }
        if let setupError = error as? AppleSignInSetupError { return setupError.errorDescription }
        if let accountError = error as? WeekError { return accountError.message }

        let cause = (error as NSError).userInfo[NSUnderlyingErrorKey] as? URLError
        switch (error as? URLError ?? cause)?.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff,
             .dnsLookupFailed, .cannotFindHost, .cannotConnectToHost, .timedOut:
            return "Check your internet connection and try again."
        default:
            return "Sign-in didn’t finish. Try again."
        }
    }

    private func finish(_ id: UUID, error: Error? = nil) {
        guard attempt == id else { return }
        errorMessage = Self.message(for: error)
        owner?.endAccountAuthorization(id)
        appleController = nil
        appleWindow = nil
        exchange = nil
        attempt = nil
        nonce = nil
        isBusy = false
    }

    func cancel() {
        guard let id = attempt else { return }
        exchange?.cancel()
        appleController?.cancel()
        finish(id)
    }
}
