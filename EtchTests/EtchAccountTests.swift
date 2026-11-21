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

// Signing in to a different account used to merge this iPad's notebooks into it. Now each account keeps its own
// library here: the old one is set aside, uploaded first when signing out, and comes back when that account returns.
@Suite(.serialized)
@MainActor
struct AccountSwitchTests {
    private let config = EtchAccountConfig(googleClientID: "123-abc.apps.googleusercontent.com", syncURL: URL(string: "https://sync.etch.test")!)

    private final class Calls {
        var owner: NoteRepository.Owner?
        var switched: [String] = []
        var claimed: [String] = []
        var failSwitch = false
    }

    private func hooks(_ calls: Calls) -> SyncController.AccountLibraries {
        SyncController.AccountLibraries(
            owner: { calls.owner },
            claim: { calls.claimed.append($0.userID); calls.owner = $0 },
            switchTo: { owner in
                if calls.failSwitch { throw CocoaError(.fileWriteNoPermission) }
                calls.switched.append(owner.userID)
                calls.owner = owner
            }
        )
    }

    private func engine(_ local: MemoryLocal, _ remote: MemoryRemote) -> SyncEngine {
        SyncEngine(local: local, remote: remote,
                   stateStore: SyncStateStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("switch-\(UUID().uuidString)/s.json")),
                   deviceName: "Test")
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<300 where !(await condition()) { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func whoOwnsTheLibraryDecidesWhatSigningInDoes() {
        #expect(SyncController.accountChange(owner: nil, signingIn: "a") == .claim)
        #expect(SyncController.accountChange(owner: "a", signingIn: "a") == .same)
        #expect(SyncController.accountChange(owner: "a", signingIn: "b") == .switchLibrary)
    }

    @Test func anotherAccountGetsItsOwnLibraryBeforeAnyRound() async throws {
        let store = MathKeyStore(service: "com.cadenwarren.etch.account-tests.\(UUID().uuidString)")
        defer { try? store.delete() }
        let account = EtchAccount(config: config, store: store)
        let defaults = try #require(UserDefaults(suiteName: "AccountSwitch-\(UUID().uuidString)"))
        let calls = Calls()
        calls.owner = NoteRepository.Owner(userID: "google.a", email: nil)
        let local = MemoryLocal(LibrarySnapshot(notebooks: [Notebook.make(name: "A's notes")]))
        let remote = MemoryRemote()
        let controller = SyncController(engine: engine(local, remote), defaults: defaults, account: account, libraries: hooks(calls))
        controller.libraryDidLoad()

        try account.save(EtchSession(token: "t", userID: "google.b", email: "b@x.com"))
        try await waitUntil { controller.isEnabled }
        #expect(calls.switched == ["google.b"])
        #expect(controller.isEnabled)
        controller.isEnabled = false
    }

    @Test func aSwitchThatFailsKeepsSyncOffSoNothingMixes() async throws {
        let store = MathKeyStore(service: "com.cadenwarren.etch.account-tests.\(UUID().uuidString)")
        defer { try? store.delete() }
        let account = EtchAccount(config: config, store: store)
        let defaults = try #require(UserDefaults(suiteName: "AccountSwitch-\(UUID().uuidString)"))
        let calls = Calls()
        calls.owner = NoteRepository.Owner(userID: "google.a", email: nil)
        calls.failSwitch = true
        let remote = MemoryRemote()
        let controller = SyncController(engine: engine(MemoryLocal(LibrarySnapshot()), remote), defaults: defaults, account: account, libraries: hooks(calls))
        controller.libraryDidLoad()

        try account.save(EtchSession(token: "t", userID: "google.b", email: nil))
        try await waitUntil { controller.accountProblem != nil }
        #expect(!controller.isEnabled)
        #expect(controller.accountProblem?.contains("don't mix") == true)
        #expect(await remote.writes.isEmpty, "nothing went to the new account")
    }

    @Test func aFirstSignInClaimsTheLibraryAndUploadsIt() async throws {
        let store = MathKeyStore(service: "com.cadenwarren.etch.account-tests.\(UUID().uuidString)")
        defer { try? store.delete() }
        let account = EtchAccount(config: config, store: store)
        let defaults = try #require(UserDefaults(suiteName: "AccountSwitch-\(UUID().uuidString)"))
        let calls = Calls()
        let controller = SyncController(engine: nil, defaults: defaults, account: account, libraries: hooks(calls))
        controller.libraryDidLoad()
        try account.save(EtchSession(token: "t", userID: "google.a", email: nil))
        try await waitUntil { controller.isEnabled }
        #expect(calls.claimed == ["google.a"])
        #expect(calls.switched.isEmpty)
    }

    @Test func signingOutUploadsFirst() async throws {
        let store = MathKeyStore(service: "com.cadenwarren.etch.account-tests.\(UUID().uuidString)")
        defer { try? store.delete() }
        let account = EtchAccount(config: config, store: store)
        try account.save(EtchSession(token: "t", userID: "google.a", email: nil))
        let defaults = try #require(UserDefaults(suiteName: "AccountSwitch-\(UUID().uuidString)"))
        let remote = MemoryRemote()
        let local = MemoryLocal(LibrarySnapshot())
        let controller = SyncController(engine: engine(local, remote), defaults: defaults, account: account)
        controller.libraryDidLoad()
        try await waitUntil { controller.status == .upToDate }
        // Written just before signing out: the edit's own round is seconds away.
        let notebook = Notebook.make(name: "Last minute")
        await local.add(notebook)

        let result = await controller.signOut()
        #expect(result == .signedOut)
        #expect(await remote.data(SyncPaths.notebook(notebook.id)) != nil, "uploaded before the session went")
        #expect(account.session == nil)
        #expect(!controller.isEnabled)
    }

    @Test func aSignOutWhoseUploadFailsAsksFirst() async throws {
        let store = MathKeyStore(service: "com.cadenwarren.etch.account-tests.\(UUID().uuidString)")
        defer { try? store.delete() }
        let account = EtchAccount(config: config, store: store)
        try account.save(EtchSession(token: "t", userID: "google.a", email: nil))
        let defaults = try #require(UserDefaults(suiteName: "AccountSwitch-\(UUID().uuidString)"))
        let notebook = Notebook.make(name: "Offline")
        let remote = MemoryRemote()
        await remote.setRefused([SyncPaths.notebook(notebook.id)])
        let controller = SyncController(engine: engine(MemoryLocal(LibrarySnapshot(notebooks: [notebook])), remote), defaults: defaults, account: account)
        controller.libraryDidLoad()

        guard case .notUploaded = await controller.signOut() else {
            Issue.record("signed out with an upload that failed")
            return
        }
        #expect(account.session != nil, "still signed in until the writer says otherwise")
        #expect(await controller.signOut(force: true) == .signedOut)
        #expect(account.session == nil)
    }
}

// The files behind switching: one library per account on this iPad, moved aside and back, never merged.
struct AccountLibraryFilesTests {
    @Test func eachAccountsLibraryComesBackAsItWasLeft() async throws {
        let documents = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = documents.appendingPathComponent("Etch Library", isDirectory: true)
        let state = documents.appendingPathComponent("Support/state.json")
        let repository = NoteRepository(rootURL: root)
        let a = NoteRepository.Owner(userID: "google.a", email: "a@x.com"), b = NoteRepository.Owner(userID: "google.b", email: nil)
        try await repository.setOwner(a)
        let notebook = Notebook.make(name: "A's")
        try await repository.saveLibrary(LibrarySnapshot(notebooks: [notebook]))
        try await repository.saveDrawing(Data("a ink".utf8), notebookID: notebook.id, pageID: notebook.pages[0].id)
        try FileManager.default.createDirectory(at: state.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("a state".utf8).write(to: state)

        try await repository.switchLibrary(to: b, carrying: [state])
        #expect(try await repository.loadLibrary().notebooks.isEmpty, "b starts empty, for sync to fill")
        #expect(await repository.owner() == b)
        #expect(!FileManager.default.fileExists(atPath: state.path), "a's sync state went with a's library")
        try await repository.saveLibrary(LibrarySnapshot(notebooks: [Notebook.make(name: "B's")]))
        try Data("b state".utf8).write(to: state)

        try await repository.switchLibrary(to: a, carrying: [state])
        #expect(try await repository.loadLibrary().notebooks.map(\.name) == ["A's"])
        #expect(try await repository.loadDrawing(notebookID: notebook.id, pageID: notebook.pages[0].id) == Data("a ink".utf8))
        #expect(try Data(contentsOf: state) == Data("a state".utf8))
        #expect(await repository.owner() == a)

        try await repository.switchLibrary(to: b, carrying: [state])
        #expect(try await repository.loadLibrary().notebooks.map(\.name) == ["B's"])
        #expect(try Data(contentsOf: state) == Data("b state".utf8))
    }

    @MainActor
    @Test func theAppOpensTheOtherAccountsLibrary() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true).appendingPathComponent("Etch Library")
        let repository = NoteRepository(rootURL: root)
        let store = AppStore(repository: repository)
        await store.load()
        await store.claimLibrary(for: NoteRepository.Owner(userID: "google.a", email: nil))
        let mine = try #require(await store.createNotebook(name: "Mine"))
        await store.openNotebook(id: mine)
        let generation = store.editorGeneration

        try await store.switchAccountLibrary(to: NoteRepository.Owner(userID: "google.b", email: nil), carrying: [])
        #expect(!store.library.notebooks.contains { $0.id == mine })
        #expect(store.library.notebooks.count == 1)
        #expect(store.selectedNotebook?.isQuickNote == true)
        #expect(store.editorGeneration != generation, "the editor is rebuilt on the other library")
        #expect(await store.libraryOwner()?.userID == "google.b")
    }
}
