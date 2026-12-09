import Foundation

/// Gemini `generateContent` with function declarations. The key goes in the `x-goog-api-key`
/// header, never in the URL.
public struct GeminiProvider: HTTPLLMProvider {
    /// Used when the model field is blank: Google's alias for its newest Flash model, so the
    /// default doesn't go stale when a version is retired.
    public static let defaultModel = "gemini-flash-latest"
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

    func makeRequest(system: String, messages: [ChatMessage], tools: [ToolSpec], maxOutputTokens: Int?) throws -> URLRequest {
        var body: [String: JSONValue] = [
            "systemInstruction": ["parts": [["text": .string(system)]]],
            "contents": .array(Self.encode(messages)),
        ]
        if let maxOutputTokens { body["generationConfig"] = ["maxOutputTokens": .number(Double(maxOutputTokens))] }
        if !tools.isEmpty {
            body["tools"] = [["functionDeclarations": .array(tools.map { t -> JSONValue in
                var d: [String: JSONValue] = ["name": .string(t.name), "description": .string(t.description)]
                // Gemini rejects an object schema with no properties: argument-less tools omit it.
                if t.parameters["properties"] != .object([:]) { d["parameters"] = t.parameters }
                return .object(d)
            })]]
        }
        return try Self.jsonRequest(endpoint, body: .object(body), headers: ["x-goog-api-key": apiKey],
                                    longReply: maxOutputTokens != nil)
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
            case .toolResult(let id, let name, let content):
                var response: [String: JSONValue] = ["name": .string(name), "response": ["result": .string(content)]]
                // Gemini matches a response to its call by id, when the model sent one.
                if !isLocalID(id) { response["id"] = .string(id) }
                append("user", [["functionResponse": .object(response)]])
            case .assistant(let text, let calls):
                var parts: [JSONValue] = []
                if let text, !text.isEmpty { parts.append(["text": .string(text)]) }
                for c in calls {
                    var call: [String: JSONValue] = ["name": .string(c.name), "args": c.arguments]
                    if !isLocalID(c.id) { call["id"] = .string(c.id) }
                    var part: [String: JSONValue] = ["functionCall": .object(call)]
                    if let sig = c.signature { part["thoughtSignature"] = .string(sig) }
                    parts.append(.object(part))
                }
                append("model", parts)
            }
        }
        return out.map { ["role": .string($0.role), "parts": .array($0.parts)] }
    }

    /// Ids RIPdio makes up for id-less calls; never sent back to Gemini.
    static let localIDPrefix = "ripdio-local-"
    static func isLocalID(_ id: String) -> Bool { id.hasPrefix(localIDPrefix) }

    static let providerName = "gemini"

    static func stopReason(_ root: JSONValue) -> String? { root["candidates"]?.array?.first?["finishReason"]?.string }

    static func replyText(_ root: JSONValue) -> String? { (root["candidates"]?.array?.first?["content"]?["parts"]?.array ?? []).filter { $0["thought"] != .bool(true) }.compactMap { $0["text"]?.string }.joined() }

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
                calls.append(ToolCall(id: fc["id"]?.string ?? "\(localIDPrefix)\(calls.count + 1)-\(name)", name: name,
                                      arguments: fc["args"] ?? [:], signature: part["thoughtSignature"]?.string))
            }
        }
        return .from(text: text, calls: calls)
    }
}
