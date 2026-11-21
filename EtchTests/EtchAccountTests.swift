import Foundation
import Testing
@testable import Etch

// Signing in with Google from the iPad: the page asked for, the code read back, Google's ID token traded at Etch's
// server for a session kept in the Keychain, and sync following the account. Google and the server are stand-ins.
final class FakeSignInServices: URLProtocol {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var googleReply: (Int, String) = (200, "")
    nonisolated(unsafe) static var serverReply: (Int, String) = (200, #"{"token":"etch-session","userID":"google.42"}"#)
    // How long the server takes to answer, so a test can act while a request is out.
    nonisolated(unsafe) static var serverDelay: TimeInterval = 0

    override class func canInit(with request: URLRequest) -> Bool {
        ["oauth2.googleapis.com", "sync.etch.test"].contains(request.url?.host)
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var request = request
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
            while stream.hasBytesAvailable { let n = stream.read(buffer, maxLength: 4096); if n <= 0 { break }; data.append(buffer, count: n) }
            buffer.deallocate()
            request.httpBody = data
        }
        Self.requests.append(request)
        let (status, body) = request.url?.host == "oauth2.googleapis.com" ? Self.googleReply : Self.serverReply
        let delay = request.url?.host == "sync.etch.test" ? Self.serverDelay : 0
        let reply = { [self] in
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        if delay > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: reply) } else { reply() }
    }
}

@Suite(.serialized)
@MainActor
struct EtchAccountTests {
    private let config = EtchAccountConfig(googleClientID: "123-abc.apps.googleusercontent.com", syncURL: URL(string: "https://sync.etch.test")!)

