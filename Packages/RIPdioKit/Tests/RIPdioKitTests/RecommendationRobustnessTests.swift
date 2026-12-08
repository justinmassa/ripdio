import Foundation
import Testing
@testable import RIPdioKit

/// Recommendations that came back as two picks (one with a "placeholder" reason), neither found on
/// Spotify, then sat on "Loading…" for a day: room to answer, stub filtering, one follow-up for the
/// rest, and an empty stored batch that no longer counts as current.
@Suite struct RecommendationRobustnessTests {
    typealias R = RecTestData

    // MARK: Output room

    static let pickJSON = #"{"albums":[{"artist":"Artist 1","album":"Album 1","reason":"Reason 1"}]}"#

    static func toolReply(_ kind: AIProviderKind) -> String {
        switch kind {
        case .anthropic:
            #"{"content":[{"type":"tool_use","id":"t","name":"submit_albums","input":\#(pickJSON)}],"stop_reason":"tool_use"}"#
        case .openai, .compatible:
            #"{"choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","content":null,"tool_calls":[{"id":"c","type":"function","function":{"name":"submit_albums","arguments":\#(JSONValue.string(pickJSON).jsonString())}}]}}]}"#
        case .gemini:
            #"{"candidates":[{"content":{"role":"model","parts":[{"functionCall":{"name":"submit_albums","args":\#(pickJSON)}}]},"finishReason":"STOP"}]}"#
        }
    }

    static func provider(_ kind: AIProviderKind, _ checker: any RequestChecking, _ stub: Stub) throws -> any LLMProvider {
        try LLMProviders.make(kind: kind, model: "test-model", compatibleBaseURL: URL(string: "http://localhost:11434/v1"),
                              key: { _ in "k" }, checker: checker, session: stub.session)
    }

    static func body(_ request: URLRequest) throws -> JSONValue {
        try #require(JSONValue.parse(String(decoding: StubURLProtocol.body(of: request), as: UTF8.self)))
    }

    /// The output limit a request body carries, under each provider's own name.
    static func limit(_ kind: AIProviderKind, _ body: JSONValue) -> JSONValue? {
        switch kind {
        case .anthropic: body["max_tokens"]
        case .openai: body["max_completion_tokens"]
        case .compatible: body["max_tokens"]
        case .gemini: body["generationConfig"]?["maxOutputTokens"]
        }
    }

