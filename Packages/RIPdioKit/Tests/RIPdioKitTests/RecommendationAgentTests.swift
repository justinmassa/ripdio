import Foundation
import Testing
@testable import RIPdioKit

/// A model that behaves like an HTTP provider: it encodes everything it would send (system text,
/// every message, every tool's name, description and schema) and hands those bytes to the checker
/// it was built with before answering from a script.
final class RecordingLLM: LLMProvider, @unchecked Sendable {
    let checker: any RequestChecking
    let bodies = LockedBox<[String]>([])
    let requests = LockedBox<[[ChatMessage]]>([])
    private let script: @Sendable (Int) throws -> LLMTurn

    init(_ checker: any RequestChecking, _ script: @escaping @Sendable (Int) throws -> LLMTurn) {
        self.checker = checker; self.script = script
    }

    func complete(system: String, messages: [ChatMessage], tools: [ToolSpec]) async throws -> LLMTurn {
        let body: JSONValue = [
            "system": .string(system),
            "messages": .array(messages.map { .string(Self.text($0)) }),
            "tools": .array(tools.map { ["name": .string($0.name), "description": .string($0.description), "parameters": $0.parameters] }),
        ]
        let data = try JSONValue.encoder.encode(body)
        try checker.check(data)
        var n = 0
        bodies.mutate { $0.append(String(decoding: data, as: UTF8.self)); n = $0.count }
        requests.mutate { $0.append(messages) }
        return try script(n)
    }

    static func text(_ m: ChatMessage) -> String {
        switch m {
        case .user(let s): s
        case .assistant(let t, let calls): (t ?? "") + calls.map { $0.arguments.jsonString() }.joined()
        case .toolResult(_, _, let c): c
        }
    }

    /// The user text of the first message of request `i`.
    func firstUserText(_ i: Int) -> String {
        guard case .user(let s) = requests.value[i].first else { return "" }
        return s
    }
}

enum RecTestData {
    static func picks(_ n: Int, from: Int = 1) -> [RecommendationPick] {
        (from..<(from + n)).map { RecommendationPick(artist: "Artist \($0)", album: "Album \($0)", reason: "Reason \($0)") }
    }

    static func albumsArg(_ picks: [RecommendationPick]) -> JSONValue {
        ["albums": .array(picks.map { p in
            var o: [String: JSONValue] = ["artist": .string(p.artist), "album": .string(p.album)]
            if let r = p.reason { o["reason"] = .string(r) }
            return .object(o)
        })]
    }

    static func submit(_ picks: [RecommendationPick]) -> LLMTurn {
        .toolCalls([ToolCall(id: "call_\(picks.count)", name: RecommendationAgent.submitAlbums, arguments: albumsArg(picks))])
    }

    static let profile = TasteProfile(recent: ["Portishead – Dummy"], topArtistsMonth: ["Bonobo"], topArtistsAllTime: [],
                                      topAlbumsYear: [], topAlbumsAllTime: [], typed: "late night")

    static func agent(_ llm: @escaping @Sendable (any RequestChecking) -> RecordingLLM,
                      guardInstance: RAIdioRequestGuard = RAIdioRequestGuard(),
                      names: Set<String> = []) -> RecommendationAgent {
        RecommendationAgent(makeProvider: { llm($0) }, requestGuard: guardInstance, spotifyNames: { names })
    }
}

@Suite struct RecommendationAgentTests {
    typealias R = RecTestData

    /// The provider is built once per `recommend`; the test reads it back through this box.
    final class Built: @unchecked Sendable {
        let box = LockedBox<RecordingLLM?>(nil)
        var llm: RecordingLLM { box.value! }
        func make(_ script: @escaping @Sendable (Int) throws -> LLMTurn) -> @Sendable (any RequestChecking) -> RecordingLLM {
            { checker in
                let l = RecordingLLM(checker, script)
                self.box.mutate { $0 = l }
                return l
            }
        }
    }

    @Test func agentParsesToolCall() async throws {
        let built = Built()
        // 17 of 50 is a third or more: taken as is.
        let agent = R.agent(built.make { _ in R.submit(R.picks(17)) })
        let out = try await agent.recommend(profile: R.profile, exclude: [], count: 50)
        #expect(out == R.picks(17))
        #expect(out[0].reason == "Reason 1")
        #expect(built.llm.bodies.value.count == 1)
        let first = built.llm.firstUserText(0)
        #expect(first.hasPrefix(R.profile.promptText))
        #expect(first.contains("50"))
    }

    @Test func agentParsesJSONText() async throws {
        let json = #"Here you go: ```json {"albums": [{"artist": "Lamb", "album": "Fear of Fours", "reason": "Trip hop with jazz bones"}, {"artist": "Tricky", "album": "Maxinquaye"}]} ```"#
        let built = Built()
        let out = try await R.agent(built.make { _ in .text(json) }).recommend(profile: R.profile, exclude: [], count: 2)
        // A pick with no reason is dropped.
        #expect(out == [RecommendationPick(artist: "Lamb", album: "Fear of Fours", reason: "Trip hop with jazz bones")])
        // A bare array works too.
        #expect(RecommendationAgent.parse(.text(#"[{"artist": "Lamb", "album": "Lamb", "reason": "Warm"}]"#)) == [RecommendationPick(artist: "Lamb", album: "Lamb", reason: "Warm")])
        #expect(RecommendationAgent.parse(.text("I like Lamb.")) == nil)
    }

