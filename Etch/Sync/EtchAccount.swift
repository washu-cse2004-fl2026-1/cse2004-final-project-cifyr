import AuthenticationServices
import SwiftUI
import CryptoKit
import Foundation
import OSLog
import UIKit

// The writer's Etch account: signed in with Google, kept as an Etch session token in the Keychain. Google's own
// sign-in page runs in the system's web sheet (no Google SDK); the ID token it returns is traded at Etch's server
// for a session, which every sync request carries.
struct EtchAccountConfig: Equatable, Sendable {
    let googleClientID: String
    let syncURL: URL

    // The iOS client's redirect: its ID reversed, which Google accepts without a client secret (PKCE instead).
    var redirectScheme: String { googleClientID.split(separator: ".").reversed().joined(separator: ".") }
    var redirectURI: String { "\(redirectScheme):/oauth2redirect" }

    // From Info.plist (Config/Etch-Info.plist); nil when this build has no Google client yet.
    static func fromBundle(_ bundle: Bundle = .main) -> EtchAccountConfig? {
        guard let client = bundle.object(forInfoDictionaryKey: "EtchGoogleClientID") as? String,
              client.hasSuffix(".apps.googleusercontent.com"),
              let url = (bundle.object(forInfoDictionaryKey: "EtchSyncURL") as? String).flatMap(URL.init(string:)) else { return nil }
        return EtchAccountConfig(googleClientID: client, syncURL: url)
    }
}

struct EtchSession: Codable, Equatable, Sendable {
    let token: String
    let userID: String
    let email: String?

    // When the server stops taking this session: its token's exp claim. Read for renewing; the server checks it.
    var expiresAt: Date? {
        let parts = token.split(separator: ".")
        guard parts.count == 3, let data = Data(base64URLEncoded: String(parts[1])),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = claims["exp"] as? Double else { return nil }
        return Date(timeIntervalSince1970: exp)
    }
}

enum EtchAccountError: Error, LocalizedError, Equatable {
    case notConfigured
    case cancelled
    case googleRefused(String)
    case serverRefused(status: Int, message: String)
    case unreachable(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: "Google sign-in isn't set up in this build yet."
        case .cancelled: "Sign-in was cancelled."
        case .googleRefused(let message): "Google didn't sign you in: \(message)"
        case .serverRefused(let status, let message): "Etch's server refused the sign-in (HTTP \(status)): \(message)"
        case .unreachable(let message): "Couldn't reach the sign-in service: \(message)"
        case .unreadable(let what): "An unreadable reply came back from \(what)."
        }
    }
}

