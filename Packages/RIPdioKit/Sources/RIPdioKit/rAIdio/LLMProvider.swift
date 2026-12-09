import Foundation

/// A JSON value: tool arguments and schemas, without `Any`.
public enum JSONValue: Sendable, Hashable, Codable {
    case string(String), number(Double), bool(Bool), null
    case array([JSONValue]), object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): if n.rounded() == n, abs(n) < 1e15 { try c.encode(Int(n)) } else { try c.encode(n) }
        case .bool(let b): try c.encode(b)
        case .null: try c.encodeNil()
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { o[key] } else { nil }
    }

    public var string: String? { if case .string(let s) = self { s } else { nil } }
    public var array: [JSONValue]? { if case .array(let a) = self { a } else { nil } }

    /// Compact JSON with sorted keys and unescaped slashes.
    public func jsonString() -> String {
        (try? JSONValue.encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    static func parse(_ text: String) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral,
                     ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, b in b }))
    }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}

/// A tool the model may call: name, what it does, and a JSON Schema for its arguments.
public struct ToolSpec: Sendable, Equatable {
    public let name: String
    public let description: String
    public let parameters: JSONValue
    public init(name: String, description: String, parameters: JSONValue) {
        self.name = name; self.description = description; self.parameters = parameters
    }
}

/// One tool call the model made. `signature` carries Gemini's opaque `thoughtSignature`, which
/// must be sent back with the call on the next turn.
public struct ToolCall: Sendable, Equatable {
    public let id: String
    public let name: String
    public let arguments: JSONValue
    public let signature: String?
    public init(id: String, name: String, arguments: JSONValue, signature: String? = nil) {
        self.id = id; self.name = name; self.arguments = arguments; self.signature = signature
    }
}

/// Provider-neutral conversation history.
public enum ChatMessage: Sendable, Equatable {
    case user(String)
    case assistant(text: String?, toolCalls: [ToolCall])
    case toolResult(callID: String, name: String, content: String)
}

/// A song the model picked: only artist and title, never anything from Spotify.
public struct Pick: Codable, Sendable, Hashable {
    public let artist: String
    public let title: String
    public init(artist: String, title: String) { self.artist = artist; self.title = title }
}

/// What a model turn amounts to. `picks` is the terminal `submit_picks` call, with the model's
/// short playlist name and the call itself (history needs it to answer the call on refine).
public enum LLMTurn: Sendable, Equatable {
    case text(String)
    case toolCalls([ToolCall])
    case picks([Pick], summary: String, call: ToolCall)

    /// Shared by every decoder: a `submit_picks` call wins over anything else in the turn.
    static func from(text: String?, calls: [ToolCall]) -> LLMTurn {
        if let call = calls.first(where: { $0.name == RAIdioTools.submitPicks }) {
            let picks = (call.arguments["picks"]?.array ?? []).compactMap { v -> Pick? in
                guard let a = v["artist"]?.string, let t = v["title"]?.string,
                      !a.trimmingCharacters(in: .whitespaces).isEmpty,
                      !t.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                return Pick(artist: a, title: t)
            }
            return .picks(picks, summary: call.arguments["summary"]?.string ?? "", call: call)
        }
        if !calls.isEmpty { return .toolCalls(calls) }
        return .text(text ?? "")
    }
}

/// How a turn ended, for the diagnostic log: which provider and model answered and why the
/// reply stopped (Anthropic `stop_reason`, OpenAI `finish_reason`, Gemini `finishReason`).
public struct LLMTurnInfo: Sendable, Equatable {
    public var provider: String
    public var model: String
    public var stopReason: String?
    /// The reply's plain text, kept even when the turn is a tool call (which `LLMTurn` drops).
    public var text: String?
    public init(provider: String, model: String, stopReason: String?, text: String? = nil) {
        self.provider = provider; self.model = model; self.stopReason = stopReason; self.text = text
    }