    private var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeSignInServices.self]
        return URLSession(configuration: configuration)
    }

    private static func idToken(email: String) -> String {
        let claims = Data(#"{"iss":"https://accounts.google.com","sub":"42","email":"\#(email)"}"#.utf8).base64URLEncoded
        return "eyJhbGciOiJSUzI1NiJ9.\(claims).c2lnbmF0dXJl"
    }

    @Test func theRedirectIsTheClientIDReversed() {
        #expect(config.redirectScheme == "com.googleusercontent.apps.123-abc")
        #expect(config.redirectURI == "com.googleusercontent.apps.123-abc:/oauth2redirect")
    }

    @Test func pkceMatchesTheStandardsExample() {
        // The challenge is base64url(SHA-256(verifier)) without padding; this value is from Python's hashlib.
        let pkce = GoogleSignIn.PKCE(verifier: "dBjftJeZ4CVP-mJ92K27uhbUJU1p1r_wW1gFWFOEjXk")
        #expect(pkce.challenge == "ngF5GsXcbwljx6u133FFr3Xht9xooA_DuaX_3QwODtc")
        #expect(GoogleSignIn.PKCE.make() != GoogleSignIn.PKCE.make())
    }

    @Test func theSignInPageAsksForTheIDTokenWithPKCE() throws {
        let pkce = GoogleSignIn.PKCE(verifier: "verifier-123")
        let url = GoogleSignIn.authorizationURL(config: config, pkce: pkce, state: "state-1")
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(url.host == "accounts.google.com")
        #expect(items["client_id"] == config.googleClientID && items["redirect_uri"] == config.redirectURI)
        #expect(items["code_challenge"] == pkce.challenge && items["code_challenge_method"] == "S256")
        #expect(items["scope"] == "openid email" && items["state"] == "state-1" && items["response_type"] == "code")
    }

    @Test func theCodeComesBackOnlyForThisSignIn() throws {
        let ok = URL(string: "com.googleusercontent.apps.123-abc:/oauth2redirect?state=s1&code=the-code")!
        #expect(try GoogleSignIn.code(from: ok, state: "s1") == "the-code")
        #expect(throws: EtchAccountError.googleRefused("the reply was for another sign-in")) { try GoogleSignIn.code(from: ok, state: "s2") }
        let denied = URL(string: "com.googleusercontent.apps.123-abc:/oauth2redirect?state=s1&error=access_denied")!
        #expect(throws: EtchAccountError.googleRefused("access_denied")) { try GoogleSignIn.code(from: denied, state: "s1") }
    }

    @Test func googlesTokenBecomesAnEtchSession() async throws {
        FakeSignInServices.requests = []
        FakeSignInServices.googleReply = (200, #"{"id_token":"\#(Self.idToken(email: "writer@gmail.com"))","access_token":"x"}"#)
        FakeSignInServices.serverReply = (200, #"{"token":"etch-session","userID":"google.42"}"#)
        let pkce = GoogleSignIn.PKCE(verifier: "verifier-123")
        let result = try await GoogleSignIn.session(code: "the-code", pkce: pkce, config: config, urlSession: session)
        #expect(result == EtchSession(token: "etch-session", userID: "google.42", email: "writer@gmail.com"))

        let exchange = try #require(FakeSignInServices.requests.first)
        let form = String(decoding: exchange.httpBody ?? Data(), as: UTF8.self)
        #expect(form.contains("code_verifier=verifier-123") && form.contains("code=the-code") && !form.contains("client_secret"))
        let trade = try #require(FakeSignInServices.requests.last)
        #expect(trade.url?.path == "/v1/auth/google")
        #expect(String(decoding: trade.httpBody ?? Data(), as: UTF8.self).contains("identityToken"))
    }

    @Test func aRefusalSaysWhoRefused() async {
        FakeSignInServices.googleReply = (400, #"{"error":"invalid_grant","error_description":"Bad code"}"#)
        await #expect(throws: EtchAccountError.googleRefused("Bad code")) {
            try await GoogleSignIn.session(code: "c", pkce: .make(), config: config, urlSession: session)
        }
        FakeSignInServices.googleReply = (200, #"{"id_token":"\#(Self.idToken(email: "w@x.com"))"}"#)
        FakeSignInServices.serverReply = (401, #"{"error":"The Google token is for x, not this app"}"#)
        await #expect(throws: EtchAccountError.serverRefused(status: 401, message: "The Google token is for x, not this app")) {
            try await GoogleSignIn.session(code: "c", pkce: .make(), config: config, urlSession: session)
        }
    }

    @Test func syncFollowsTheAccount() throws {
        let store = MathKeyStore(service: "com.cadenwarren.etch.account-tests.\(UUID().uuidString)")
        defer { try? store.delete() }
        let account = EtchAccount(config: config, store: store)
        let defaults = try #require(UserDefaults(suiteName: "EtchAccountTests-\(UUID().uuidString)"))
        let controller = SyncController(engine: nil, defaults: defaults, account: account)
        #expect(!controller.isEnabled, "signed out, sync is off")

        try account.save(EtchSession(token: "t", userID: "google.42", email: "w@gmail.com"))
        #expect(controller.isEnabled, "signing in turns it on")
        #expect(EtchAccount.currentToken(store) == "t")
        #expect(EtchAccount(config: config, store: store).session?.email == "w@gmail.com", "kept in the Keychain across launches")

        account.signOut()
        #expect(!controller.isEnabled)
        #expect(EtchAccount.currentToken(store) == nil, "the sync remote stops sending a token at once")
    }

    private static func token(expiringIn days: Double) -> String {
        let claims = Data(#"{"sub":"google.42","exp":\#(Date().timeIntervalSince1970 + days * 86_400)}"#.utf8).base64URLEncoded
        return "eyJhbGciOiJIUzI1NiJ9.\(claims).c2ln"
    }

    @Test func aSessionNearItsEndIsRenewedQuietly() async throws {
        let store = MathKeyStore(service: "com.cadenwarren.etch.account-tests.\(UUID().uuidString)")
        defer { try? store.delete() }
        let account = EtchAccount(config: config, store: store)
        try account.save(EtchSession(token: Self.token(expiringIn: 10), userID: "google.42", email: "w@gmail.com"))
        let fresh = Self.token(expiringIn: 60)
        FakeSignInServices.requests = []
        FakeSignInServices.serverReply = (200, #"{"token":"\#(fresh)","userID":"google.42"}"#)
        await account.renewIfNeeded(urlSession: session)
        #expect(account.session?.token == fresh)
        #expect(account.session?.email == "w@gmail.com", "the email stays")
        #expect(FakeSignInServices.requests.last?.url?.path == "/v1/auth/renew")
        #expect(!account.needsSignIn)

        FakeSignInServices.requests = []
        await account.renewIfNeeded(urlSession: session)
        #expect(FakeSignInServices.requests.isEmpty, "a fresh session isn't renewed again")
    }

    // Found in review: a renewal that came back after Sign Out saved the old token again and turned sync back on.
    @Test func aRenewalThatLandsAfterSignOutIsDropped() async throws {
        let store = MathKeyStore(service: "com.cadenwarren.etch.account-tests.\(UUID().uuidString)")
        defer { try? store.delete() }
        let account = EtchAccount(config: config, store: store)
        try account.save(EtchSession(token: Self.token(expiringIn: 10), userID: "google.42", email: "w@gmail.com"))
        FakeSignInServices.serverReply = (200, #"{"token":"\#(Self.token(expiringIn: 60))","userID":"google.42"}"#)
        FakeSignInServices.serverDelay = 0.3
        defer { FakeSignInServices.serverDelay = 0 }
        let urlSession = session
        let renewing = Task { await account.renewIfNeeded(urlSession: urlSession) }
        try await Task.sleep(for: .milliseconds(100))
        account.signOut()
        await renewing.value
        #expect(account.session == nil)
        #expect(EtchAccount.currentToken(store) == nil, "the old token isn't saved back")
    }

    @Test func anExpiredSessionAsksToSignInAgain() async throws {
        let store = MathKeyStore(service: "com.cadenwarren.etch.account-tests.\(UUID().uuidString)")
        defer { try? store.delete() }
        let account = EtchAccount(config: config, store: store)
        try account.save(EtchSession(token: Self.token(expiringIn: -1), userID: "google.42", email: "w@gmail.com"))
        FakeSignInServices.serverReply = (401, #"{"error":"The session has expired; sign in again"}"#)
        await account.renewIfNeeded(urlSession: session)
        #expect(account.needsSignIn, "the app asks")
        try account.save(EtchSession(token: Self.token(expiringIn: 60), userID: "google.42", email: "w@gmail.com"))
        #expect(!account.needsSignIn, "signing in again settles it")
    }

    @Test func aSyncTheServerRefusesAsksToSignInAgain() async throws {
        let store = MathKeyStore(service: "com.cadenwarren.etch.account-tests.\(UUID().uuidString)")
        defer { try? store.delete() }
        let account = EtchAccount(config: config, store: store)
        try account.save(EtchSession(token: "refused", userID: "google.42", email: nil))
        let remote = MemoryRemote()
        await remote.setAccount(.noAccount)
        let engine = SyncEngine(local: MemoryLocal(LibrarySnapshot()), remote: remote,
                                stateStore: SyncStateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("acct-\(UUID().uuidString)/s.json")),
                                deviceName: "Test")
        let defaults = try #require(UserDefaults(suiteName: "EtchAccountTests-\(UUID().uuidString)"))
        let controller = SyncController(engine: engine, defaults: defaults, account: account)
        #expect(controller.isEnabled)
        controller.libraryDidLoad()
        for _ in 0..<100 where !account.needsSignIn { try await Task.sleep(for: .milliseconds(10)) }
        #expect(account.needsSignIn)
        controller.isEnabled = false
    }
}
