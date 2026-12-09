import Foundation
import Testing
@testable import RIPdioKit

/// Each provider speaks its own wire format. Requests are checked against the documented shapes;
/// responses are hand-written fixtures in each API's exact shape. No live AI calls.
@Suite struct LLMProviderTests {
    typealias D = RAIdioTestData

    // MARK: Anthropic

    @Test func anthropicRequestShape() throws {
        let r = try D.request(.anthropic, messages: D.conversation)
        #expect(r.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(r.httpMethod == "POST")
        #expect(r.value(forHTTPHeaderField: "x-api-key") == D.fakeKey)
        #expect(r.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        #expect(r.value(forHTTPHeaderField: "content-type") == "application/json")
        #expect(r.value(forHTTPHeaderField: "Authorization") == nil)
        let j = try D.json(r)
        #expect(j["model"] as? String == "claude-sonnet-5-5")
        #expect((j["max_tokens"] as? Int ?? 0) > 0)
        #expect(j["system"] as? String == RAIdioPrompts.system)
        let tools = try #require(j["tools"] as? [[String: Any]])
        let picks = try #require(tools.first { $0["name"] as? String == "submit_picks" })
        #expect((picks["input_schema"] as? [String: Any])?["type"] as? String == "object")

        let messages = try #require(j["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["user", "assistant", "user", "assistant", "user"])
        let toolUse = try #require((messages[1]["content"] as? [[String: Any]])?.last)
        #expect(toolUse["type"] as? String == "tool_use")
        #expect(toolUse["id"] as? String == "call_1")
        #expect((toolUse["input"] as? [String: Any])?["name"] as? String == "Morcheeba")
        let result = try #require((messages[2]["content"] as? [[String: Any]])?.first)
        #expect(result["type"] as? String == "tool_result")
        #expect(result["tool_use_id"] as? String == "call_1")
        // The pick submission's neutral result and the refine share one user turn.
        let last = try #require(messages[4]["content"] as? [[String: Any]])
        #expect(last.map { $0["type"] as? String } == ["tool_result", "text"])
        #expect(last[0]["tool_use_id"] as? String == "call_picks")
        #expect(last[0]["content"] as? String == RAIdioPrompts.picksReceived)
    }

    @Test func anthropicDecodesToolUse() throws {
        let json = """
        {"id": "msg_01", "type": "message", "role": "assistant", "model": "claude-sonnet-5-5",
         "content": [{"type": "text", "text": "Checking ListenBrainz."},
                     {"type": "tool_use", "id": "toolu_01A", "name": "similar_artists", "input": {"name": "Portishead"}}],
         "stop_reason": "tool_use", "usage": {"input_tokens": 10, "output_tokens": 20}}
        """
        let turn = try AnthropicProvider.decode(Data(json.utf8))
        #expect(turn == .toolCalls([ToolCall(id: "toolu_01A", name: "similar_artists", arguments: ["name": "Portishead"])]))
    }

    @Test func anthropicDecodesPicks() throws {
        let json = """
        {"id": "msg_02", "type": "message", "role": "assistant",
         "content": [{"type": "tool_use", "id": "toolu_02", "name": "submit_picks",
                      "input": {"summary": "Rainy kitchen trip-hop",
                                "picks": [{"artist": "Morcheeba", "title": "Trigger Hippie"},
                                          {"artist": "Lamb", "title": "Gorecki"}]}}],
         "stop_reason": "tool_use"}
        """
        guard case .picks(let picks, let summary, let call) = try AnthropicProvider.decode(Data(json.utf8)) else {
            Issue.record("expected picks"); return
        }
        #expect(picks == [Pick(artist: "Morcheeba", title: "Trigger Hippie"), Pick(artist: "Lamb", title: "Gorecki")])
        #expect(summary == "Rainy kitchen trip-hop")
        #expect(call.id == "toolu_02")
    }

    @Test func anthropicDecodesText() throws {
        let json = #"{"type": "message", "role": "assistant", "content": [{"type": "text", "text": "Hello"}], "stop_reason": "end_turn"}"#
        #expect(try AnthropicProvider.decode(Data(json.utf8)) == .text("Hello"))
    }

    // MARK: OpenAI and compatible

