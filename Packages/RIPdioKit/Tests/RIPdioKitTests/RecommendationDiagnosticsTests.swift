import Foundation
import Testing
@testable import RIPdioKit

/// A model that also reports why each reply stopped, as the HTTP providers do.
final class StopReasonLLM: LLMProvider, @unchecked Sendable {
    let requests = LockedBox<[[ChatMessage]]>([])
    private let script: @Sendable (Int) throws -> (LLMTurn, String?)
    init(_ script: @escaping @Sendable (Int) throws -> (LLMTurn, String?)) { self.script = script }

    func complete(system: String, messages: [ChatMessage], tools: [ToolSpec]) async throws -> LLMTurn {
        try await completeWithInfo(system: system, messages: messages, tools: tools).0
    }

    func completeWithInfo(system: String, messages: [ChatMessage], tools: [ToolSpec]) async throws -> (LLMTurn, LLMTurnInfo?) {
        var n = 0
        requests.mutate { $0.append(messages); n = $0.count }
        let (turn, stop) = try script(n)
        return (turn, LLMTurnInfo(provider: "anthropic", model: "test-model", stopReason: stop))
    }

    func firstUserText(_ i: Int) -> String {
        guard case .user(let s) = requests.value[i].first else { return "" }
        return s
    }
}

@Suite struct RecommendationDiagnosticsTests {
    typealias R = RecTestData

    func agent(_ llm: StopReasonLLM) -> RecommendationAgent {
        RecommendationAgent(makeProvider: { _ in llm }, requestGuard: RAIdioRequestGuard(), spotifyNames: { [] })
    }

    // MARK: A reply that ran out of room

    @Test func aCutOffSubmissionIsAskedAgainForFewer() async throws {
        let llm = StopReasonLLM { n in n == 1 ? (R.submit(R.picks(2)), "max_tokens") : (R.submit(R.picks(30, from: 10)), "tool_use") }
        let out = try await agent(llm).recommend(profile: R.profile, exclude: [], count: 50)
        #expect(out == R.picks(30, from: 10))
        #expect(llm.requests.value.count == 2)
        #expect(llm.firstUserText(1).contains(RecommendationPrompts.instruction(30)))
    }

    @Test func aCutOffSubmissionAtTheSmallerSizeIsKept() async throws {
        let llm = StopReasonLLM { _ in (R.submit(R.picks(12)), "max_tokens") }
        let out = try await agent(llm).recommend(profile: R.profile, exclude: [], count: 30)
        #expect(out == R.picks(12))
        #expect(llm.requests.value.count == 1)
    }

    @Test func theCutOffPicksAreKeptWhenTheRetryFindsNothing() async throws {
        let llm = StopReasonLLM { n in n == 1 ? (R.submit(R.picks(4)), "length") : (.text("Sorry."), "end_turn") }
        let out = try await agent(llm).recommend(profile: R.profile, exclude: [], count: 50)
        #expect(out == R.picks(4))
        #expect(llm.requests.value.count == RecommendationAgent.maxTurns)
    }

    @Test func aCompleteReplyIsTakenAsIs() async throws {
        let llm = StopReasonLLM { _ in (R.submit(R.picks(20)), "tool_use") }
        #expect(try await agent(llm).recommend(profile: R.profile, exclude: [], count: 50) == R.picks(20))
        #expect(llm.requests.value.count == 1)
    }

    @Test(arguments: [("max_tokens", true), ("length", true), ("MAX_TOKENS", true), ("tool_use", false),
                      ("end_turn", false), ("STOP", false)])
    func cutOffStopReasons(_ reason: String, _ cut: Bool) {
        #expect(LLMTurnInfo(provider: "p", model: "m", stopReason: reason).wasCutOff == cut)
        #expect(LLMTurnInfo(provider: "p", model: "m", stopReason: nil).wasCutOff == false)
    }

    // MARK: Every provider reports its stop reason

    static func body(_ kind: AIProviderKind) -> String {
        switch kind {
        case .anthropic: #"{"type":"message","role":"assistant","content":[{"type":"text","text":"ok"}],"stop_reason":"max_tokens"}"#
        case .openai, .compatible: #"{"choices":[{"index":0,"finish_reason":"length","message":{"role":"assistant","content":"ok"}}]}"#
        case .gemini: #"{"candidates":[{"content":{"role":"model","parts":[{"text":"ok"}]},"finishReason":"MAX_TOKENS"}]}"#
        }
    }

