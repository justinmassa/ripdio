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
                    listenBrainzSession: URLSession = .shared,
                    ai: @escaping @Sendable (AIProviderKind, String) throws -> any LLMProvider = { _, _ in
                        FakeProvider { .text("OK") }
                    }) -> SetupChecks {
    SetupChecks(spotifyClientID: { clientID }, spotifyProfile: me, spotifyPremiumProbe: premiumProbe,
                spotifyApp: FakeApp(installed: installed), listenBrainzSession: listenBrainzSession,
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
        #expect(fix(r) == SetupChecks.Fix.userManagement)
        // The owner's Premium is named too: Spotify's exact owner wording is unconfirmed.
        #expect(SetupChecks.Fix.userManagement.contains("User Management"))
        #expect(SetupChecks.Fix.userManagement.contains("owns"))
    }

    @Test func ownerWithoutPremiumNamesTheOwnersAccount() async {
        let r = await checks(me: { throw SpotifyError.appOwnerPremiumRequired }).spotify()
        #expect(fix(r) == SetupChecks.Fix.ownerPremium)
        #expect(SetupChecks.Fix.ownerPremium.contains("owns your Spotify developer app"))
        #expect(UserFacingError(SpotifyError.appOwnerPremiumRequired).message.contains("owns your Spotify developer app"))
        #expect(UserFacingError(SpotifyError.appOwnerPremiumRequired).action == .spotifySetup)
    }

    @Test func premiumRequiredFromProfileOrProbe() async {
        let a = await checks(me: { throw SpotifyError.premiumRequired }).spotify()
        #expect(fix(a) == SetupChecks.Fix.premium)
        let b = await checks(premiumProbe: { throw SpotifyError.premiumRequired }).spotify()
        #expect(fix(b) == SetupChecks.Fix.premium)
        let c = await checks(me: { user(product: "free") }).spotify()
        #expect(fix(c) == SetupChecks.Fix.premium)
        // Spotify's wording for an owner without Premium is unconfirmed, so a Premium refusal may
        // be the owner's: the fix names both accounts (second review library M6).
        #expect(SetupChecks.Fix.premium.hasPrefix("Spotify Premium is required"))
        #expect(SetupChecks.Fix.premium.contains("owns your Spotify developer app"))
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
        let fixes = [SetupChecks.Fix.listenBrainzUser]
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

    /// A new ListenBrainz account has no listens yet (the step's own instructions guarantee it):
    /// a known user with zero listens passes, so the wizard isn't a dead end (review: app-ui 1).
    @Test func checkZeroListensIsOK() async {
        let stub = stubbed(count: 0)
        #expect(await checks(listenBrainzSession: stub.session).listenBrainz(username: "bob", token: nil) == .ok)
        let withToken = stubbed(count: 0, tokenUser: "bob")
        #expect(await checks(listenBrainzSession: withToken.session).listenBrainz(username: "bob", token: "T") == .ok)
        // The token is still checked.
        let other = stubbed(count: 0, tokenUser: "alice")
        let r = await checks(listenBrainzSession: other.session).listenBrainz(username: "bob", token: "T")
        #expect(fix(r) == SetupChecks.Fix.listenBrainzToken)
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