enum GoogleSignIn {
    static let authorizeURL = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "account")

    struct PKCE: Equatable {
        let verifier: String
        let challenge: String

        static func make() -> PKCE {
            var bytes = [UInt8](repeating: 0, count: 32)
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            return PKCE(verifier: Data(bytes).base64URLEncoded)
        }

        init(verifier: String) {
            self.verifier = verifier
            challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded
        }
    }

    static func authorizationURL(config: EtchAccountConfig, pkce: PKCE, state: String) -> URL {
        var components = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: config.googleClientID),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid email"),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "prompt", value: "select_account"),
        ]
        return components.url!
    }

    // The authorization code from Google's redirect, once its state matches the one sent.
    static func code(from callback: URL, state: String) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") { throw EtchAccountError.googleRefused(error) }
        guard value("state") == state else { throw EtchAccountError.googleRefused("the reply was for another sign-in") }
        guard let code = value("code"), !code.isEmpty else { throw EtchAccountError.unreadable("Google's redirect") }
        return code
    }

    static func tokenRequest(code: String, pkce: PKCE, config: EtchAccountConfig) -> URLRequest {
        var request = URLRequest(url: tokenURL, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "content-type")
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "client_id", value: config.googleClientID),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "code_verifier", value: pkce.verifier),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "redirect_uri", value: config.redirectURI),
        ]
        request.httpBody = Data((form.percentEncodedQuery ?? "").utf8)
        return request
    }

    // Google's ID token for the code, then Etch's session for that.
    static func session(code: String, pkce: PKCE, config: EtchAccountConfig, urlSession: URLSession = .shared) async throws -> EtchSession {
        struct TokenReply: Decodable { let id_token: String?; let error: String?; let error_description: String? }
        let (tokenData, tokenResponse) = try await fetch(tokenRequest(code: code, pkce: pkce, config: config), urlSession, "Google")
        guard let reply = try? JSONDecoder().decode(TokenReply.self, from: tokenData) else { throw EtchAccountError.unreadable("Google") }
        guard tokenResponse.statusCode == 200, let idToken = reply.id_token else {
            throw EtchAccountError.googleRefused(reply.error_description ?? reply.error ?? "HTTP \(tokenResponse.statusCode)")
        }
        var request = URLRequest(url: config.syncURL.appending(path: "v1/auth/google"), timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONEncoder().encode(["identityToken": idToken])
        struct SessionReply: Decodable { let token: String?; let userID: String?; let error: String? }
        let (data, response) = try await fetch(request, urlSession, "Etch's server")
        guard let session = try? JSONDecoder().decode(SessionReply.self, from: data) else { throw EtchAccountError.unreadable("Etch's server") }
        guard response.statusCode == 200, let token = session.token, let userID = session.userID else {
            throw EtchAccountError.serverRefused(status: response.statusCode, message: session.error ?? "no session")
        }
        logger.info("Signed in to Etch as \(userID, privacy: .private)")
        return EtchSession(token: token, userID: userID, email: email(in: idToken))
    }

    // For showing which account is signed in; the server, not this, checks the token.
    static func email(in idToken: String) -> String? {
        let parts = idToken.split(separator: ".")
        guard parts.count == 3, let data = Data(base64URLEncoded: String(parts[1])),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return claims["email"] as? String
    }

    private static func fetch(_ request: URLRequest, _ session: URLSession, _ what: String) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw EtchAccountError.unreadable(what) }
            logger.info("\(what, privacy: .public) answered HTTP \(http.statusCode) to the sign-in")
            return (data, http)
        } catch let error as URLError {
            logger.error("Sign-in couldn't reach \(what, privacy: .public): URLError \(error.code.rawValue)")
            throw EtchAccountError.unreachable("\(what): \(error.localizedDescription)")
        }
    }
}

