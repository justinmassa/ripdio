import Foundation

/// Anthropic Messages API with tool use.
public struct AnthropicProvider: HTTPLLMProvider {
    public static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    public static let defaultModel = "claude-sonnet-5-5"
    static let version = "2023-06-01"
    static let maxTokens = 4096

    private let apiKey: String
    let model: String
    let checker: any RequestChecking
    let session: URLSession

    init(apiKey: String, model: String, checker: any RequestChecking, session: URLSession) {
        self.apiKey = apiKey; self.model = model; self.checker = checker; self.session = session
    }

    func makeRequest(system: String, messages: [ChatMessage], tools: [ToolSpec], maxOutputTokens: Int?) throws -> URLRequest {
        var body: [String: JSONValue] = [
            "model": .string(model),
            "max_tokens": .number(Double(maxOutputTokens ?? Self.maxTokens)),
            "system": .string(system),
            "messages": .array(Self.encode(messages)),
        ]
        if !tools.isEmpty {
            body["tools"] = .array(tools.map {
                ["name": .string($0.name), "description": .string($0.description), "input_schema": $0.parameters]
            })
        }
        return try Self.jsonRequest(Self.endpoint, body: .object(body),
                                    headers: ["x-api-key": apiKey, "anthropic-version": Self.version],
                                    longReply: maxOutputTokens != nil)
    }

    /// Tool results ride in user turns; consecutive user-side blocks merge into one turn.
    static func encode(_ messages: [ChatMessage]) -> [JSONValue] {
        var out: [(role: String, blocks: [JSONValue])] = []
        func append(_ role: String, _ blocks: [JSONValue]) {
            if let last = out.last, last.role == role { out[out.count - 1].blocks += blocks }
            else { out.append((role, blocks)) }
        }
        for m in messages {
            switch m {
            case .user(let text):
                append("user", [["type": "text", "text": .string(text)]])
            case .toolResult(let id, _, let content):
                append("user", [["type": "tool_result", "tool_use_id": .string(id), "content": .string(content)]])
            case .assistant(let text, let calls):
                var blocks: [JSONValue] = []
                if let text, !text.isEmpty { blocks.append(["type": "text", "text": .string(text)]) }
                blocks += calls.map {
                    ["type": "tool_use", "id": .string($0.id), "name": .string($0.name), "input": $0.arguments]
                }
                append("assistant", blocks)
            }
        }
        return out.map { ["role": .string($0.role), "content": .array($0.blocks)] }
    }

    static let providerName = "anthropic"

    static func stopReason(_ root: JSONValue) -> String? { root["stop_reason"]?.string }

    static func replyText(_ root: JSONValue) -> String? { (root["content"]?.array ?? []).filter { $0["type"]?.string == "text" }.compactMap { $0["text"]?.string }.joined() }

    static func decode(_ data: Data) throws -> LLMTurn {
        let root = try decodeJSON(data)
        guard let content = root["content"]?.array else { throw RAIdioError.badResponse }
        var text = "", calls: [ToolCall] = []
        for block in content {
            switch block["type"]?.string {
            case "text": text += block["text"]?.string ?? ""
            case "tool_use":
                guard let id = block["id"]?.string, let name = block["name"]?.string else { continue }
                calls.append(ToolCall(id: id, name: name, arguments: block["input"] ?? [:]))
            default: continue
            }
        }
        return .from(text: text, calls: calls)
    }
}
