import Foundation
import Testing
@testable import RIPdioKit

@Suite(.serialized) struct SpotifyAuthTests {
    static let scopes = "user-library-read user-library-modify user-follow-read playlist-read-private playlist-read-collaborative playlist-modify-private playlist-modify-public user-top-read user-read-recently-played user-read-playback-state user-modify-playback-state user-read-currently-playing"

    func makeAuth() -> (SpotifyAuth, KeychainStore, Stub) {
        let stub = Stub()
        let kc = KeychainStore(service: "app.ripdio.tests.\(UUID().uuidString)")
        return (SpotifyAuth(clientID: "cid123", keychain: kc, session: stub.session), kc, stub)
    }

    static func response(_ url: URL?, _ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: url ?? URL(string: "https://accounts.spotify.com/api/token")!,
                        statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    @Test func rfc7636Vector() {
        #expect(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
                == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func makeProducesValidPair() {
        let p = PKCE.make()
        #expect(p.verifier.count >= 43 && p.verifier.count <= 128)
        #expect(p.challenge == PKCE.challenge(for: p.verifier))
        #expect(PKCE.make().verifier != p.verifier)
    }

    @Test func authorizeURLContents() async throws {
        let (auth, kc, _) = makeAuth()
        defer { kc.deleteItem() }
        let url = await auth.authorizeURL(pkce: PKCE.make(), state: "st8")
        let s = url.absoluteString
        #expect(s.hasPrefix("https://accounts.spotify.com/authorize?"))
        #expect(s.contains("response_type=code"))
        #expect(s.contains("code_challenge_method=S256"))
        #expect(s.contains("client_id=cid123"))
        #expect(s.contains("state=st8"))
        // Spotify always shows its consent page, with "Not you?", so "Sign in again" can switch
        // accounts instead of silently reusing the browser's (review: spotify-library 1).
        #expect(s.contains("show_dialog=true"))
        #expect(s.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A43821%2Fcallback"))
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let scope = comps.queryItems!.first { $0.name == "scope" }!.value
        #expect(scope == Self.scopes)
    }

    @Test func accessTokenRefreshesStoresAndCaches() async throws {
        let (auth, kc, stub) = makeAuth()
        try kc.set("r1", for: .spotifyRefreshToken)
        defer { kc.deleteItem() }
        stub.handler = { req in
            (Self.response(req.url, 200),
             Data(#"{"access_token":"a","expires_in":3600,"refresh_token":"r2"}"#.utf8))
        }
        let t = try await auth.accessToken()
        #expect(t == "a")
        #expect(kc.get(.spotifyRefreshToken) == "r2")
        let body = String(decoding: StubURLProtocol.body(of: stub.requests[0]), as: UTF8.self)
        #expect(body.contains("grant_type=refresh_token"))
        #expect(body.contains("refresh_token=r1"))
        #expect(body.contains("client_id=cid123"))
        #expect(!body.contains("client_secret"))
        // Second call served from cache: no new request.
        _ = try await auth.accessToken()
        #expect(stub.requests.count == 1)
    }

    @Test func refreshKeepsOldTokenWhenNoneReturned() async throws {
        let (auth, kc, stub) = makeAuth()
        try kc.set("r1", for: .spotifyRefreshToken)
        defer { kc.deleteItem() }
        stub.handler = { req in
            (Self.response(req.url, 200), Data(#"{"access_token":"a","expires_in":3600}"#.utf8))
        }
        _ = try await auth.accessToken()
        #expect(kc.get(.spotifyRefreshToken) == "r1")
    }

    @Test func refresh400Throws() async throws {
        let (auth, kc, stub) = makeAuth()
        try kc.set("r1", for: .spotifyRefreshToken)
        defer { kc.deleteItem() }
        stub.handler = { req in
            (Self.response(req.url, 400), Data(#"{"error":"invalid_grant"}"#.utf8))
        }
        await #expect(throws: SpotifyAuthError.refreshFailed(status: 400)) {
            _ = try await auth.accessToken()
        }
    }

    @Test func notSignedInThrows() async {
        let (auth, kc, _) = makeAuth()
        defer { kc.deleteItem() }
        await #expect(throws: SpotifyAuthError.notSignedIn) {
            _ = try await auth.accessToken()
        }
    }

    @Test func signOutClearsTokens() async throws {
        let (auth, kc, _) = makeAuth()
        defer { kc.deleteItem() }
        try kc.set("r1", for: .spotifyRefreshToken)
        await auth.signOut()
        #expect(kc.get(.spotifyRefreshToken) == nil)
        await #expect(throws: SpotifyAuthError.notSignedIn) { _ = try await auth.accessToken() }
    }

    @Test func signInHappyPath() async throws {
        let (auth, kc, stub) = makeAuth()
        defer { kc.deleteItem() }
        stub.handler = { req in
            (Self.response(req.url, 200),
             Data(#"{"access_token":"acc","expires_in":3600,"refresh_token":"rNew"}"#.utf8))
        }
        try await auth.signIn(openURL: { url in
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            let state = q.first { $0.name == "state" }!.value!
            Task { await Self.hitCallback("code=thecode&state=\(state)") }
        })
        #expect(kc.get(.spotifyRefreshToken) == "rNew")
        let body = String(decoding: StubURLProtocol.body(of: stub.requests[0]), as: UTF8.self)
        #expect(body.contains("grant_type=authorization_code"))
        #expect(body.contains("code=thecode"))
        #expect(body.contains("code_verifier="))
        #expect(body.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A43821%2Fcallback"))
        #expect(try await auth.accessToken() == "acc")
    }

    @Test func signInStateMismatch() async throws {
        let (auth, kc, _) = makeAuth()
        defer { kc.deleteItem() }
        await #expect(throws: SpotifyAuthError.stateMismatch) {
            try await auth.signIn(openURL: { _ in
                Task { await Self.hitCallback("code=c&state=WRONG") }
            })
        }
    }

    @Test func signInDenied() async throws {
        let (auth, kc, _) = makeAuth()
        defer { kc.deleteItem() }
        await #expect(throws: SpotifyAuthError.denied("access_denied")) {
            try await auth.signIn(openURL: { url in
                let state = URLComponents(url: url, resolvingAgainstBaseURL: false)!
                    .queryItems!.first { $0.name == "state" }!.value!
                Task { await Self.hitCallback("error=access_denied&state=\(state)") }
            })
        }
    }

    /// Hits the real loopback listener, retrying briefly until it is bound.
    static func hitCallback(_ query: String) async {
        let url = URL(string: "http://127.0.0.1:43821/callback?\(query)")!
        for _ in 0..<50 {
            if let (_, resp) = try? await URLSession.shared.data(from: url),
               (resp as? HTTPURLResponse)?.statusCode == 200 { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }
}

@Suite struct LoopbackServerTests {
    @Test func returnsCallbackQuery() async throws {
        let server = LoopbackServer(port: 43822)
        async let comps = server.waitForCallback()
        let url = URL(string: "http://127.0.0.1:43822/callback?code=x&state=y")!
        var body = ""
        for _ in 0..<50 {
            if let (d, r) = try? await URLSession.shared.data(from: url),
               (r as? HTTPURLResponse)?.statusCode == 200 {
                body = String(decoding: d, as: UTF8.self); break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let c = try await comps
        #expect(c.queryItems?.first { $0.name == "code" }?.value == "x")
        #expect(c.queryItems?.first { $0.name == "state" }?.value == "y")
        #expect(body.contains("You can close this tab"))
    }
}

@Suite struct LoopbackServerRaceTests {
    @Test func cancelledTaskThrowsPromptly() async throws {
        let server = LoopbackServer(port: 43823, timeout: 30)
        let started = Date()
        let task = Task { try await server.waitForCallback() }
        task.cancel()  // before the body has a chance to run
        await #expect(throws: LoopbackError.cancelled) { _ = try await task.value }
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func alreadyCancelledParentThrowsPromptly() async throws {
        let server = LoopbackServer(port: 43824, timeout: 30)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await server.waitForCallback()
        }
        await #expect(throws: LoopbackError.cancelled) { _ = try await task.value }
    }

    @Test func callbackBeforeWaitIsStillReturned() async throws {
        let server = LoopbackServer(port: 43825, timeout: 30)
        try await server.start()
        let (_, resp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:43825/callback?code=early&state=s")!)
        #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        let c = try await server.waitForCallback()
        #expect(c.queryItems?.first { $0.name == "code" }?.value == "early")
    }

    @Test func timeoutFiresAndThrows() async throws {
        let server = LoopbackServer(port: 43826, timeout: 0.3)
        await #expect(throws: LoopbackError.timedOut) { _ = try await server.waitForCallback() }
    }
}
