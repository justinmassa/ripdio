import Foundation
import Testing
@testable import RIPdioKit

@Suite struct RAIdioAgentTests {
    typealias D = RAIdioTestData

    // MARK: Fakes

    final class FakeProvider: LLMProvider, @unchecked Sendable {
        let calls = LockedBox<[(messages: [ChatMessage], tools: [ToolSpec])]>([])
        private let script: @Sendable (Int, [ChatMessage]) throws -> LLMTurn
        init(_ script: @escaping @Sendable (Int, [ChatMessage]) throws -> LLMTurn) { self.script = script }
        func complete(system: String, messages: [ChatMessage], tools: [ToolSpec]) async throws -> LLMTurn {
            var n = 0
            calls.mutate { $0.append((messages, tools)); n = $0.count }
            return try script(n, messages)
        }
    }

    final class FakeResolver: RAIdioTrackResolving, @unchecked Sendable {
        let lookups = LockedBox<[Pick]>([])
        let inFlight = LockedBox<(now: Int, peak: Int)>((0, 0))
        let outcome: @Sendable (Pick) -> TrackResolution
        let delay: Duration
        init(delay: Duration = .zero, _ outcome: @escaping @Sendable (Pick) -> TrackResolution = { .found(D.track($0.artist, $0.title)) }) {
            self.outcome = outcome; self.delay = delay
        }
        func resolveTrack(artist: String, title: String) async -> TrackResolution {
            let p = Pick(artist: artist, title: title)
            lookups.mutate { $0.append(p) }
            inFlight.mutate { $0.now += 1; $0.peak = max($0.peak, $0.now) }
            if delay > .zero { try? await Task.sleep(for: delay) }
            inFlight.mutate { $0.now -= 1 }
            return outcome(p)
        }
    }

    struct FakeListenBrainz: RAIdioListenBrainz {
        var fail = false
        var albums: [LBReleaseGroup] = [LBReleaseGroup(artist: "Radiohead", title: "Kid A")]
        func similarArtists(to name: String, limit: Int) async throws -> [String] {
            if fail { throw DiscoveryError.network }
            return ["Massive Attack", "Tricky"]
        }
        func topTracks(of artist: String, limit: Int) async throws -> [String] { ["Trigger Hippie"] }
        func userTopArtists(user: String, range: LBRange, count: Int) async throws -> [LBArtist] { [LBArtist(name: "Bonobo")] }
        func recentListens(user: String, count: Int) async throws -> [LBListen] { [] }
        func userTopReleaseGroups(user: String, range: LBRange, count: Int) async throws -> [LBReleaseGroup] { albums }
    }

    /// Checks the whole conversation against the guard it was handed before answering, like a real provider.
    final class CheckingProvider: LLMProvider, @unchecked Sendable {
        let checker: any RequestChecking
        let script: @Sendable (Int) -> LLMTurn
        let n = LockedBox(0)
        let extraFromSecondCall: String?
        init(_ checker: any RequestChecking, extraFromSecondCall: String? = nil, _ script: @escaping @Sendable (Int) -> LLMTurn) {
            self.checker = checker; self.script = script; self.extraFromSecondCall = extraFromSecondCall
        }
        func complete(system: String, messages: [ChatMessage], tools: [ToolSpec]) async throws -> LLMTurn {
            var strings = [system] + messages.map { RAIdioAgentTests.text($0) } + tools.map { $0.description }
            if n.value >= 1, let extraFromSecondCall { strings.append(extraFromSecondCall) }
            let body = try JSONEncoder().encode(["messages": strings])
            try checker.check(body)
            var k = 0
            n.mutate { $0 += 1; k = $0 }
            return script(k)
        }
    }