    /// The reply ran out of output room (it may hold only part of what was asked for).
    public var wasCutOff: Bool {
        guard let r = stopReason?.lowercased() else { return false }
        return r == "max_tokens" || r == "length" || r == "max_output_tokens"
    }
}

public protocol LLMProvider: Sendable {
    func complete(system: String, messages: [ChatMessage], tools: [ToolSpec]) async throws -> LLMTurn
    /// `complete` plus how the turn ended, when the provider can say (nil otherwise).
    func completeWithInfo(system: String, messages: [ChatMessage], tools: [ToolSpec]) async throws -> (LLMTurn, LLMTurnInfo?)
    /// `completeWithInfo` with room for a longer reply: `maxOutputTokens` is sent as the provider's
    /// output limit (Anthropic `max_tokens`, OpenAI `max_completion_tokens` or `max_tokens`, Gemini
    /// `maxOutputTokens`). Nil keeps each provider's default, as rAIdio's chat uses.
    func completeWithInfo(system: String, messages: [ChatMessage], tools: [ToolSpec],
                          maxOutputTokens: Int?) async throws -> (LLMTurn, LLMTurnInfo?)
}

extension LLMProvider {
    public func completeWithInfo(system: String, messages: [ChatMessage], tools: [ToolSpec]) async throws -> (LLMTurn, LLMTurnInfo?) {
        (try await complete(system: system, messages: messages, tools: tools), nil)
    }

    /// Providers with no output limit to set (test fakes) answer as usual.
    public func completeWithInfo(system: String, messages: [ChatMessage], tools: [ToolSpec],
                                 maxOutputTokens: Int?) async throws -> (LLMTurn, LLMTurnInfo?) {
        try await completeWithInfo(system: system, messages: messages, tools: tools)
    }
}

/// Every outbound request body passes through one of these before it is sent.
public protocol RequestChecking: Sendable {
    func check(_ body: Data) throws
}

public enum RAIdioError: Error, Equatable, Sendable {
    case noKey, noModel, noBaseURL
    case blockedSpotifyData
    case tooManySteps
    case spotifyBusy
    case noMatches
    case nothingToSave
    case keyRejected, rateLimited
    case providerFailed(status: Int)
    case badResponse, network
    /// Spotify isn't signed in: nothing could be found or played, so no AI request is sent.
    case spotifyNotSignedIn
}

/// The HTTP providers. `makeRequest` builds the exact request (body included) that `complete`
/// sends; tests read it to check each wire format.
protocol HTTPLLMProvider: LLMProvider {
    var checker: any RequestChecking { get }
    var session: URLSession { get }
    var model: String { get }
    /// "anthropic", "openai", "gemini": for the diagnostic log.
    static var providerName: String { get }
    /// - Parameter maxOutputTokens: the reply's output limit; nil keeps the provider's default.
    func makeRequest(system: String, messages: [ChatMessage], tools: [ToolSpec], maxOutputTokens: Int?) throws -> URLRequest
    static func decode(_ data: Data) throws -> LLMTurn
    /// Why the reply stopped, read from a successful response body.
    static func stopReason(_ root: JSONValue) -> String?
    /// The reply's plain text, read from a successful response body.
    static func replyText(_ root: JSONValue) -> String?
}

extension HTTPLLMProvider {
    /// A request at the provider's default output limit (rAIdio's chat).
    func makeRequest(system: String, messages: [ChatMessage], tools: [ToolSpec]) throws -> URLRequest {
        try makeRequest(system: system, messages: messages, tools: tools, maxOutputTokens: nil)
    }

    public func complete(system: String, messages: [ChatMessage], tools: [ToolSpec]) async throws -> LLMTurn {
        try await completeWithInfo(system: system, messages: messages, tools: tools).0
    }

    public func completeWithInfo(system: String, messages: [ChatMessage], tools: [ToolSpec]) async throws -> (LLMTurn, LLMTurnInfo?) {
        try await completeWithInfo(system: system, messages: messages, tools: tools, maxOutputTokens: nil)
    }