    @Test func openAIRequestShape() throws {
        let r = try D.request(.openai, messages: D.conversation)
        #expect(r.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer \(D.fakeKey)")
        let j = try D.json(r)
        #expect(j["model"] as? String == "test-model")
        let tools = try #require(j["tools"] as? [[String: Any]])
        #expect(tools.allSatisfy { $0["type"] as? String == "function" })
        #expect(tools.contains { ($0["function"] as? [String: Any])?["name"] as? String == "submit_picks" })
        let messages = try #require(j["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["system", "user", "assistant", "tool", "assistant", "tool", "user"])
        #expect(messages[0]["content"] as? String == RAIdioPrompts.system)
        let call = try #require((messages[2]["tool_calls"] as? [[String: Any]])?.first)
        #expect(call["id"] as? String == "call_1")
        #expect(call["type"] as? String == "function")
        let fn = try #require(call["function"] as? [String: Any])
        // OpenAI sends and expects arguments as a JSON string.
        let args = try #require(fn["arguments"] as? String)
        #expect(args == #"{"name":"Morcheeba"}"#)
        #expect(messages[3]["tool_call_id"] as? String == "call_1")
        #expect(messages[5]["content"] as? String == RAIdioPrompts.picksReceived)
    }

    @Test func openAIDecodesToolCalls() throws {
        let json = """
        {"id": "chatcmpl-1", "object": "chat.completion", "model": "gpt-x",
         "choices": [{"index": 0, "finish_reason": "tool_calls",
                      "message": {"role": "assistant", "content": null,
                                  "tool_calls": [{"id": "call_abc", "type": "function",
                                                  "function": {"name": "similar_tracks",
                                                               "arguments": "{\\"artist\\":\\"Lamb\\",\\"track\\":\\"Gorecki\\"}"}}]}}]}
        """
        let turn = try OpenAIProvider.decode(Data(json.utf8))
        #expect(turn == .toolCalls([ToolCall(id: "call_abc", name: "similar_tracks",
                                             arguments: ["artist": "Lamb", "track": "Gorecki"])]))
    }

    @Test func openAIDecodesPicksAndText() throws {
        let picksJSON = """
        {"choices": [{"index": 0, "finish_reason": "tool_calls", "message": {"role": "assistant", "content": null,
          "tool_calls": [{"id": "call_p", "type": "function", "function": {"name": "submit_picks",
            "arguments": "{\\"summary\\":\\"Night bus\\",\\"picks\\":[{\\"artist\\":\\"Burial\\",\\"title\\":\\"Archangel\\"}]}"}}]}}]}
        """
        guard case .picks(let picks, let summary, _) = try OpenAIProvider.decode(Data(picksJSON.utf8)) else {
            Issue.record("expected picks"); return
        }
        #expect(picks == [Pick(artist: "Burial", title: "Archangel")])
        #expect(summary == "Night bus")
        let text = #"{"choices": [{"index": 0, "finish_reason": "stop", "message": {"role": "assistant", "content": "Hi"}}]}"#
        #expect(try OpenAIProvider.decode(Data(text.utf8)) == .text("Hi"))
    }

    @Test func compatibleUsesTheBaseURLPlusChatCompletions() throws {
        let r = try D.request(.compatible, messages: [.user("hi")])
        #expect(r.url?.absoluteString == "http://localhost:11434/v1/chat/completions")
        #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer \(D.fakeKey)")
        let slash = try LLMProviders.make(kind: .compatible, model: "m", compatibleBaseURL: URL(string: "https://openrouter.ai/api/v1/"),
                                          key: { _ in D.fakeKey }, checker: PassChecker()) as! any HTTPLLMProvider
        let r2 = try slash.makeRequest(system: "s", messages: [.user("hi")], tools: [])
        #expect(r2.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
    }

    // MARK: Gemini

    @Test func geminiRequestShape() throws {
        let r = try D.request(.gemini, messages: D.conversation)
        #expect(r.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/test-model:generateContent")
        #expect(r.url?.query == nil)
        #expect(r.value(forHTTPHeaderField: "x-goog-api-key") == D.fakeKey)
        let j = try D.json(r)
        let system = try #require(j["systemInstruction"] as? [String: Any])
        #expect(((system["parts"] as? [[String: Any]])?.first)?["text"] as? String == RAIdioPrompts.system)
        let decls = try #require(((j["tools"] as? [[String: Any]])?.first)?["functionDeclarations"] as? [[String: Any]])
        #expect(decls.contains { $0["name"] as? String == "submit_picks" })
        let contents = try #require(j["contents"] as? [[String: Any]])
        #expect(contents.map { $0["role"] as? String } == ["user", "model", "user", "model", "user"])
        let modelParts = try #require(contents[1]["parts"] as? [[String: Any]])
        let callPart = try #require(modelParts.last)
        #expect((callPart["functionCall"] as? [String: Any])?["name"] as? String == "similar_artists")
        #expect(callPart["thoughtSignature"] as? String == "sig-abc")
        let response = try #require(((contents[2]["parts"] as? [[String: Any]])?.first)?["functionResponse"] as? [String: Any])
        #expect(response["name"] as? String == "similar_artists")
        #expect((response["response"] as? [String: Any])?["result"] as? String == "Similar artists: Morcheeba")
        let last = try #require(contents[4]["parts"] as? [[String: Any]])
        #expect(last.count == 2)
        #expect(last[1]["text"] as? String == "rainy sunday")
    }

    /// Gemini rejects an object schema with no properties, so argument-less tools omit it.
    @Test func geminiOmitsParametersForToolsWithoutArguments() throws {
        let r = try D.request(.gemini, messages: [.user("hi")])
        let decls = try #require(((D.json(r)["tools"] as? [[String: Any]])?.first)?["functionDeclarations"] as? [[String: Any]])
        let recent = try #require(decls.first { $0["name"] as? String == "my_recent_listens" })
        #expect(recent["parameters"] == nil)
        let similar = try #require(decls.first { $0["name"] as? String == "similar_artists" })
        #expect(similar["parameters"] != nil)
    }

    @Test func geminiDecodesFunctionCalls() throws {
        let json = """
        {"candidates": [{"content": {"role": "model", "parts": [
            {"functionCall": {"name": "tag_top_tracks", "args": {"tag": "trip-hop"}}, "thoughtSignature": "sig-1"}]},
          "finishReason": "STOP", "index": 0}], "usageMetadata": {"totalTokenCount": 5}}
        """
        guard case .toolCalls(let calls) = try GeminiProvider.decode(Data(json.utf8)) else {
            Issue.record("expected tool calls"); return
        }
        #expect(calls.count == 1)
        #expect(calls[0].name == "tag_top_tracks")
        #expect(calls[0].arguments == ["tag": "trip-hop"])
        #expect(calls[0].signature == "sig-1")
        #expect(!calls[0].id.isEmpty)
    }

    @Test func geminiDecodesPicksAndText() throws {
        let json = """
        {"candidates": [{"content": {"role": "model", "parts": [{"functionCall": {"name": "submit_picks",
          "args": {"summary": "Fog", "picks": [{"artist": "Bonobo", "title": "Kerala"}]}}}]}, "finishReason": "STOP"}]}
        """
        guard case .picks(let picks, let summary, _) = try GeminiProvider.decode(Data(json.utf8)) else {
            Issue.record("expected picks"); return
        }
        #expect(picks == [Pick(artist: "Bonobo", title: "Kerala")])
        #expect(summary == "Fog")
        let text = #"{"candidates": [{"content": {"role": "model", "parts": [{"text": "Hi "}, {"text": "there"}]}}]}"#
        #expect(try GeminiProvider.decode(Data(text.utf8)) == .text("Hi there"))
    }

    // MARK: Factory

    @Test(arguments: [AIProviderKind.anthropic, .openai, .gemini])
    func missingKeyThrowsNoKey(_ kind: AIProviderKind) {
        #expect(throws: RAIdioError.noKey) {
            _ = try LLMProviders.make(kind: kind, model: "m", compatibleBaseURL: URL(string: "http://localhost:1/v1"),
                                      key: { _ in nil }, checker: PassChecker())
        }
        #expect(throws: RAIdioError.noKey) {
            _ = try LLMProviders.make(kind: kind, model: "m", compatibleBaseURL: URL(string: "http://localhost:1/v1"),
                                      key: { _ in "  " }, checker: PassChecker())
        }
    }

    @Test func eachKindReadsItsOwnKeychainEntry() {
        #expect(LLMProviders.secretKey(for: .anthropic) == .aiKeyAnthropic)
        #expect(LLMProviders.secretKey(for: .openai) == .aiKeyOpenAI)
        #expect(LLMProviders.secretKey(for: .gemini) == .aiKeyGemini)
        #expect(LLMProviders.secretKey(for: .compatible) == .aiKeyCompatible)
    }

    /// Only a compatible server needs a typed model; the three named providers have defaults
    /// (review: app-ui 4, an OpenAI key with the model left blank failed Check).
    @Test func modelIsRequiredOnlyForACompatibleServer() throws {
        #expect(throws: RAIdioError.noModel) {
            _ = try LLMProviders.make(kind: .compatible, model: " ", compatibleBaseURL: URL(string: "http://localhost:1/v1"),
                                      key: { _ in D.fakeKey }, checker: PassChecker())
        }
        for kind in [AIProviderKind.anthropic, .openai, .gemini] {
            _ = try LLMProviders.make(kind: kind, model: " ", compatibleBaseURL: nil,
                                      key: { _ in D.fakeKey }, checker: PassChecker())
        }
        #expect(LLMProviders.defaultModel(for: .anthropic) == "claude-sonnet-5-5")
        #expect(LLMProviders.defaultModel(for: .openai) == "gpt-5-mini")
        #expect(LLMProviders.defaultModel(for: .gemini) == "gemini-flash-latest")
        #expect(LLMProviders.defaultModel(for: .compatible) == nil)
    }

    /// The model field's placeholder names the default, or (a compatible server) gives an example.
    @Test func modelHints() {
        #expect(LLMProviders.modelHint(for: .openai) == "Model (default gpt-5-mini)")
        #expect(LLMProviders.modelHint(for: .gemini) == "Model (default gemini-flash-latest)")
        #expect(LLMProviders.modelHint(for: .compatible).contains("like"))
    }

    @Test func compatibleNeedsABaseURL() {
        #expect(throws: RAIdioError.noBaseURL) {
            _ = try LLMProviders.make(kind: .compatible, model: "m", compatibleBaseURL: nil,
                                      key: { _ in D.fakeKey }, checker: PassChecker())
        }
    }

    // MARK: The guard on every send path

    @Test(arguments: AIProviderKind.allCases)
    func everyProviderRunsTheGuardOnTheExactBodyItSends(_ kind: AIProviderKind) async throws {
        let stub = Stub()
        stub.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
             Data(Self.textResponse(kind).utf8))
        }
        let spy = SpyChecker()
        let p = try LLMProviders.make(kind: kind, model: "test-model", compatibleBaseURL: URL(string: "http://localhost:11434/v1"),
                                      key: { _ in D.fakeKey }, checker: spy, session: stub.session)
        let turn = try await p.complete(system: "s", messages: [.user("hi")], tools: RAIdioTools.specs(username: false))
        #expect(turn == .text("ok"))
        #expect(spy.bodies.value.count == 1)
        let sent = StubURLProtocol.body(of: try #require(stub.requests.first))
        #expect(spy.bodies.value.first == sent)
    }

    @Test(arguments: AIProviderKind.allCases)
    func aRefusedBodyIsNeverSent(_ kind: AIProviderKind) async throws {
        let stub = Stub()
        stub.handler = { req in (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data()) }
        let p = try LLMProviders.make(kind: kind, model: "test-model", compatibleBaseURL: URL(string: "http://localhost:11434/v1"),
                                      key: { _ in D.fakeKey }, checker: SpyChecker(refuse: true), session: stub.session)
        await #expect(throws: RAIdioError.blockedSpotifyData) {
            _ = try await p.complete(system: "s", messages: [.user("hi")], tools: [])
        }
        #expect(stub.requests.isEmpty)
    }

    @Test(arguments: AIProviderKind.allCases)
    func aRejectedKeyNeverAppearsInTheURLOrTheError(_ kind: AIProviderKind) async throws {
        let stub = Stub()
        stub.handler = { req in
            // Some providers echo part of the key back; RIPdio must not pass that on.
            (HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!,
             Data(#"{"error":{"message":"Incorrect API key provided: \#(D.fakeKey)"}}"#.utf8))
        }
        let p = try LLMProviders.make(kind: kind, model: "test-model", compatibleBaseURL: URL(string: "http://localhost:11434/v1"),
                                      key: { _ in D.fakeKey }, checker: PassChecker(), session: stub.session)
        do {
            _ = try await p.complete(system: "s", messages: [.user("hi")], tools: [])
            Issue.record("expected an error")
        } catch {
            #expect(error as? RAIdioError == .keyRejected)
            #expect(!String(describing: error).contains(D.fakeKey))
            #expect(!error.localizedDescription.contains(D.fakeKey))
        }
        let url = try #require(stub.requests.first?.url?.absoluteString)
        #expect(!url.contains(D.fakeKey))
    }

    @Test func rateLimitAndServerErrorsMapToFixedErrors() async throws {
        for (status, expected) in [(429, RAIdioError.rateLimited), (500, .providerFailed(status: 500))] {
            let stub = Stub()
            stub.handler = { req in (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data()) }
            let p = try LLMProviders.make(kind: .openai, model: "m", compatibleBaseURL: nil,
                                          key: { _ in D.fakeKey }, checker: PassChecker(), session: stub.session)
            await #expect(throws: expected) { _ = try await p.complete(system: "s", messages: [.user("hi")], tools: []) }
        }
    }

    static func textResponse(_ kind: AIProviderKind) -> String {
        switch kind {
        case .anthropic: #"{"type":"message","role":"assistant","content":[{"type":"text","text":"ok"}],"stop_reason":"end_turn"}"#
        case .openai, .compatible: #"{"choices":[{"index":0,"finish_reason":"stop","message":{"role":"assistant","content":"ok"}}]}"#
        case .gemini: #"{"candidates":[{"content":{"role":"model","parts":[{"text":"ok"}]},"finishReason":"STOP"}]}"#
        }
    }

    // MARK: Fix round 1

    /// Gemini matches a function response to its call by id when the model sent one.
    @Test func geminiEchoesModelCallIDsInCallAndResponse() throws {
        let json = """
        {"candidates": [{"content": {"role": "model", "parts": [
            {"functionCall": {"id": "fc-123", "name": "similar_artists", "args": {"name": "Lamb"}}}]}}]}
        """
        guard case .toolCalls(let calls) = try GeminiProvider.decode(Data(json.utf8)) else { Issue.record("expected calls"); return }
        #expect(calls[0].id == "fc-123")
        let r = try D.request(.gemini, messages: [.user("x"), .assistant(text: nil, toolCalls: calls),
                                                   .toolResult(callID: calls[0].id, name: calls[0].name, content: "Tricky")])
        let contents = try #require(D.json(r)["contents"] as? [[String: Any]])
        let call = try #require(((contents[1]["parts"] as? [[String: Any]])?.first)?["functionCall"] as? [String: Any])
        #expect(call["id"] as? String == "fc-123")
        let resp = try #require(((contents[2]["parts"] as? [[String: Any]])?.first)?["functionResponse"] as? [String: Any])
        #expect(resp["id"] as? String == "fc-123")
    }

    /// Ids RIPdio made up for id-less Gemini calls are never sent.
    @Test func geminiNeverSendsLocallyMadeCallIDs() throws {
        let json = """
        {"candidates": [{"content": {"role": "model", "parts": [
            {"functionCall": {"name": "similar_artists", "args": {"name": "Lamb"}}}]}}]}
        """
        guard case .toolCalls(let calls) = try GeminiProvider.decode(Data(json.utf8)) else { Issue.record("expected calls"); return }
        let r = try D.request(.gemini, messages: [.user("x"), .assistant(text: nil, toolCalls: calls),
                                                   .toolResult(callID: calls[0].id, name: calls[0].name, content: "Tricky")])
        let contents = try #require(D.json(r)["contents"] as? [[String: Any]])
        let call = try #require(((contents[1]["parts"] as? [[String: Any]])?.first)?["functionCall"] as? [String: Any])
        #expect(call["id"] == nil)
        let resp = try #require(((contents[2]["parts"] as? [[String: Any]])?.first)?["functionResponse"] as? [String: Any])
        #expect(resp["id"] == nil)
        #expect(resp["name"] as? String == "similar_artists")
    }

    /// Local servers (Ollama, LM Studio) need no key: none is sent.
    @Test func compatibleWithNoKeySendsNoAuthorization() throws {
        for key in [nil, "", "  "] as [String?] {
            let p = try LLMProviders.make(kind: .compatible, model: "llama", compatibleBaseURL: URL(string: "http://localhost:11434/v1"),
                                          key: { _ in key }, checker: PassChecker()) as! any HTTPLLMProvider
            let r = try p.makeRequest(system: "s", messages: [.user("hi")], tools: [])
            #expect(r.value(forHTTPHeaderField: "Authorization") == nil)
        }
    }
}
