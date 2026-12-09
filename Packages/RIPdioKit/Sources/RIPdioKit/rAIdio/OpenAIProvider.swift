import Foundation

/// OpenAI Chat Completions with function tools. Also serves any OpenAI-compatible endpoint
/// (OpenRouter, Ollama, LM Studio) at `<base URL>/chat/completions`.
public struct OpenAIProvider: HTTPLLMProvider {
    public static let openAIBaseURL = URL(string: "https://api.openai.com/v1")!
    /// Used when the model field is blank: fast and inexpensive, and good at tool calls.
    public static let defaultModel = "gpt-5-mini"

    private let apiKey: String
    let model: String
    let endpoint: URL
    let checker: any RequestChecking
    let session: URLSession

    init(apiKey: String, model: String, baseURL: URL, checker: any RequestChecking, session: URLSession) {
        self.apiKey = apiKey; self.model = model; self.checker = checker; self.session = session
        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        endpoint = URL(string: base + "/chat/completions") ?? baseURL
    }

    func makeRequest(system: String, messages: [ChatMessage], tools: [ToolSpec], maxOutputTokens: Int?) throws -> URLRequest {
        var body: [String: JSONValue] = [
            "model": .string(model),
            "messages": .array([["role": "system", "content": .string(system)]] + Self.encode(messages)),
        ]
        if let maxOutputTokens { body[outputLimitField] = .number(Double(maxOutputTokens)) }
        if !tools.isEmpty {
            body["tools"] = .array(tools.map {
                ["type": "function",
                 "function": ["name": .string($0.name), "description": .string($0.description), "parameters": $0.parameters]]
            })
        }
        // An OpenAI-compatible local server (Ollama, LM Studio) may run with no key: send none.
        return try Self.jsonRequest(endpoint, body: .object(body),
                                    headers: apiKey.isEmpty ? [:] : ["Authorization": "Bearer \(apiKey)"],
                                    longReply: maxOutputTokens != nil)
    }

    /// OpenAI itself takes `max_completion_tokens` (its reasoning models reject `max_tokens`);
    /// OpenAI-compatible servers (OpenRouter, Ollama, LM Studio) know `max_tokens`.
    var outputLimitField: String {
        endpoint.host?.lowercased() == OpenAIProvider.openAIBaseURL.host ? "max_completion_tokens" : "max_tokens"
    }

    static func encode(_ messages: [ChatMessage]) -> [JSONValue] {
        messages.map { m -> JSONValue in
            switch m {
            case .user(let text):
                return ["role": "user", "content": .string(text)]
            case .toolResult(let id, _, let content):
                return ["role": "tool", "tool_call_id": .string(id), "content": .string(content)]
            case .assistant(let text, let calls):
                var o: [String: JSONValue] = ["role": "assistant", "content": text.map { .string($0) } ?? .null]
                if !calls.isEmpty {
                    // Chat Completions sends and expects arguments as a JSON string.
                    o["tool_calls"] = .array(calls.map {
                        ["id": .string($0.id), "type": "function",
                         "function": ["name": .string($0.name), "arguments": .string($0.arguments.jsonString())]]
                    })
                }
                return .object(o)
            }
        }
    }

    static let providerName = "openai"

    static func stopReason(_ root: JSONValue) -> String? { root["choices"]?.array?.first?["finish_reason"]?.string }

    static func replyText(_ root: JSONValue) -> String? { root["choices"]?.array?.first?["message"]?["content"]?.string }

    static func decode(_ data: Data) throws -> LLMTurn {
        let root = try decodeJSON(data)
        guard let message = root["choices"]?.array?.first?["message"] else { throw RAIdioError.badResponse }
        let calls = (message["tool_calls"]?.array ?? []).compactMap { c -> ToolCall? in
            guard let fn = c["function"], let name = fn["name"]?.string else { return nil }
            let args = fn["arguments"]?.string.flatMap(JSONValue.parse) ?? fn["arguments"] ?? [:]
            return ToolCall(id: c["id"]?.string ?? UUID().uuidString, name: name,
                            arguments: args.string == nil ? args : [:])
        }
        return .from(text: message["content"]?.string, calls: calls)
    }
}