    @Test(arguments: AIProviderKind.allCases)
    func recommendationRequestsCarryTheLargerOutputLimit(_ kind: AIProviderKind) async throws {
        let stub = Stub()
        stub.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(Self.toolReply(kind).utf8))
        }
        let agent = RecommendationAgent(makeProvider: { try Self.provider(kind, $0, stub) },
                                        requestGuard: RAIdioRequestGuard(), spotifyNames: { [] })
        let out = try await agent.recommend(profile: R.profile, exclude: [], count: 1)
        #expect(out == R.picks(1))
        let request = try #require(stub.requests.first)
        let body = try Self.body(request)
        #expect(Self.limit(kind, body) == .number(Double(RecommendationAgent.maxOutputTokens)))
        #expect(RecommendationAgent.maxOutputTokens == 16_000)
        // OpenAI itself gets only its own field; compatible servers only the common one.
        if kind == .openai { #expect(body["max_tokens"] == nil) }
        if kind == .compatible { #expect(body["max_completion_tokens"] == nil) }
        // A long reply gets longer to arrive.
        #expect(request.timeoutInterval == 300)
    }

    @Test(arguments: AIProviderKind.allCases)
    func chatRequestsKeepTheirDefaultLimit(_ kind: AIProviderKind) throws {
        let p = try Self.provider(kind, PassChecker(), Stub()) as! any HTTPLLMProvider
        let request = try p.makeRequest(system: "s", messages: [.user("hi")], tools: [])
        let body = try #require(request.httpBody.flatMap { JSONValue.parse(String(decoding: $0, as: UTF8.self)) })
        switch kind {
        case .anthropic: #expect(body["max_tokens"] == .number(4096))
        case .openai, .compatible: #expect(body["max_tokens"] == nil && body["max_completion_tokens"] == nil)
        case .gemini: #expect(body["generationConfig"] == nil)
        }
        #expect(request.timeoutInterval == 120)
    }

    // MARK: Stub reasons

    @Test func stubReasonsAndMissingNamesAreDropped() {
        let stubs: [JSONValue] = ["placeholder", "Placeholder.", "PLACEHOLDER reason", "TBD", "tbd", "n/a", "N/A.", "",
                                  "  ", "...", "none", "Lorem ipsum dolor", "TODO"]
        var albums: [JSONValue] = stubs.enumerated().map { i, r in
            ["artist": .string("A\(i)"), "album": .string("B\(i)"), "reason": r]
        }
        albums.append(["artist": "No Reason", "album": "At All"])
        albums.append(["artist": "", "album": "No Artist", "reason": "Fine reason"])
        albums.append(["artist": "No Album", "reason": "Fine reason"])
        albums.append(["artist": "Kept", "album": "Album", "reason": "Moody post-punk like what you play"])
        let turn = LLMTurn.toolCalls([ToolCall(id: "c", name: RecommendationAgent.submitAlbums, arguments: ["albums": .array(albums)])])
        #expect(RecommendationAgent.parse(turn) == [RecommendationPick(artist: "Kept", album: "Album",
                                                                       reason: "Moody post-punk like what you play")])
        // A real reason that only mentions a stub word is kept.
        #expect(!RecommendationAgent.isStubReason("Not a placeholder, a gem"))
    }

    // MARK: One follow-up for the rest

    @Test func underAThirdAsksOnceForTheRest() async throws {
        let first: [RecommendationPick] = [RecommendationPick(artist: "Artist 1", album: "Album 1", reason: "Reason 1"),
                                           RecommendationPick(artist: "Artist 2", album: "Album 2", reason: "placeholder")]
        let llm = StopReasonLLM { n in n == 1 ? (R.submit(first), "tool_use") : (R.submit(R.picks(20, from: 10)), "tool_use") }
        let agent = RecommendationAgent(makeProvider: { _ in llm }, requestGuard: RAIdioRequestGuard(), spotifyNames: { [] })
        let out = try await agent.recommend(profile: R.profile, exclude: [], count: 30)
        #expect(out == R.picks(1) + R.picks(20, from: 10))
        #expect(llm.requests.value.count == 2)
        // The follow-up continues the same conversation: the model's own call, answered with the ask.
        let second = llm.requests.value[1]
        #expect(second.count == 3)
        guard case .toolResult(_, _, let ask) = second.last else { Issue.record("expected a tool result"); return }
        #expect(ask == RecommendationPrompts.rest(have: 1, need: 29))
    }

    @Test func theFollowUpIsAskedOnlyOnce() async throws {
        let llm = StopReasonLLM { n in (R.submit(R.picks(2, from: n * 10)), "tool_use") }
        let agent = RecommendationAgent(makeProvider: { _ in llm }, requestGuard: RAIdioRequestGuard(), spotifyNames: { [] })
        let out = try await agent.recommend(profile: R.profile, exclude: [], count: 50)
        #expect(out == R.picks(2, from: 10) + R.picks(2, from: 20))
        #expect(llm.requests.value.count == 2)
    }

    @Test func enoughUsablePicksNeedNoFollowUp() async throws {
        let llm = StopReasonLLM { _ in (R.submit(R.picks(10)), "tool_use") }
        let agent = RecommendationAgent(makeProvider: { _ in llm }, requestGuard: RAIdioRequestGuard(), spotifyNames: { [] })
        #expect(try await agent.recommend(profile: R.profile, exclude: [], count: 30) == R.picks(10))
        #expect(llm.requests.value.count == 1)
    }

    @Test func aFollowUpWithNothingUsableKeepsTheFirstPicks() async throws {
        let llm = StopReasonLLM { n in n == 1 ? (R.submit(R.picks(3)), "tool_use") : (.text("Sorry, that is all."), "end_turn") }
        let agent = RecommendationAgent(makeProvider: { _ in llm }, requestGuard: RAIdioRequestGuard(), spotifyNames: { [] })
        #expect(try await agent.recommend(profile: R.profile, exclude: [], count: 50) == R.picks(3))
        #expect(llm.requests.value.count == 2)
    }

    @Test func onlyStubsEverIsAnErrorNotAnEmptyList() async throws {
        let stub = [RecommendationPick(artist: "Pelican", album: "Some Album", reason: "placeholder")]
        let llm = StopReasonLLM { _ in (R.submit(stub), "tool_use") }
        let agent = RecommendationAgent(makeProvider: { _ in llm }, requestGuard: RAIdioRequestGuard(), spotifyNames: { [] })
        await #expect(throws: RAIdioError.tooManySteps) {
            _ = try await agent.recommend(profile: R.profile, exclude: [], count: 50)
        }
    }

    /// The follow-up sends the model's own picks back, even one Spotify also spells the same way,
    /// and nothing that came only from Spotify.
    @Test func theFollowUpPassesTheGuard() async throws {
        let g = RAIdioRequestGuard()
        let built = RecommendationAgentTests.Built()
        let mine = [RecommendationPick(artist: "Soft Kill", album: "Savior", reason: "Moody post-punk you play")]
        let agent = R.agent(built.make { n in n == 1 ? R.submit(mine) : R.submit(R.picks(20)) }, guardInstance: g,
                            names: ["Soft Kill", "Savior", "Hidden Gem"])
        let out = try await agent.recommend(profile: R.profile, exclude: [], count: 50)
        #expect(out == mine + R.picks(20))
        #expect(built.llm.bodies.value.count == 2)
        #expect(built.llm.bodies.value[1].contains("Soft Kill"))
        #expect(!built.llm.bodies.value.joined().contains("Hidden Gem"))
    }

    // MARK: The feed

    /// The library owns every pick in `range`: each is skipped without a search, as a real
    /// "already saved" or "not on Spotify" batch ends up.
    static func owning(_ range: ClosedRange<Int>) -> LibrarySnapshot {
        LibrarySnapshot(savedAlbums: range.map { Make.album("own-\($0)", "Album \($0)", artist: "Artist \($0)") })
    }

    @Test func anEmptyStoredBatchIsReplacedOnLoad() async throws {
        let rig = FeedRig(library: Self.owning(1...50))
        let feed = rig.feed()
        let first = try await feed.load(force: false)
        #expect(first.isUsedUpEmpty)
        #expect(rig.fakeAgent.calls.value.count == 1)
        // Well inside the 24 hours: still a new batch, sent the first one as already suggested.
        rig.clock.advance(days: 0.1)
        let second = try await feed.load(force: false)
        #expect(rig.fakeAgent.calls.value.count == 2)
        #expect(rig.fakeAgent.calls.value[1].exclude == R.picks(50))
        #expect(second.list.albums.count == 20)
        #expect(second.picks == R.picks(50, from: 51))
        // A batch with albums is reused as before.
        _ = try await feed.load(force: false)
        #expect(rig.fakeAgent.calls.value.count == 2)
        rig.cleanUp()
    }

    @Test func anEmptyStoredBatchBuysNothingWhileQuotaBlocked() async throws {
        let rig = FeedRig(library: Self.owning(1...50))
        let feed = rig.feed()
        let before = try await feed.load(force: false)
        let file = try Data(contentsOf: rig.fileURL)
        rig.quota.mutate { $0 = rig.clock.now.addingTimeInterval(60) }
        await #expect(throws: SpotifyError.rateLimited(retryAfter: 60, quotaExceeded: true)) {
            _ = try await feed.load(force: false)
        }
        #expect(rig.fakeAgent.calls.value.count == 1)
        #expect(await feed.cached() == before)
        #expect(try Data(contentsOf: rig.fileURL) == file)
        rig.cleanUp()
    }

    @Test func anEmptyStoredBatchStillNeedsConsent() async throws {
        let rig = FeedRig(library: Self.owning(1...50))
        let feed = rig.feed()
        _ = try await feed.load(force: false)
        rig.inputs.mutate { $0.disclosureAccepted = false }
        await #expect(throws: DiscoveryError.aiNotAccepted) { _ = try await feed.load(force: false) }
        #expect(rig.fakeAgent.calls.value.count == 1)
        rig.cleanUp()
    }

    @Test func anEmptyListenBrainzBatchTurnsToItsNextPage() async throws {
        let library = LibrarySnapshot(savedAlbums: (1...30).map { Make.album("own-\($0)", "Album \($0)", artist: "Artist \($0)") })
        let rig = FeedRig(inputs: FeedRig.lbInputs, library: library)
        let feed = rig.feed()
        let first = try await feed.load(force: false)
        #expect(first.isUsedUpEmpty)
        let next = try await feed.load(force: false)
        #expect(rig.cf.calls.value == [0, 100])
        #expect(next.list.albums.count == 20)
        rig.cleanUp()
    }

    @Test func zeroPicksAreNeverStored() async throws {
        let rig = FeedRig(agent: FakeAgent { _ in [] })
        let feed = rig.feed()
        await #expect(throws: DiscoveryError.ai(.noMatches)) { _ = try await feed.load(force: false) }
        #expect(!FileManager.default.fileExists(atPath: rig.fileURL.path))
        #expect(await feed.cached() == nil)
        rig.cleanUp()
    }

    @Test func anEmptyFirstListenBrainzPageIsNotStored() async throws {
        let rig = FeedRig(inputs: FeedRig.lbInputs, cf: FakeCF { _ in ([], 0) })
        let feed = rig.feed()
        await #expect(throws: DiscoveryError.listenBrainzNotReady) { _ = try await feed.load(force: false) }
        #expect(!FileManager.default.fileExists(atPath: rig.fileURL.path))
        rig.cleanUp()
    }

    @Test func theFeedSaysWhenTheTasteProfileIsThin() async throws {
        let thin = FeedRig(inputs: RecommendationInputs(username: "rob", taste: "", aiConfigured: true,
                                                        aiIdentity: "anthropic/claude-sonnet-5-5", disclosureAccepted: true))
        let feed = thin.feed()
        #expect(await feed.tasteIsThin == nil)
        _ = try await feed.load(force: false)
        #expect(await feed.tasteIsThin == true)
        thin.cleanUp()

        let typed = FeedRig()
        let typedFeed = typed.feed()
        _ = try await typedFeed.load(force: false)
        #expect(await typedFeed.tasteIsThin == false)
        typed.cleanUp()

        #expect(TasteProfile(topArtistsMonth: ["Bonobo"]).isThin == false)
        #expect(TasteProfile(recent: ["Portishead – Dummy"]).isThin == true)
    }
}