    public func completeWithInfo(system: String, messages: [ChatMessage], tools: [ToolSpec],
                                 maxOutputTokens: Int?) async throws -> (LLMTurn, LLMTurnInfo?) {
        var request = try makeRequest(system: system, messages: messages, tools: tools, maxOutputTokens: maxOutputTokens)
        let body = request.httpBody ?? Data()
        // The one choke point: the guard sees the exact bytes that leave the machine.
        try checker.check(body)
        request.httpBody = body
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if isCancellation(error) { throw CancellationError() }
            throw RAIdioError.network
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // Error bodies are never passed on: some echo part of the key.
        switch status {
        case 200..<300:
            let turn = try Self.decode(data)
            let root = try? JSONDecoder().decode(JSONValue.self, from: data)
            return (turn, LLMTurnInfo(provider: Self.providerName, model: model,
                                      stopReason: root.flatMap(Self.stopReason), text: root.flatMap(Self.replyText)))
        case 401, 403: throw RAIdioError.keyRejected
        case 429: throw RAIdioError.rateLimited
        default: throw RAIdioError.providerFailed(status: status)
        }
    }

    /// - Parameter longReply: a request with a raised output limit, which may take longer to write.
    static func jsonRequest(_ url: URL, body: JSONValue, headers: [String: String], longReply: Bool = false) throws -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        r.httpBody = try JSONValue.encoder.encode(body)
        r.timeoutInterval = longReply ? longReplyTimeout : 120
        return r
    }

    /// How long a raised-limit request may take before it counts as a network failure.
    static var longReplyTimeout: TimeInterval { 300 }

    static func decodeJSON(_ data: Data) throws -> JSONValue {
        guard let v = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw RAIdioError.badResponse }
        return v
    }
}

/// Builds the provider the user chose. Keys come from the Keychain lookup only.
public enum LLMProviders {
    public static func secretKey(for kind: AIProviderKind) -> SecretKey {
        switch kind {
        case .anthropic: .aiKeyAnthropic
        case .openai: .aiKeyOpenAI
        case .gemini: .aiKeyGemini
        case .compatible: .aiKeyCompatible
        }
    }

    /// The model used when the field is left blank. A compatible server's models depend on the
    /// server, so the user types that one.
    public static func defaultModel(for kind: AIProviderKind) -> String? {
        switch kind {
        case .anthropic: AnthropicProvider.defaultModel
        case .openai: OpenAIProvider.defaultModel
        case .gemini: GeminiProvider.defaultModel
        case .compatible: nil
        }
    }

    /// The model field's placeholder: the default it uses, or an example name.
    public static func modelHint(for kind: AIProviderKind) -> String {
        defaultModel(for: kind).map { "Model (default \($0))" } ?? "Model name your server offers, like llama3.2"
    }

    public static func make(kind: AIProviderKind, model: String, compatibleBaseURL: URL?,
                            key: (SecretKey) -> String?, checker: any RequestChecking,
                            session: URLSession = .shared) throws -> any LLMProvider {
        let apiKey = key(secretKey(for: kind))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Only an OpenAI-compatible server may run without a key (local servers need none).
        guard !apiKey.isEmpty || kind == .compatible else { throw RAIdioError.noKey }
        let typed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let model = typed.isEmpty ? defaultModel(for: kind) : typed else { throw RAIdioError.noModel }
        switch kind {
        case .anthropic:
            return AnthropicProvider(apiKey: apiKey, model: model, checker: checker, session: session)
        case .openai:
            return OpenAIProvider(apiKey: apiKey, model: model, baseURL: OpenAIProvider.openAIBaseURL,
                                  checker: checker, session: session)
        case .compatible:
            guard let base = compatibleBaseURL else { throw RAIdioError.noBaseURL }
            return OpenAIProvider(apiKey: apiKey, model: model, baseURL: base, checker: checker, session: session)
        case .gemini:
            return GeminiProvider(apiKey: apiKey, model: model, checker: checker, session: session)
        }
    }
}
