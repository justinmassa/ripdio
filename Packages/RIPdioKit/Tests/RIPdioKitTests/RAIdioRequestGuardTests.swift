import Foundation
import Testing
@testable import RIPdioKit

/// The guard is the one place every outbound AI request passes through. Nothing from Spotify
/// (IDs, links, art URLs, or names Spotify sent us) may reach the model.
@Suite struct RAIdioRequestGuardTests {
    static func body(_ json: String) -> Data { Data(json.utf8) }

    static func expectBlocked(_ body: Data, corpus: Set<String> = []) {
        #expect(throws: RAIdioError.blockedSpotifyData) {
            try RAIdioRequestGuard.check(body, spotifyCorpus: corpus)
        }
    }

    // MARK: IDs, links and art

    @Test func blocksSpotifyURIs() {
        Self.expectBlocked(Self.body(#"{"messages":[{"role":"user","content":"play spotify:track:4uLU6hMCjMI75M1A2tKUQC"}]}"#))
        Self.expectBlocked(Self.body(#"{"messages":[{"role":"user","content":"SPOTIFY:ALBUM:6dVIqQ8qmQ5GBnJ9shOYGE"}]}"#))
    }

    @Test func blocksOpenSpotifyLinksIncludingEscapedSlashes() {
        Self.expectBlocked(Self.body(#"{"c":"https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC"}"#))
        Self.expectBlocked(Self.body(#"{"c":"https:\/\/open.spotify.com\/album\/6dVIqQ8qmQ5GBnJ9shOYGE"}"#))
    }

    @Test func blocksSpotifyArtURLsIncludingEscapedSlashes() {
        Self.expectBlocked(Self.body(#"{"c":"https://i.scdn.co/image/ab67616d0000b273abcdef"}"#))
        Self.expectBlocked(Self.body(#"{"c":"https:\/\/mosaic.scdn.co\/640\/ab67"}"#))
    }

    @Test func blocksPercentEncodedSpotifyURIs() {
        Self.expectBlocked(Self.body(#"{"c":"play spotify%3Atrack%3A4uLU6hMCjMI75M1A2tKUQC"}"#))
        Self.expectBlocked(Self.body(#"{"c":"SPOTIFY%3aALBUM%3a6dVIqQ8qmQ5GBnJ9shOYGE"}"#))
        // Double-encoded, as a URI inside a URL's query.
        Self.expectBlocked(Self.body(#"{"c":"x?u=spotify%253Atrack%253A4uLU6hMCjMI75M1A2tKUQC"}"#))
        // Half encoded, either way round.
        Self.expectBlocked(Self.body(#"{"c":"spotify%3Atrack:4uLU6hMCjMI75M1A2tKUQC"}"#))
        Self.expectBlocked(Self.body(#"{"c":"spotify:track%3A4uLU6hMCjMI75M1A2tKUQC"}"#))
    }

    @Test func blocksSpotifyShortLinks() {
        Self.expectBlocked(Self.body(#"{"c":"https://spotify.link/AbCdEf123"}"#))
        Self.expectBlocked(Self.body(#"{"c":"https:\/\/spotify.link\/AbCdEf123"}"#))
        Self.expectBlocked(Self.body(#"{"c":"see SPOTIFY.LINK/xyz"}"#))
    }

    @Test func plainWordsAboutSpotifyStillPass() throws {
        try RAIdioRequestGuard.check(Self.body(#"{"c":"songs like the ones on my Spotify, linked to rainy days"}"#),
                                     spotifyCorpus: [])
    }

    @Test func aCleanRequestPasses() throws {
        let body = Self.body(#"{"messages":[{"role":"user","content":"Rainy Sunday cooking, 90s trip-hop"}]}"#)
        try RAIdioRequestGuard.check(body, spotifyCorpus: ["Glory Box", "Portishead"])
    }

    // MARK: Spotify-fetched names

    /// A request built after a Spotify search that (by a bug) carries a name from the results.
    @Test func blocksARequestBuiltAfterASpotifySearch() throws {
        let search = try SpotifyAPI.decoder.decode(SearchResults.self, from: Data(RAIdioTestData.searchJSON.utf8))
        let fromSpotify = Set(search.tracks!.items.flatMap { [$0.name] + $0.artists.map(\.name) })
        let g = RAIdioRequestGuard()
        g.addSpotifyNames(fromSpotify)
        g.allow("Something moody for the drive home")
        let leaked = search.tracks!.items[0].name  // "Wandering Star"
        let body = Self.body(#"{"messages":[{"role":"user","content":"Something moody for the drive home"},"#
            + #"{"role":"user","content":"Already in your library: \#(leaked)"}]}"#)
        #expect(throws: RAIdioError.blockedSpotifyData) { try g.check(body) }
    }

    @Test func aNameTheUserTypedIsAllowed() throws {
        let g = RAIdioRequestGuard()
        g.addSpotifyNames(["Portishead", "Glory Box"])
        g.allow("More Portishead, less polish")
        try g.check(Self.body(#"{"messages":[{"role":"user","content":"More Portishead, less polish"}]}"#))
    }

    @Test func aNameLastFMReturnedIsAllowed() throws {
        let g = RAIdioRequestGuard()
        g.addSpotifyNames(["Massive Attack"])
        g.allow("Similar artists: Massive Attack, Tricky")
        try g.check(Self.body(#"{"messages":[{"role":"tool","content":"Similar artists: Massive Attack, Tricky"}]}"#))
    }

    @Test func matchingIgnoresCaseAndAccents() {
        Self.expectBlocked(Self.body(#"{"c":"something like bjork please"}"#), corpus: ["Björk"])
        Self.expectBlocked(Self.body(#"{"c":"GLORY BOX"}"#), corpus: ["Glory Box"])
    }

    @Test func namesMatchWholeWordsOnly() throws {
        // "Air" must not trip on "airy"; "Tool" must not trip on "tool_use" or "tools".
        try RAIdioRequestGuard.check(Self.body(#"{"c":"airy pads, no tools, tool_use"}"#), spotifyCorpus: ["Air", "Tool"])
        Self.expectBlocked(Self.body(#"{"c":"like Air but darker"}"#), corpus: ["Air"])
    }

    @Test func structuralValuesAndKeysAreNotFreeText() throws {
        // OpenAI sends "role":"tool"; Anthropic sends "type":"tool_result". An artist named
        // Tool or User in the library must not block every request.
        let body = Self.body(#"{"model":"m","messages":[{"role":"user","content":"hi"},{"role":"tool","tool_call_id":"c1","content":"ok"}],"user":"x"}"#)
        try RAIdioRequestGuard.check(body, spotifyCorpus: ["Tool", "User", "Model"])
    }

    /// Every provider's real request (system prompt, tool specs, tool results) passes with a
    /// library full of awkward names, once the static scaffold is allowed.
    @Test(arguments: AIProviderKind.allCases)
    func everyProviderScaffoldPassesWithAwkwardNames(_ kind: AIProviderKind) throws {
        let g = RAIdioRequestGuard()
        g.addSpotifyNames(["Tool", "Air", "User", "Title", "Yes", "Function", "Text", "Content", "Artist"])
        for text in RAIdioPrompts.staticTexts(tools: RAIdioTools.specs(lastFM: true, username: true)) { g.allow(text) }
        g.allow("rainy sunday")
        g.allow("Similar artists: Morcheeba")
        let request = try RAIdioTestData.request(kind, messages: RAIdioTestData.conversation)
        try g.check(try #require(request.httpBody))
    }

    @Test func theObserverSeesEveryCheckedBody() throws {
        let seen = LockedBox<[Data]>([])
        let g = RAIdioRequestGuard(observer: { body in seen.mutate { $0.append(body) } })
        let body = Self.body(#"{"c":"hello"}"#)
        try g.check(body)
        #expect(seen.value == [body])
    }
}

/// A tiny thread-safe box for test spies.
final class LockedBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ value: T) { _value = value }
    var value: T { lock.withLock { _value } }
    func mutate(_ f: (inout T) -> Void) { lock.withLock { f(&_value) } }

}

struct StaticTokens: SpotifyTokenProviding {
    func accessToken() async throws -> String { "token" }
    func invalidateAccessToken() async {}
}

extension RAIdioRequestGuardTests {
    /// Every name decoded from any Spotify response (here a search) joins the corpus, not only
    /// the loaded library.
    @Test func namesFromAnySpotifyResponseAreBlocked() async throws {
        let stub = Stub()
        stub.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(RAIdioTestData.searchJSON.utf8))
        }
        let corpus = SpotifyNameCorpus()
        let api = SpotifyAPI(tokens: StaticTokens(), session: stub.session, nameCorpus: corpus)
        _ = try await api.search("q", types: [.track], offset: 0)
        #expect(corpus.names.isSuperset(of: ["Wandering Star", "Portishead", "Dummy"]))

        let g = RAIdioRequestGuard()
        g.addSpotifyNames(corpus.names)
        g.allow("something like Portishead")
        g.allow("Similar artists: Lamb")
        // In the user's words: fine. Only in a Spotify response: blocked.
        try g.check(Self.body(#"{"c":"something like Portishead","d":"Similar artists: Lamb"}"#))
        #expect(throws: RAIdioError.blockedSpotifyData) { try g.check(Self.body(#"{"c":"from the album Dummy"}"#)) }
    }
}
