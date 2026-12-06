import Foundation
import Testing
@testable import RIPdioKit

private struct FakeApp: SpotifyAppLaunching {
    let installed: Bool
    func isInstalled() -> Bool { installed }
    func launchHidden() async throws {}
}

private struct FakeProvider: LLMProvider {
    let result: @Sendable () throws -> LLMTurn
    func complete(system: String, messages: [ChatMessage], tools: [ToolSpec]) async throws -> LLMTurn {
        try result()
    }
}

private func user(product: String? = nil) -> SpotifyUser {
    var json: [String: Any] = ["id": "u1", "display_name": "U", "images": []]
    if let product { json["product"] = product }
    let data = try! JSONSerialization.data(withJSONObject: json)
    return try! SpotifyAPI.decoder.decode(SpotifyUser.self, from: data)
}

private func checks(clientID: String? = "cid",
                    me: @escaping @Sendable () async throws -> SpotifyUser = { user() },
                    premiumProbe: @escaping @Sendable () async throws -> Void = {},
                    installed: Bool = true,
                    lastFMSession: URLSession = .shared,
                    listenBrainzSession: URLSession = .shared,
                    ai: @escaping @Sendable (AIProviderKind, String) throws -> any LLMProvider = { _, _ in
                        FakeProvider { .text("OK") }
                    }) -> SetupChecks {
    SetupChecks(spotifyClientID: { clientID }, spotifyProfile: me, spotifyPremiumProbe: premiumProbe,
                spotifyApp: FakeApp(installed: installed), lastFMSession: lastFMSession, listenBrainzSession: listenBrainzSession,
                listenBrainzThrottle: PoliteThrottle(sleep: { _ in }),
                aiProvider: ai)
}

private func fix(_ r: CheckResult) -> String? {
    if case .problem(_, let fix) = r { return fix }
    return nil
}

@Suite struct SetupChecksSpotifyTests {
    @Test func allGoodIsOK() async {
        #expect(await checks().spotify() == .ok)
    }

    @Test func noClientIDAsksForIt() async {
        #expect(fix(await checks(clientID: nil).spotify()) == "Paste the Client ID from your Spotify developer app")
        #expect(fix(await checks(clientID: "  ").spotify()) == "Paste the Client ID from your Spotify developer app")
    }

    @Test func notSignedInSaysSignIn() async {
        for error in [SpotifyAuthError.notSignedIn, .refreshFailed(status: 400)] as [any Error] {
            let r = await checks(me: { throw error }).spotify()
            #expect(fix(r) == "Sign in with Spotify")
        }
        let r = await checks(me: { throw SpotifyError.unauthorized }).spotify()
        #expect(fix(r) == "Sign in with Spotify")
    }

    @Test func forbiddenSaysUserManagement() async {
        let r = await checks(me: { throw SpotifyError.forbidden(reason: nil) }).spotify()
        #expect(fix(r) == "Add your Spotify account under User Management in your Spotify developer app")
    }

    @Test func premiumRequiredFromProfileOrProbe() async {
        let a = await checks(me: { throw SpotifyError.premiumRequired }).spotify()
        #expect(fix(a) == "Spotify Premium is required")
        let b = await checks(premiumProbe: { throw SpotifyError.premiumRequired }).spotify()
        #expect(fix(b) == "Spotify Premium is required")
        let c = await checks(me: { user(product: "free") }).spotify()
        #expect(fix(c) == "Spotify Premium is required")
    }

    @Test func missingProductIsNotAPremiumProblem() async {
        // Spotify no longer returns `product` on /me; nil must not read as "no Premium".
        #expect(await checks(me: { user(product: nil) }).spotify() == .ok)
        #expect(await checks(me: { user(product: "premium") }).spotify() == .ok)
    }

    @Test func spotifyAppMissing() async {
        let r = await checks(installed: false).spotify()
        #expect(fix(r) == "Install Spotify for Mac, open it once and sign in")
    }

    @Test func networkFailureIsItsOwnMessage() async {
        let r = await checks(me: { throw URLError(.notConnectedToInternet) }).spotify()
        #expect(fix(r) == "Check your internet connection and try again")
    }
}

@Suite struct SetupChecksLastFMTests {
    private func stubbed(_ body: String, status: Int = 200) -> Stub {
        let stub = Stub()
        stub.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        return stub
    }