    final class FakeWriter: RAIdioPlaylistWriting, @unchecked Sendable {
        let created = LockedBox<[(name: String, isPublic: Bool)]>([])
        let added = LockedBox<[[String]]>([])
        func createPlaylist(name: String, description: String?, isPublic: Bool) async throws -> Playlist {
            created.mutate { $0.append((name, isPublic)) }
            let json = #"{"id": "new1", "name": "\#(name)", "uri": "spotify:playlist:new1", "owner": {"id": "me"}}"#
            return try SpotifyAPI.decoder.decode(Playlist.self, from: Data(json.utf8))
        }
        func addItems(playlistID: String, uris: [String], position: Int?) async throws -> String {
            added.mutate { $0.append(uris) }
            return "snap"
        }
    }

    static func picks(_ n: Int) -> [Pick] { (1...n).map { Pick(artist: "Artist \($0)", title: "Song \($0)") } }
    static func picksTurn(_ picks: [Pick], summary: String = "Rainy kitchen") -> LLMTurn {
        .picks(picks, summary: summary, call: ToolCall(id: "call_picks", name: "submit_picks", arguments: [:]))
    }

    static func agent(_ provider: any LLMProvider, resolver: FakeResolver = FakeResolver(),
                      listenBrainz: (any RAIdioListenBrainz)? = FakeListenBrainz(), username: String? = "listener",
                      taste: String = "", writer: FakeWriter = FakeWriter(), names: Set<String> = [],
                      guardInstance: RAIdioRequestGuard = RAIdioRequestGuard()) -> RAIdioAgent {
        RAIdioAgent(makeProvider: { _ in provider },
                    listenBrainz: { listenBrainz }, listenBrainzUsername: { username }, tasteDescription: { taste },
                    resolver: resolver, playlists: writer, spotifyNames: { names }, requestGuard: guardInstance)
    }

    static func text(_ m: ChatMessage) -> String {
        switch m {
        case .user(let s): s
        case .assistant(let t, let calls): (t ?? "") + calls.map { "\($0.arguments)" }.joined()
        case .toolResult(_, _, let c): c
        }
    }

    // MARK: Over-generate, resolve locally, trim

    @Test func asksForThirtyPercentMoreAndTrimsLocally() async throws {
        let provider = FakeProvider { _, _ in Self.picksTurn(Self.picks(33)) }
        let resolver = FakeResolver { p in ["Song 2", "Song 4", "Song 6", "Song 8", "Song 10"].contains(p.title) ? .miss : .found(D.track(p.artist, p.title)) }
        let result = try await Self.agent(provider, resolver: resolver).propose(prompt: "rainy sunday", targetCount: 25)
        guard case .user(let first) = provider.calls.value[0].messages[0] else { Issue.record("expected user text"); return }
        #expect(first.hasPrefix("rainy sunday"))
        #expect(first.contains("33"))
        #expect(resolver.lookups.value.count == 33)
        #expect(result.tracks.count == 25)
        #expect(result.tracks.first?.name == "Song 1")
        #expect(result.tracks.map(\.name).contains("Song 3"))
        #expect(!result.tracks.map(\.name).contains("Song 2"))
        #expect(result.summary == "Rainy kitchen")
    }

    @Test(arguments: [(10, 13), (25, 33), (1, 2), (20, 26)])
    func pickCountIsTheCeilingOfThirtyPercentMore(_ target: Int, _ asked: Int) {
        #expect(RAIdioAgent.pickCount(for: target) == asked)
    }

    @Test func aShortListIsNeverToppedUpOrReported() async throws {
        let provider = FakeProvider { _, _ in Self.picksTurn(Self.picks(33)) }
        let resolver = FakeResolver { p in Int(p.title.split(separator: " ")[1])! > 13 ? .miss : .found(D.track(p.artist, p.title)) }
        let agent = Self.agent(provider, resolver: resolver)
        let result = try await agent.propose(prompt: "rainy sunday", targetCount: 25)
        #expect(result.tracks.count == 13)
        #expect(provider.calls.value.count == 1)

        // Refine: the model hears only the neutral receipt, never which songs were missing.
        _ = try await agent.refine("less obvious")
        let messages = provider.calls.value[1].messages
        let receipts = messages.compactMap { m -> String? in if case .toolResult(_, "submit_picks", let c) = m { c } else { nil } }
        #expect(receipts == [RAIdioPrompts.picksReceived])
        let notFromModel = messages.filter { if case .assistant = $0 { false } else { true } }
        #expect(!notFromModel.contains { Self.text($0).contains("Song 20") })
        #expect(!notFromModel.contains { Self.text($0).contains("13") })
    }