@MainActor
final class EtchAccount: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    nonisolated static let sessionStore = MathKeyStore(service: "com.cadenwarren.etch.account", account: "session")
    private let logger = Logger(subsystem: "com.cadenwarren.etch", category: "account")

    @Published private(set) var session: EtchSession?
    @Published private(set) var isSigningIn = false
    @Published private(set) var problem: String?
    // The server turned the saved session away (it expired): the app asks the writer to sign in again.
    @Published var needsSignIn = false

    // Sessions last 60 days; one with less than this left is renewed on the next sync.
    static let renewWithin: TimeInterval = 30 * 24 * 60 * 60

    let config: EtchAccountConfig?
    private let store: MathKeyStore
    var onChange: (EtchSession?) -> Void = { _ in }

    init(config: EtchAccountConfig? = .fromBundle(), store: MathKeyStore = EtchAccount.sessionStore) {
        self.config = config
        self.store = store
        super.init()
        session = Self.load(store)
    }

    static func load(_ store: MathKeyStore = sessionStore) -> EtchSession? {
        guard let text = try? store.load() else { return nil }
        return try? JSONDecoder().decode(EtchSession.self, from: Data(text.utf8))
    }

    // For the sync remote, on any thread: read fresh each request so signing out stops sync at once.
    nonisolated static func currentToken(_ store: MathKeyStore = sessionStore) -> String? {
        guard let text = try? store.load() else { return nil }
        return (try? JSONDecoder().decode(EtchSession.self, from: Data(text.utf8)))?.token
    }

    func signIn() {
        guard !isSigningIn else { return }
        guard let config else {
            problem = EtchAccountError.notConfigured.localizedDescription
            return
        }
        isSigningIn = true
        problem = nil
        let pkce = GoogleSignIn.PKCE.make(), state = UUID().uuidString
        let url = GoogleSignIn.authorizationURL(config: config, pkce: pkce, state: state)
        logger.info("Opening Google sign-in")
        let web = ASWebAuthenticationSession(url: url, callback: .customScheme(config.redirectScheme)) { [weak self] callback, error in
            Task { @MainActor in
                guard let self else { return }
                do {
                    if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin { throw EtchAccountError.cancelled }
                    if let error { throw EtchAccountError.unreachable(error.localizedDescription) }
                    guard let callback else { throw EtchAccountError.unreadable("Google's redirect") }
                    let code = try GoogleSignIn.code(from: callback, state: state)
                    try self.save(try await GoogleSignIn.session(code: code, pkce: pkce, config: config))
                } catch EtchAccountError.cancelled {
                    self.logger.info("Google sign-in cancelled")
                } catch {
                    self.logger.error("Sign-in failed: \(error.localizedDescription, privacy: .public)")
                    self.problem = error.localizedDescription
                }
                self.isSigningIn = false
            }
        }
        web.presentationContextProvider = self
        web.prefersEphemeralWebBrowserSession = false
        if !web.start() {
            isSigningIn = false
            problem = "Couldn't open Google's sign-in page."
        }
    }

    func save(_ session: EtchSession) throws {
        try store.save(String(decoding: try JSONEncoder().encode(session), as: UTF8.self))
        self.session = session
        needsSignIn = false
        onChange(session)
    }

    // Trades the session for a fresh one once it's within `renewWithin` of expiring; an expired one asks for sign-in.
    func renewIfNeeded(urlSession: URLSession = .shared, now: Date = .now) async {
        guard let session, let config, let expires = session.expiresAt, expires.timeIntervalSince(now) < Self.renewWithin else { return }
        logger.info("Etch session expires \(expires.formatted(), privacy: .public); renewing it")
        var request = URLRequest(url: config.syncURL.appending(path: "v1/auth/renew"), timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("Bearer \(session.token)", forHTTPHeaderField: "authorization")
        do {
            let (data, response) = try await urlSession.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            if status == 401 {
                sessionRejected()
                return
            }
            struct Renewed: Decodable { let token: String; let userID: String }
            guard status == 200, let renewed = try? JSONDecoder().decode(Renewed.self, from: data) else {
                logger.error("Renewing the session got HTTP \(status); trying again next sync")
                return
            }
            // Signed out, or into another account, while the request was out: the renewal is for a session that's gone.
            guard self.session?.token == session.token else {
                logger.notice("The session changed while it was being renewed; dropping the renewal")
                return
            }
            try save(EtchSession(token: renewed.token, userID: renewed.userID, email: session.email))
            logger.info("Renewed the Etch session")
        } catch {
            logger.notice("Couldn't renew the session (\(error.localizedDescription, privacy: .public)); trying again next sync")
        }
    }

    // The server refused the saved session: sync stops until the writer signs in again, and the app asks them to.
    func sessionRejected() {
        guard session != nil, !needsSignIn else { return }
        logger.notice("Etch's server refused the saved session; asking the writer to sign in again")
        needsSignIn = true
    }

    func signOut() {
        do {
            try store.delete()
        } catch {
            // Left in the keychain, the next launch would load it and turn sync back on; said rather than hidden.
            logger.error("Couldn't remove the saved session: \(error.localizedDescription, privacy: .public)")
            problem = "Signed out here, but the saved sign-in couldn't be removed; sign out again after a restart."
            session = nil
            needsSignIn = false
            onChange(nil)
            return
        }
        session = nil
        needsSignIn = false
        problem = nil
        onChange(nil)
        logger.info("Signed out of Etch")
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }
}

extension Data {
    var base64URLEncoded: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLEncoded text: String) {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }
}

// Asked for on the iPad: when sync's sign-in has run out, the app says so and offers to sign in again, wherever the
// writer is, rather than syncing quietly stopping.
struct SyncSignInPrompt: ViewModifier {
    let account: EtchAccount?

    func body(content: Content) -> some View {
        if let account {
            content.modifier(Prompt(account: account))
        } else {
            content
        }
    }

    private struct Prompt: ViewModifier {
        @ObservedObject var account: EtchAccount

        func body(content: Content) -> some View {
            content.alert("Sign in to keep syncing", isPresented: $account.needsSignIn) {
                Button("Sign in with Google") { account.signIn() }
                Button("Later", role: .cancel) {}
            } message: {
                Text("Your Etch sign-in ran out, so your notebooks aren't syncing. They're safe on this iPad; sign in to pick up where you left off.")
            }
        }
    }
}