    @Test func reasonsAreClampedAndBlanksDropped() {
        let long = "one two three four five six seven eight nine ten eleven twelve thirteen fourteen"
        let turn = LLMTurn.toolCalls([ToolCall(id: "c", name: RecommendationAgent.submitAlbums, arguments: [
            "albums": [["artist": "A", "album": "B", "reason": .string(long)], ["artist": " ", "album": "C"], ["artist": "D", "album": "E", "reason": " "]],
        ])])
        let out = RecommendationAgent.parse(turn)
        // A blank reason is no reason: the pick is dropped.
        #expect(out == [RecommendationPick(artist: "A", album: "B", reason: "one two three four five six seven eight nine ten eleven twelve")])
    }

    @Test func agentNudgesOnPlainText() async throws {
        let built = Built()
        let out = try await R.agent(built.make { n in n == 1 ? .text("Let me think about Lamb.") : R.submit(R.picks(20)) })
            .recommend(profile: R.profile, exclude: [], count: 50)
        #expect(out.count == 20)
        #expect(built.llm.bodies.value.count == 2)
        let second = built.llm.requests.value[1]
        guard case .user(let nudge) = second.last else { Issue.record("expected a nudge"); return }
        #expect(nudge == RecommendationPrompts.nudge)
    }

    @Test func agentTruncatedReplyRetriesSmaller() async throws {
        let built = Built()
        let out = try await R.agent(built.make { n in
            if n == 1 { throw RAIdioError.badResponse }
            return R.submit(R.picks(30))
        }).recommend(profile: R.profile, exclude: [], count: 50)
        #expect(out.count == 30)
        // Both requests were sent; the first answer was unreadable.
        #expect(built.llm.requests.value.count == 2)
        #expect(built.llm.firstUserText(0).contains("Suggest 50 albums"))
        #expect(built.llm.firstUserText(1).contains("Suggest 30 albums"))
        // The retry starts over: no truncated blob, no nudge.
        #expect(built.llm.requests.value[1].count == 1)
    }

    @Test func truncatedToolArgumentsAlsoRetrySmaller() async throws {
        let built = Built()
        let out = try await R.agent(built.make { n in
            // OpenAI's decoder turns unparseable arguments into an empty object.
            if n == 1 { return .toolCalls([ToolCall(id: "c", name: RecommendationAgent.submitAlbums, arguments: [:])]) }
            if n == 2 { return .text(#"{"albums": [{"artist": "Lamb", "album": "Fe"#) }
            return R.submit(R.picks(30))
        }).recommend(profile: R.profile, exclude: [], count: 50)
        #expect(out.count == 30)
        #expect(built.llm.firstUserText(1).contains("Suggest 30 albums"))
        #expect(built.llm.firstUserText(2).contains("Suggest 30 albums"))
        #expect(built.llm.requests.value[2].count == 1)
    }

    @Test func agentGivesUpAfterThreeTurns() async throws {
        let built = Built()
        let agent = R.agent(built.make { _ in .text("Hmm.") })
        await #expect(throws: RAIdioError.tooManySteps) {
            _ = try await agent.recommend(profile: R.profile, exclude: [], count: 50)
        }
        #expect(built.llm.bodies.value.count == RecommendationAgent.maxTurns)
        #expect(RecommendationAgent.maxTurns == 3)
    }

    @Test func otherProviderErrorsPropagateAtOnce() async throws {
        let built = Built()
        let agent = R.agent(built.make { _ in throw RAIdioError.keyRejected })
        await #expect(throws: RAIdioError.keyRejected) {
            _ = try await agent.recommend(profile: R.profile, exclude: [], count: 50)
        }
        #expect(built.llm.requests.value.count == 1)
    }

    @Test func agentRequestPassesGuard() async throws {
        let seen = LockedBox(0)
        let g = RAIdioRequestGuard(observer: { _ in seen.mutate { $0 += 1 } })
        let built = Built()
        _ = try await R.agent(built.make { n in n == 1 ? .text("thinking") : R.submit(R.picks(20)) }, guardInstance: g)
            .recommend(profile: R.profile, exclude: [], count: 50)
        #expect(seen.value == 2)
        #expect(built.llm.bodies.value.count == 2)
    }

    @Test func spotifyOnlyNameIsBlocked() async throws {
        // The guard is real. Spotify names that also appear in RIPdio's own text (here "50" and
        // "albums" in the instruction line) or in the profile are allowed; a Spotify-only name is not.
        let g = RAIdioRequestGuard()
        let built = Built()
        let profile = TasteProfile(recent: [], topArtistsMonth: [], topArtistsAllTime: [], topAlbumsYear: [],
                                   topAlbumsAllTime: [], typed: "late night")
        _ = try await R.agent(built.make { _ in R.submit(R.picks(1)) }, guardInstance: g,
                              names: ["Hidden Gem", "late night", "50", "albums"])
            .recommend(profile: profile, exclude: [], count: 50)
        #expect(!built.llm.bodies.value[0].contains("Hidden Gem"))
        // And the guard still blocks the Spotify-only name if anything tried to send it.
        #expect(throws: RAIdioError.blockedSpotifyData) { try g.check(Data(#"{"x":"Hidden Gem"}"#.utf8)) }
    }

    @Test func exclusionLinesAreArtistDashAlbumOnly() async throws {
        let built = Built()
        let exclude = [RecommendationPick(artist: "Radiohead", album: "Kid A", reason: "secret reason words")]
        _ = try await R.agent(built.make { _ in R.submit(R.picks(1)) }).recommend(profile: R.profile, exclude: exclude, count: 50)
        let text = built.llm.firstUserText(0)
        #expect(text.contains("- Radiohead – Kid A"))
        #expect(!text.contains("secret reason words"))
    }
}
