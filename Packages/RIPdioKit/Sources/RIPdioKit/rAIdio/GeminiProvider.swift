import Foundation

/// Gemini `generateContent` with function declarations. The key goes in the `x-goog-api-key`
/// header, never in the URL.
public struct GeminiProvider: HTTPLLMProvider {
    static let base = "https://generativelanguage.googleapis.com/v1beta/models/"

    private let apiKey: String
    let model: String
    let checker: any RequestChecking
    let session: URLSession

    init(apiKey: String, model: String, checker: any RequestChecking, session: URLSession) {
        self.apiKey = apiKey; self.checker = checker; self.session = session
        self.model = model.hasPrefix("models/") ? String(model.dropFirst("models/".count)) : model
    }

    var endpoint: URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
        let name = model.addingPercentEncoding(withAllowedCharacters: allowed) ?? model
        return URL(string: Self.base + name + ":generateContent")!
    }

    func makeRequest(system: String, messages: [ChatMessage], tools: [ToolSpec]) throws -> URLRequest {
        var body: [String: JSONValue] = [
            "systemInstruction": ["parts": [["text": .string(system)]]],
            "contents": .array(Self.encode(messages)),
        ]
        if !tools.isEmpty {
            body["tools"] = [["functionDeclarations": .array(tools.map { t -> JSONValue in
                var d: [String: JSONValue] = ["name": .string(t.name), "description": .string(t.description)]
                // Gemini rejects an object schema with no properties: argument-less tools omit it.
                if t.parameters["properties"] != .object([:]) { d["parameters"] = t.parameters }
                return .object(d)
            })]]
        }
        return try Self.jsonRequest(endpoint, body: .object(body), headers: ["x-goog-api-key": apiKey])
    }

    /// Roles are `user` and `model`; function responses ride in user turns. Consecutive parts
    /// with the same role merge so turns alternate.
    static func encode(_ messages: [ChatMessage]) -> [JSONValue] {
        var out: [(role: String, parts: [JSONValue])] = []
        func append(_ role: String, _ parts: [JSONValue]) {
            if let last = out.last, last.role == role { out[out.count - 1].parts += parts }
            else { out.append((role, parts)) }
        }
        for m in messages {
            switch m {
            case .user(let text):
                append("user", [["text": .string(text)]])
            case .toolResult(_, let name, let content):
                append("user", [["functionResponse": ["name": .string(name), "response": ["result": .string(content)]]]])
            case .assistant(let text, let calls):
                var parts: [JSONValue] = []
                if let text, !text.isEmpty { parts.append(["text": .string(text)]) }
                for c in calls {
                    var part: [String: JSONValue] = ["functionCall": ["name": .string(c.name), "args": c.arguments]]
                    if let sig = c.signature { part["thoughtSignature"] = .string(sig) }
                    parts.append(.object(part))
                }
                append("model", parts)
            }
        }
        return out.map { ["role": .string($0.role), "parts": .array($0.parts)] }
    }

    static func decode(_ data: Data) throws -> LLMTurn {
        let root = try decodeJSON(data)
        guard let parts = root["candidates"]?.array?.first?["content"]?["parts"]?.array else {
            throw RAIdioError.badResponse
        }
        var text = "", calls: [ToolCall] = []
        for part in parts {
            if let t = part["text"]?.string, part["thought"] != .bool(true) { text += t }
            if let fc = part["functionCall"], let name = fc["name"]?.string {
                // Gemini calls may carry no id; responses are matched by name.
                calls.append(ToolCall(id: fc["id"]?.string ?? "gemini-\(calls.count + 1)-\(name)", name: name,
                                      arguments: fc["args"] ?? [:], signature: part["thoughtSignature"]?.string))
            }
        }
        return .from(text: text, calls: calls)
    }
}