    @Test func goodKeyIsOK() async {
        let stub = stubbed(#"{"artists":{"artist":[{"name":"A","mbid":""}]}}"#)
        #expect(await checks(lastFMSession: stub.session).lastfm(key: "good") == .ok)
    }

    @Test func invalidKeySaysCopyTheAPIKey() async {
        let stub = stubbed(#"{"error":10,"message":"Invalid API key - You must be granted a valid key by last.fm"}"#,
                           status: 403)
        let r = await checks(lastFMSession: stub.session).lastfm(key: "bad")
        #expect(fix(r) == "That Last.fm key didn't work. Copy the API key, not the shared secret.")
    }

    @Test func emptyKeyAsksForOneWithoutCalling() async {
        let stub = stubbed("{}")
        let r = await checks(lastFMSession: stub.session).lastfm(key: "  ")
        #expect(fix(r) == "Paste the API key from your Last.fm API account")
        #expect(stub.requests.isEmpty)
    }

    @Test func networkFailureNeverBlamesTheKey() async {
        let stub = Stub()
        stub.handler = { _ in throw URLError(.notConnectedToInternet) }
        let r = await checks(lastFMSession: stub.session).lastfm(key: "secretkey123")
        #expect(fix(r) == "Check your internet connection and try again")
        // The key rides in Last.fm's query string; no message may carry it.
        if case .problem(let m, let f) = r {
            #expect(!m.contains("secretkey123") && !f.contains("secretkey123"))
        }
    }

    @Test func unknownUsername() async {
        let stub = Stub()
        stub.handler = { req in
            let isUser = req.url!.query!.contains("user.getinfo")
            let body = isUser ? #"{"error":6,"message":"User not found"}"# : #"{"artists":{"artist":[]}}"#
            return (HTTPURLResponse(url: req.url!, statusCode: isUser ? 404 : 200, httpVersion: nil, headerFields: nil)!,
                    Data(body.utf8))
        }
        let r = await checks(lastFMSession: stub.session).lastfm(key: "good", username: "nobody-here")
        #expect(fix(r) == "Check the spelling of your Last.fm username, or leave it blank")
    }

    @Test func knownUsername() async {
        let stub = Stub()
        stub.handler = { req in
            let isUser = req.url!.query!.contains("user.getinfo")
            let body = isUser ? #"{"user":{"name":"bob"}}"# : #"{"artists":{"artist":[]}}"#
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        #expect(await checks(lastFMSession: stub.session).lastfm(key: "good", username: "bob") == .ok)
    }
}

@Suite struct SetupChecksAITests {
    @Test func workingProviderIsOK() async {
        #expect(await checks().ai(kind: .anthropic, key: "k") == .ok)
    }

    @Test func mapsProviderErrors() async {
        let cases: [(RAIdioError, String)] = [
            (.noKey, "Paste the API key from your AI provider"),
            (.keyRejected, "Your AI provider didn't accept that key. Copy it again from your provider's site."),
            (.noModel, "Type a model name your provider offers"),
            (.noBaseURL, "Add your server's address"),
            (.rateLimited, "Your AI provider is busy or your account is out of credit. Try again later."),
            (.network, "Check your internet connection, or that your server is running"),
            (.providerFailed(status: 404), "Check the model name and the server address"),
        ]
        for (error, expected) in cases {
            let r = await checks(ai: { _, _ in FakeProvider { throw error } }).ai(kind: .openai, key: "k")
            #expect(fix(r) == expected, "\(error)")
        }
    }

    @Test func makeErrorsAreMappedToo() async {
        let r = await checks(ai: { _, _ in throw RAIdioError.noKey }).ai(kind: .gemini, key: "")
        #expect(fix(r) == "Paste the API key from your AI provider")
    }

    @Test func providerGetsTheTypedKey() async {
        let seen = Box<String>()
        _ = await checks(ai: { _, key in seen.value = key; return FakeProvider { .text("OK") } })
            .ai(kind: .compatible, key: "typed")
        #expect(seen.value == "typed")
    }
}

private final class Box<T>: @unchecked Sendable { var value: T? }

@Suite struct CompatibleBaseURLTests {
    @Test func httpsAnywhere() {
        #expect(CompatibleBaseURL.validate("https://openrouter.ai/api/v1") == .valid(URL(string: "https://openrouter.ai/api/v1")!))
        #expect(CompatibleBaseURL.validate("  HTTPS://OpenRouter.ai/api/v1 \n") != .invalid)
    }

    @Test func httpOnlyOnThisMac() {
        #expect(CompatibleBaseURL.validate("http://localhost:11434/v1") == .valid(URL(string: "http://localhost:11434/v1")!))
        #expect(CompatibleBaseURL.validate("http://127.0.0.1:1234/v1") == .valid(URL(string: "http://127.0.0.1:1234/v1")!))
        #expect(CompatibleBaseURL.validate("http://[::1]:1234/v1") == .valid(URL(string: "http://[::1]:1234/v1")!))
        #expect(CompatibleBaseURL.validate("HTTP://LOCALHOST:11434/v1") != .invalid)
    }

    @Test func rejectsLookalikesAndOthers() {
        for s in ["http://example.com/v1", "http://localhost.evil.com/v1", "http://127.0.0.1.evil.com/v1",
                  "http://localhost@evil.com/v1", "https://user:pass@openrouter.ai/v1", "http://user@localhost/v1",
                  "ftp://localhost/v1", "localhost:11434", "https://", "http:///v1", "not a url"] {
            #expect(CompatibleBaseURL.validate(s) == .invalid, "\(s)")
        }
    }

    @Test func emptyMeansCleared() {
        #expect(CompatibleBaseURL.validate("") == .empty)
        #expect(CompatibleBaseURL.validate("   ") == .empty)
    }

    @Test func message() {
        #expect(CompatibleBaseURL.invalidMessage == "Use https, or a server on this Mac")
    }
}


@Suite struct SetupChecksListenBrainzTests {
    @Test func listenBrainzCheckCopyHasNoJargon() {
        let fixes = [SetupChecks.Fix.listenBrainzUser, SetupChecks.Fix.listenBrainzNoListens]
        for f in fixes + [SetupChecks.Fix.listenBrainzToken] {
            #expect(!f.contains("MBID") && !f.contains("CF"))
            #expect(!f.contains("\u{2014}"))
        }
        for f in fixes { #expect(!f.lowercased().contains("token")) }
    }

    /// Routes by path: `/listen-count` and `/validate-token`.
    private func stubbed(count: Int = 5, countStatus: Int = 200, tokenUser: String? = "bob",
                         tokenValid: Bool = true) -> Stub {
        let stub = Stub()
        stub.handler = { req in
            let path = req.url!.path
            if path.hasSuffix("/listen-count") {
                let body = countStatus == 200 ? #"{"payload":{"count":\#(count)}}"# : #"{"code":404,"error":"no"}"#
                return (HTTPURLResponse(url: req.url!, statusCode: countStatus, httpVersion: nil, headerFields: nil)!,
                        Data(body.utf8))
            }
            let name = tokenUser.map { #","user_name":"\#($0)""# } ?? ""
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"code":200,"valid":\#(tokenValid)\#(name)}"#.utf8))
        }
        return stub
    }

    @Test func checkBlankUsername() async {
        let stub = stubbed()
        let r = await checks(listenBrainzSession: stub.session).listenBrainz(username: "  ", token: nil)
        #expect(r == .problem(message: "No ListenBrainz username yet", fix: SetupChecks.Fix.listenBrainzUser))
        #expect(stub.requests.isEmpty)
    }

    @Test func checkUnknownUser() async {
        let stub = stubbed(countStatus: 404)
        let r = await checks(listenBrainzSession: stub.session).listenBrainz(username: "nobody", token: nil)
        #expect(r == .problem(message: "ListenBrainz doesn't know that username", fix: SetupChecks.Fix.listenBrainzUser))
    }

    @Test func checkZeroListens() async {
        let stub = stubbed(count: 0)
        let r = await checks(listenBrainzSession: stub.session).listenBrainz(username: "bob", token: nil)
        #expect(r == .problem(message: "ListenBrainz has no listens for you yet", fix: SetupChecks.Fix.listenBrainzNoListens))
        #expect(SetupChecks.Fix.listenBrainzNoListens.contains("Spotify"))
        #expect(SetupChecks.Fix.listenBrainzNoListens.contains("import"))
    }

    @Test func checkTokenForOtherUser() async {
        let stub = stubbed(tokenUser: "alice")
        let r = await checks(listenBrainzSession: stub.session).listenBrainz(username: "bob", token: "T")
        #expect(fix(r) == SetupChecks.Fix.listenBrainzToken)
    }

    @Test func checkInvalidToken() async {
        let stub = stubbed(tokenUser: nil, tokenValid: false)
        let r = await checks(listenBrainzSession: stub.session).listenBrainz(username: "bob", token: "T")
        #expect(fix(r) == SetupChecks.Fix.listenBrainzToken)
    }

    @Test func checkOK() async {
        let stub = stubbed(tokenUser: "Bob")
        #expect(await checks(listenBrainzSession: stub.session).listenBrainz(username: "bob", token: "T") == .ok)
        let stub2 = stubbed()
        #expect(await checks(listenBrainzSession: stub2.session).listenBrainz(username: "bob", token: nil) == .ok)
        #expect(stub2.requests.count == 1)
    }

    @Test func checkNetwork() async {
        let stub = Stub()
        stub.handler = { _ in throw URLError(.notConnectedToInternet) }
        let r = await checks(listenBrainzSession: stub.session).listenBrainz(username: "bob", token: "secrettok")
        #expect(fix(r) == SetupChecks.Fix.connection)
        if case .problem(let m, let f) = r { #expect(!m.contains("secrettok") && !f.contains("secrettok")) }
    }
}