    @Test func duplicatesAndUnplayableSongsAreDropped() async throws {
        let provider = FakeProvider { _, _ in
            Self.picksTurn([Pick(artist: "A", title: "One"), Pick(artist: "A", title: "One (Remastered)"),
                            Pick(artist: "B", title: "Two"), Pick(artist: "C", title: "Three")])
        }
        let resolver = FakeResolver { p in
            switch p.title {
            case "One", "One (Remastered)": .found(D.track("A", "One", id: "same"))
            case "Two": .found(D.track("B", "Two", playable: false))
            default: .found(D.track(p.artist, p.title))
            }
        }
        let result = try await Self.agent(provider, resolver: resolver).propose(prompt: "x", targetCount: 3)
        #expect(result.tracks.map(\.name) == ["One", "Three"])
    }

    @Test func resolvesAtMostFourAtOnce() async throws {
        let provider = FakeProvider { _, _ in Self.picksTurn(Self.picks(13)) }
        let resolver = FakeResolver(delay: .milliseconds(20))
        _ = try await Self.agent(provider, resolver: resolver).propose(prompt: "x", targetCount: 10)
        #expect(resolver.inFlight.value.peak <= 4)
        #expect(resolver.inFlight.value.peak > 1)
    }

    @Test func moreThanHalfFailingIsSpotifyBusy() async throws {
        let provider = FakeProvider { _, _ in Self.picksTurn(Self.picks(10)) }
        let busy = FakeResolver { p in Int(p.title.split(separator: " ")[1])! <= 6 ? .failed : .found(D.track(p.artist, p.title)) }
        await #expect(throws: RAIdioError.spotifyBusy) {
            _ = try await Self.agent(provider, resolver: busy).propose(prompt: "x", targetCount: 8)
        }
        // Exactly half failing still shows what was found.
        let half = FakeResolver { p in Int(p.title.split(separator: " ")[1])! <= 5 ? .failed : .found(D.track(p.artist, p.title)) }
        let result = try await Self.agent(provider, resolver: half).propose(prompt: "x", targetCount: 8)
        #expect(result.tracks.count == 5)
    }

    @Test func nothingFoundIsNoMatches() async throws {
        let provider = FakeProvider { _, _ in Self.picksTurn(Self.picks(4)) }
        await #expect(throws: RAIdioError.noMatches) {
            _ = try await Self.agent(provider, resolver: FakeResolver { _ in .miss }).propose(prompt: "x", targetCount: 3)
        }
    }

    // MARK: Tools

    @Test func toolsWithoutUsername() async throws {
        #expect(RAIdioTools.specs(username: false).map(\.name) == ["similar_artists", "artist_top_tracks", "submit_picks"])
    }

    @Test func toolsWithUsername() async throws {
        #expect(RAIdioTools.specs(username: true).map(\.name) ==
                ["similar_artists", "artist_top_tracks", "my_top_artists", "my_recent_listens", "my_top_albums", "submit_picks"])
    }

    @Test func offeredToolsFollowTheUsername() async throws {
        func names(username: String?) async throws -> [String] {
            let provider = FakeProvider { _, _ in Self.picksTurn(Self.picks(2)) }
            _ = try await Self.agent(provider, username: username).propose(prompt: "x", targetCount: 1)
            return provider.calls.value[0].tools.map(\.name)
        }
        #expect(try await names(username: "listener") == RAIdioTools.specs(username: true).map(\.name))
        #expect(try await names(username: nil) == RAIdioTools.specs(username: false).map(\.name))
        #expect(try await names(username: "  ") == RAIdioTools.specs(username: false).map(\.name))
    }

    @Test func rangeEnumIsTheFourListenBrainzRanges() throws {
        let top = try #require(RAIdioTools.specs(username: true).first { $0.name == "my_top_artists" })
        let values = top.parameters["properties"]?["range"]?["enum"]
        #expect(values == ["this_week", "this_month", "this_year", "all_time"])
    }

    /// A ListenBrainz result naming "Kid A" passes although Spotify's library also holds "Kid A".
    @Test func toolResultsAreAllowedText() async throws {
        let g = RAIdioRequestGuard()
        let agent = RAIdioAgent(makeProvider: { checker in
                                    CheckingProvider(checker) { n in
                                        n == 1 ? .toolCalls([ToolCall(id: "c1", name: "my_top_albums", arguments: ["range": "all_time"])])
                                               : Self.picksTurn(Self.picks(2))
                                    }
                                },
                                listenBrainz: { FakeListenBrainz() }, listenBrainzUsername: { "listener" }, tasteDescription: { "" },
                                resolver: FakeResolver(), playlists: FakeWriter(),
                                spotifyNames: { ["Kid A", "Radiohead"] }, requestGuard: g)
        let result = try await agent.propose(prompt: "moody electronica", targetCount: 1)
        #expect(result.tracks.count == 1)
    }

    /// A library name that came from neither the user nor ListenBrainz is still refused: the provider
    /// puts "Secret Album" into the second request, where nothing allowed it.
    @Test func libraryNameNotInLBStillBlocked() async throws {
        let g = RAIdioRequestGuard()
        let agent = RAIdioAgent(makeProvider: { checker in
                                    CheckingProvider(checker, extraFromSecondCall: "Secret Album") { n in
                                        n == 1 ? .toolCalls([ToolCall(id: "c1", name: "similar_artists", arguments: ["name": "Portishead"])])
                                               : Self.picksTurn(Self.picks(2))
                                    }
                                },
                                listenBrainz: { FakeListenBrainz() }, listenBrainzUsername: { "listener" }, tasteDescription: { "" },
                                resolver: FakeResolver(), playlists: FakeWriter(),
                                spotifyNames: { ["Secret Album"] }, requestGuard: g)
        await #expect(throws: RAIdioError.blockedSpotifyData) {
            _ = try await agent.propose(prompt: "moody electronica", targetCount: 1)
        }
    }

    @Test func typedTasteSentAsUserText() async throws {
        let provider = FakeProvider { _, _ in Self.picksTurn(Self.picks(2)) }
        _ = try await Self.agent(provider, taste: "  love slow trip-hop  ").propose(prompt: "rainy sunday", targetCount: 1)
        guard case .user(let first) = provider.calls.value[0].messages[0] else { Issue.record("expected user text"); return }
        #expect(first.hasPrefix("About my taste: love slow trip-hop\n\nrainy sunday"))
        #expect(!RAIdioPrompts.system.contains("Last.fm"))
        // Empty taste adds nothing.
        let plain = FakeProvider { _, _ in Self.picksTurn(Self.picks(2)) }
        _ = try await Self.agent(plain).propose(prompt: "rainy sunday", targetCount: 1)
        guard case .user(let p) = plain.calls.value[0].messages[0] else { return }
        #expect(p.hasPrefix("rainy sunday") && !p.contains("About my taste"))
    }

    /// Taste the user typed may name a library song; typed text is allowed.
    @Test func typedTasteMayNameALibrarySong() async throws {
        let agent = RAIdioAgent(makeProvider: { checker in CheckingProvider(checker) { _ in Self.picksTurn(Self.picks(2)) } },
                                listenBrainz: { nil }, listenBrainzUsername: { nil }, tasteDescription: { "I adore Glory Box" },
                                resolver: FakeResolver(), playlists: FakeWriter(),
                                spotifyNames: { ["Glory Box"] }, requestGuard: RAIdioRequestGuard())
        let result = try await agent.propose(prompt: "rainy sunday", targetCount: 1)
        #expect(result.tracks.count == 1)
    }

    @Test func sharedGuardSeesBothAgents() async throws {
        let g = RAIdioRequestGuard()
        let provider = FakeProvider { _, _ in Self.picksTurn(Self.picks(2)) }
        let a = Self.agent(provider, guardInstance: g), b = Self.agent(provider, guardInstance: g)
        #expect(a.requestGuard === g)
        #expect(b.requestGuard === a.requestGuard)
    }

    @Test func toolCallsAreAnsweredFromListenBrainz() async throws {
        let provider = FakeProvider { n, _ in
            n == 1 ? .toolCalls([ToolCall(id: "c1", name: "similar_artists", arguments: ["name": "Portishead"])])
                   : Self.picksTurn(Self.picks(2))
        }
        _ = try await Self.agent(provider).propose(prompt: "x", targetCount: 1)
        let second = provider.calls.value[1].messages
        guard case .toolResult(let id, let name, let content) = second.last! else { Issue.record("expected a tool result"); return }
        #expect(id == "c1")
        #expect(name == "similar_artists")
        #expect(content.contains("Massive Attack"))
    }

    @Test func aFailingToolAnswersWithAnErrorAndTheLoopGoesOn() async throws {
        let provider = FakeProvider { n, _ in
            n == 1 ? .toolCalls([ToolCall(id: "c1", name: "similar_artists", arguments: ["name": "X"]),
                                 ToolCall(id: "c2", name: "no_such_tool", arguments: [:])])
                   : Self.picksTurn(Self.picks(2))
        }
        let result = try await Self.agent(provider, listenBrainz: FakeListenBrainz(fail: true)).propose(prompt: "x", targetCount: 1)
        #expect(result.tracks.count == 1)
        let results = provider.calls.value[1].messages.suffix(2)
        #expect(results.count == 2)
        #expect(results.allSatisfy { if case .toolResult = $0 { true } else { false } })
    }

    @Test func toolLoopStopsAfterEightTurns() async throws {
        let provider = FakeProvider { _, _ in .toolCalls([ToolCall(id: UUID().uuidString, name: "similar_artists", arguments: ["name": "A"])]) }
        await #expect(throws: RAIdioError.tooManySteps) {
            _ = try await Self.agent(provider).propose(prompt: "x", targetCount: 5)
        }
        #expect(provider.calls.value.count == 8)
    }

    @Test func aTextReplyIsNudgedAndCountsAsATurn() async throws {
        let provider = FakeProvider { n, _ in n == 1 ? .text("Here are some ideas...") : Self.picksTurn(Self.picks(2)) }
        _ = try await Self.agent(provider).propose(prompt: "x", targetCount: 1)
        #expect(provider.calls.value.count == 2)
        guard case .user(let nudge) = provider.calls.value[1].messages.last! else { Issue.record("expected a nudge"); return }
        #expect(nudge == RAIdioPrompts.nudge)
    }

    // MARK: Keys and the guard

    @Test func noKeyThrowsNoKey() async throws {
        let agent = RAIdioAgent(makeProvider: { _ in throw RAIdioError.noKey }, listenBrainz: { nil }, listenBrainzUsername: { nil }, tasteDescription: { "" },
                                resolver: FakeResolver(), playlists: FakeWriter(), spotifyNames: { [] }, requestGuard: RAIdioRequestGuard())
        await #expect(throws: RAIdioError.noKey) { _ = try await agent.propose(prompt: "x") }
    }

    @Test func aSpotifyLinkInThePromptIsNeverSent() async throws {
        let stub = Stub()
        stub.handler = { req in (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data()) }
        let agent = RAIdioAgent(makeProvider: { checker in
                                    try LLMProviders.make(kind: .anthropic, model: "", compatibleBaseURL: nil,
                                                          key: { _ in D.fakeKey }, checker: checker, session: stub.session)
                                }, listenBrainz: { nil }, listenBrainzUsername: { nil }, tasteDescription: { "" },
                                resolver: FakeResolver(), playlists: FakeWriter(), spotifyNames: { [] }, requestGuard: RAIdioRequestGuard())
        await #expect(throws: RAIdioError.blockedSpotifyData) {
            _ = try await agent.propose(prompt: "like https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")
        }
        #expect(stub.requests.isEmpty)
    }

    /// End to end through the real Anthropic provider and guard: songs Spotify found carry
    /// Spotify's spelling, and refining still works because those names came from the model.
    @Test func refineThroughTheRealGuard() async throws {
        let stub = Stub()
        let turn = LockedBox(0)
        stub.handler = { req in
            turn.mutate { $0 += 1 }
            let picks = #"{"type":"message","role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","id":"toolu_\#(turn.value)","name":"submit_picks","input":{"summary":"Fog","picks":[{"artist":"Portishead","title":"Wandering star"},{"artist":"Lamb","title":"Gorecki"}]}}]}"#
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(picks.utf8))
        }
        // Spotify answers with its own capitalisation; the library holds unrelated names too.
        let resolver = FakeResolver { p in .found(D.track(p.artist, p.title == "Wandering star" ? "Wandering Star" : p.title)) }
        let agent = RAIdioAgent(makeProvider: { checker in
                                    try LLMProviders.make(kind: .anthropic, model: "", compatibleBaseURL: nil,
                                                          key: { _ in D.fakeKey }, checker: checker, session: stub.session)
                                }, listenBrainz: { nil }, listenBrainzUsername: { nil }, tasteDescription: { "" },
                                resolver: resolver, playlists: FakeWriter(),
                                spotifyNames: { ["Secret Library Song", "Tool", "Air"] }, requestGuard: RAIdioRequestGuard())
        let first = try await agent.propose(prompt: "foggy morning", targetCount: 2)
        #expect(first.tracks.map(\.name) == ["Wandering Star", "Gorecki"])
        let second = try await agent.refine("more Portishead-adjacent")
        #expect(second.tracks.count == 2)
        #expect(stub.requests.count == 2)
        let body = String(decoding: StubURLProtocol.body(of: stub.requests[1]), as: UTF8.self)
        #expect(body.contains("more Portishead-adjacent"))
        #expect(!body.contains("Secret Library Song"))
        #expect(!body.contains("spotify:"))
    }

    // MARK: Summary and save

    @Test func anEmptySummaryFallsBackToThePrompt() async throws {
        let provider = FakeProvider { _, _ in Self.picksTurn(Self.picks(2), summary: "  ") }
        let result = try await Self.agent(provider).propose(prompt: "  Rainy Sunday cooking  ", targetCount: 1)
        #expect(result.summary == "Rainy Sunday cooking")
    }

    @Test func saveCreatesAPrivatePlaylistWithTheTracks() async throws {
        let provider = FakeProvider { _, _ in Self.picksTurn(Self.picks(4)) }
        let writer = FakeWriter()
        let agent = Self.agent(provider, writer: writer)
        let result = try await agent.propose(prompt: "x", targetCount: 3)
        let playlist = try await agent.save(name: "Rainy kitchen")
        #expect(playlist.id == "new1")
        #expect(writer.created.value.count == 1)
        #expect(writer.created.value[0].name == "Rainy kitchen")
        #expect(writer.created.value[0].isPublic == false)
        #expect(writer.added.value == [result.tracks.map(\.uri)])
    }

    @Test func saveWithNothingProposedThrows() async throws {
        let agent = Self.agent(FakeProvider { _, _ in .text("") })
        await #expect(throws: RAIdioError.nothingToSave) { _ = try await agent.save(name: "x") }
    }

    @Test func disclosureAcceptancePersistsInSettings() throws {
        let name = "RAIdioAgentTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var settings = Settings(defaults: defaults)
        #expect(settings.raidioDisclosureAccepted == false)
        settings.raidioDisclosureAccepted = true
        #expect(Settings(defaults: defaults).raidioDisclosureAccepted == true)
    }

    /// A refused refine leaves no trace: the next refine neither re-sends nor is blocked by it.
    @Test func aBlockedRefineDoesNotPoisonTheConversation() async throws {
        let stub = Stub()
        stub.handler = { req in
            let picks = #"{"type":"message","role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","id":"toolu_\#(UUID().uuidString)","name":"submit_picks","input":{"summary":"Fog","picks":[{"artist":"Lamb","title":"Gorecki"}]}}]}"#
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(picks.utf8))
        }
        let agent = RAIdioAgent(makeProvider: { checker in
                                    try LLMProviders.make(kind: .anthropic, model: "", compatibleBaseURL: nil,
                                                          key: { _ in D.fakeKey }, checker: checker, session: stub.session)
                                }, listenBrainz: { nil }, listenBrainzUsername: { nil }, tasteDescription: { "" },
                                resolver: FakeResolver(), playlists: FakeWriter(), spotifyNames: { [] }, requestGuard: RAIdioRequestGuard())
        _ = try await agent.propose(prompt: "foggy morning", targetCount: 1)
        await #expect(throws: RAIdioError.blockedSpotifyData) {
            _ = try await agent.refine("like https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC")
        }
        let result = try await agent.refine("slower")
        #expect(result.tracks.count == 1)
        #expect(stub.requests.count == 2)
        let body = String(decoding: StubURLProtocol.body(of: stub.requests[1]), as: UTF8.self)
        #expect(body.contains("slower"))
        #expect(!body.contains("open.spotify.com"))
    }

    @Test func aFailedTurnIsNotKeptInHistory() async throws {
        let fail = LockedBox(false)
        let provider = FakeProvider { _, _ in
            if fail.value { throw RAIdioError.rateLimited }
            return Self.picksTurn(Self.picks(2))
        }
        let agent = Self.agent(provider)
        _ = try await agent.propose(prompt: "x", targetCount: 1)
        fail.mutate { $0 = true }
        await #expect(throws: RAIdioError.rateLimited) { _ = try await agent.refine("first try") }
        fail.mutate { $0 = false }
        _ = try await agent.refine("second try")
        let sent = provider.calls.value.last!.messages
        #expect(!sent.contains { Self.text($0).contains("first try") })
    }

    @Test func anEmptyTextTurnAddsNoEmptyAssistantMessage() async throws {
        let provider = FakeProvider { n, _ in n == 1 ? .text("") : Self.picksTurn(Self.picks(2)) }
        _ = try await Self.agent(provider).propose(prompt: "x", targetCount: 1)
        let sent = provider.calls.value[1].messages
        #expect(!sent.contains { if case .assistant(let t, let c) = $0 { (t ?? "").isEmpty && c.isEmpty } else { false } })
    }

    @Test func extraPicksBeyondTheAskAreNeverLookedUp() async throws {
        let provider = FakeProvider { _, _ in Self.picksTurn(Self.picks(50)) }
        let resolver = FakeResolver()
        let result = try await Self.agent(provider, resolver: resolver).propose(prompt: "x", targetCount: 10)
        #expect(resolver.lookups.value.count == 13)
        #expect(result.tracks.count == 10)
    }

    /// A failed propose keeps the previous conversation, its prompt and its size.
    @Test func aFailedProposeKeepsThePreviousConversation() async throws {
        let fail = LockedBox(false)
        let provider = FakeProvider { _, _ in
            if fail.value { throw RAIdioError.rateLimited }
            return Self.picksTurn(Self.picks(13), summary: "")
        }
        let agent = Self.agent(provider)
        _ = try await agent.propose(prompt: "first idea", targetCount: 10)
        fail.mutate { $0 = true }
        await #expect(throws: RAIdioError.rateLimited) { _ = try await agent.propose(prompt: "second idea", targetCount: 2) }
        fail.mutate { $0 = false }
        let result = try await agent.refine("slower")
        let sent = provider.calls.value.last!.messages
        guard case .user(let first) = sent[0] else { Issue.record("expected user text"); return }
        #expect(first.hasPrefix("first idea"))
        #expect(!sent.contains { Self.text($0).contains("second idea") })
        #expect(result.tracks.count == 10)
        #expect(result.summary == "first idea")
    }
}