    @Test(arguments: AIProviderKind.allCases)
    func providersReportProviderModelAndStopReason(_ kind: AIProviderKind) async throws {
        let stub = Stub()
        stub.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(Self.body(kind).utf8))
        }
        let p = try LLMProviders.make(kind: kind, model: "test-model", compatibleBaseURL: URL(string: "http://localhost:11434/v1"),
                                      key: { _ in "k" }, checker: PassChecker(), session: stub.session)
        let (turn, info) = try await p.completeWithInfo(system: "s", messages: [.user("hi")], tools: [])
        #expect(turn == .text("ok"))
        let i = try #require(info)
        #expect(i.model == "test-model")
        #expect(i.provider == (kind == .compatible ? "openai" : kind.rawValue))
        #expect(i.wasCutOff)
        #expect(i.text == "ok")
    }

    @Test func anthropicKeepsTextWrittenBesideAToolCall() throws {
        let json = #"{"content":[{"type":"text","text":"Not much to go on; "},{"type":"text","text":"a start:"},{"type":"tool_use","id":"t","name":"submit_albums","input":{"albums":[]}}],"stop_reason":"tool_use"}"#
        let root = try #require(JSONValue.parse(json))
        #expect(AnthropicProvider.replyText(root) == "Not much to go on; a start:")
        let info = LLMTurnInfo(provider: "anthropic", model: "m", stopReason: "tool_use", text: "Not much\nto go on")
        let line = RecommendationLog.turnLine(turn: 0, asking: 50, info: info, reply: R.submit(R.picks(1)), picks: 1)
        #expect(line.hasSuffix(#" sideText(17)=Not much\nto go on"#))
        // Plain-text replies don't repeat it.
        let text = RecommendationLog.turnLine(turn: 0, asking: 50, info: info, reply: .text("x"), picks: 0)
        #expect(!text.contains("sideText"))
    }

    // MARK: The log lines

    @Test func profileLineHoldsCountsOnly() {
        let p = TasteProfile(recent: ["Portishead – Dummy", "Lamb – Lamb"], topArtistsMonth: ["Bonobo"],
                             topArtistsAllTime: [], topAlbumsYear: [], topAlbumsAllTime: [], typed: "  late night  ")
        let line = RecommendationLog.profileLine(p, exclude: 7, asking: 50)
        #expect(line == "taste profile: recent=2 artistsMonth=1 artistsAllTime=0 albumsYear=0 albumsAllTime=0 typedChars=10 excluded=7 asking=50")
        for secret in ["Portishead", "Dummy", "Bonobo", "late"] { #expect(!line.contains(secret)) }
    }

    @Test func turnLineNamesTheSourceAndCutsTheReplyAt300() {
        let info = LLMTurnInfo(provider: "anthropic", model: "claude-sonnet-5-5", stopReason: "tool_use")
        let line = RecommendationLog.turnLine(turn: 0, asking: 50, info: info, reply: R.submit(R.picks(40)), picks: 40)
        #expect(line.hasPrefix("turn 1: provider=anthropic model=claude-sonnet-5-5 stop=tool_use asked=50 picks=40 from=tool chars="))
        let reply = try! #require(line.range(of: "reply=")).upperBound
        #expect(line[reply...].count == RecommendationLog.rawPrefix)
        #expect(line[reply...].hasPrefix(#"{"albums":[{"album":"Album 1","artist":"Artist 1","reason":"Reason 1"}"#))

        let text = RecommendationLog.turnLine(turn: 1, asking: 30, info: nil, reply: .text("one\ntwo"), picks: 0)
        #expect(text == #"turn 2: provider=unknown model=unknown stop=none asked=30 picks=0 from=text chars=7 reply=one\ntwo"#)
        #expect(!text.contains("\n"))
    }

    @Test func failedLineIsStatusOnly() {
        #expect(RecommendationLog.failedLine(turn: 2, asking: 30, error: .providerFailed(status: 500))
                    == "turn 3: asked=30 failed=providerFailed(status: 500)")
    }
}
