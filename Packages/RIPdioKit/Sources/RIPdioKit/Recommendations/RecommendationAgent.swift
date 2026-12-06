import Foundation

/// One album the model suggested, exactly as the model wrote it.
public struct RecommendationPick: Codable, Sendable, Hashable {
    public let artist: String
    public let album: String
    public let reason: String?
    public init(artist: String, album: String, reason: String?) {
        self.artist = artist; self.album = album; self.reason = reason
    }

    /// How this pick is written in the "already suggested" list: the model's own words, no reason.
    public var line: String { TasteProfile.line(artist: artist, album: album) }

    /// Matching key (normalized artist and album), for duplicates. Local only.
    var key: String { Self.part(artist) + "|" + Self.part(album) }

    /// A name made only of symbols normalizes to nothing; fold the raw text instead, so two such
    /// albums never share a key.
    private static func part(_ s: String) -> String {
        let n = TitleNormalizer.normalize(s)
        return n.isEmpty ? Fold.fold(s) : n
    }

    var external: ExternalAlbum { ExternalAlbum(artist: artist, title: album, releaseDate: nil, upc: nil) }
}

public protocol AlbumRecommending: Sendable {
    func recommend(profile: TasteProfile, exclude: [RecommendationPick], count: Int) async throws -> [RecommendationPick]
}

/// Asks the user's AI for albums. The request carries only RIPdio's fixed text, the taste profile
/// (ListenBrainz data and the user's own words) and the model's own earlier picks; every body goes
/// through the shared `RAIdioRequestGuard` in `HTTPLLMProvider.complete`.
public actor RecommendationAgent: AlbumRecommending {
    public static let maxTurns = 3
    public static let submitAlbums = "submit_albums"
    /// After a reply that was cut off, ask again for this many.
    static let retryCount = 30
    static let reasonWords = 12

    private let makeProvider: @Sendable (any RequestChecking) throws -> any LLMProvider
    private let requestGuard: RAIdioRequestGuard
    private let spotifyNames: @Sendable () async -> Set<String>

    public init(makeProvider: @escaping @Sendable (any RequestChecking) throws -> any LLMProvider,
                requestGuard: RAIdioRequestGuard, spotifyNames: @escaping @Sendable () async -> Set<String>) {
        self.makeProvider = makeProvider
        self.requestGuard = requestGuard
        self.spotifyNames = spotifyNames
    }

    /// Up to `count` picks, in the model's order, no duplicates.
    /// - Throws: `RAIdioError` (`.tooManySteps` after three turns without usable picks).
    public func recommend(profile: TasteProfile, exclude: [RecommendationPick], count: Int) async throws -> [RecommendationPick] {
        let count = max(1, count)
        let provider = try makeProvider(requestGuard)
        let tools = [RecommendationPrompts.tool]
        let excludeLines = exclude.map(\.line)

        requestGuard.addSpotifyNames(await spotifyNames())
        for text in RecommendationPrompts.staticTexts { requestGuard.allow(text) }
        requestGuard.allow(profile.promptText)
        for line in excludeLines { requestGuard.allow(line) }

        func start(_ n: Int) -> [ChatMessage] {
            requestGuard.allow(RecommendationPrompts.instruction(n))
            return [.user(RecommendationPrompts.request(profile: profile.promptText, exclude: excludeLines, count: n))]
        }
        var asking = count
        var messages = start(asking)

        for _ in 0..<Self.maxTurns {
            try Task.checkCancellation()
            let turn: LLMTurn
            do {
                turn = try await provider.complete(system: RecommendationPrompts.system, messages: messages, tools: tools)
            } catch RAIdioError.badResponse {
                // Usually a reply cut off at the provider's output limit: start over and ask for fewer.
                asking = min(asking, Self.retryCount)
                messages = start(asking)
                continue
            }
            if let picks = Self.parse(turn), !picks.isEmpty {
                var seen = Set<String>()
                return Array(picks.filter { seen.insert($0.key).inserted }.prefix(count))
            }
            if Self.looksCutOff(turn) {
                asking = min(asking, Self.retryCount)
                messages = start(asking)
                continue
            }
            switch turn {
            case .text(let text):
                requestGuard.allow(text)
                // Anthropic and Gemini reject an empty assistant turn.
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    messages.append(.assistant(text: text, toolCalls: []))
                }
            case .toolCalls(let calls):
                answer(calls, into: &messages)
            case .picks(_, _, let call):
                answer([call], into: &messages)
            }
            messages.append(.user(RecommendationPrompts.nudge))
        }
        throw RAIdioError.tooManySteps
    }

    /// A tool this agent doesn't offer: every call gets the same fixed answer.
    private func answer(_ calls: [ToolCall], into messages: inout [ChatMessage]) {
        calls.forEach { requestGuard.allow($0.arguments.jsonString()) }
        messages.append(.assistant(text: nil, toolCalls: calls))
        for call in calls {
            messages.append(.toolResult(callID: call.id, name: call.name, content: RecommendationPrompts.onlySubmit))
        }
    }

    // MARK: Reading the reply

    /// Picks from a `submit_albums` call, or from JSON in plain text (`{"albums": [...]}` or a bare
    /// array, fenced or not). Nil when the turn holds neither.
    static func parse(_ turn: LLMTurn) -> [RecommendationPick]? {
        switch turn {
        case .toolCalls(let calls):
            guard let call = calls.first(where: { $0.name == submitAlbums }),
                  let list = call.arguments["albums"]?.array else { return nil }
            return picks(list)
        case .text(let text):
            guard let json = jsonIn(text) else { return nil }
            if let list = json.array { return picks(list) }
            if let list = json["albums"]?.array { return picks(list) }
            return nil
        case .picks:
            return nil
        }
    }

    private static func picks(_ list: [JSONValue]) -> [RecommendationPick] {
        list.compactMap { v in
            let artist = v["artist"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let album = (v["album"]?.string ?? v["title"]?.string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !artist.isEmpty, !album.isEmpty else { return nil }
            let words = (v["reason"]?.string ?? "").split(whereSeparator: \.isWhitespace)
            let reason = words.isEmpty ? nil : words.prefix(reasonWords).joined(separator: " ")
            return RecommendationPick(artist: artist, album: album, reason: reason)
        }
    }

    /// The outermost JSON object or array in `text`, if it parses.
    private static func jsonIn(_ text: String) -> JSONValue? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let v = JSONValue.parse(t), v.array != nil || v["albums"] != nil { return v }
        for (open, close) in [("{", "}"), ("[", "]")] {
            guard let a = t.firstIndex(of: Character(open)), let b = t.lastIndex(of: Character(close)), a < b,
                  let v = JSONValue.parse(String(t[a...b])) else { continue }
            return v
        }
        return nil
    }

    /// A `submit_albums` call with no readable albums, or text that starts a JSON answer and
    /// doesn't parse: the reply ran out of room.
    static func looksCutOff(_ turn: LLMTurn) -> Bool {
        switch turn {
        case .toolCalls(let calls): return calls.contains { $0.name == submitAlbums }
        case .text(let text): return text.contains("\"albums\"") || text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "```json", with: "").trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[{")
        case .picks: return false
        }
    }
}

/// The fixed text Recommendations sends. Nothing here is user data.
public enum RecommendationPrompts {
    public static let system = """
    You recommend albums to one listener inside a desktop music player. From their ListenBrainz \
    listening and their own words, suggest real, released albums they probably don't know yet and \
    are likely to love. Name each album by its artist and title as they are usually credited. \
    Suggest at most one album per artist in a batch, and never an album from the list of albums \
    already suggested. Give each a reason of at most 12 words. Never invent albums. Call \
    submit_albums once with every album.
    """

    public static let nudge = "Please call submit_albums with your albums now."
    public static let onlySubmit = "Only submit_albums is available. Call it with your albums."
    public static let alreadySuggested = "Albums already suggested. Don't suggest these again:"

    static func instruction(_ count: Int) -> String {
        "Suggest \(count) albums, then call submit_albums with all \(count)."
    }

    static func request(profile: String, exclude: [String], count: Int) -> String {
        var parts = [profile]
        if !exclude.isEmpty { parts.append(([alreadySuggested] + exclude.map { "- \($0)" }).joined(separator: "\n")) }
        parts.append(instruction(count))
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    public static let tool = ToolSpec(
        name: RecommendationAgent.submitAlbums,
        description: "Submit the album suggestions. Call this once, with every album.",
        parameters: [
            "type": "object",
            "properties": [
                "albums": [
                    "type": "array", "description": "The albums, best first.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "artist": ["type": "string", "description": "The artist."],
                            "album": ["type": "string", "description": "The album title."],
                            "reason": ["type": "string", "description": "Why this listener may love it, at most 12 words."],
                        ],
                        "required": ["album", "artist", "reason"],
                    ],
                ],
            ],
            "required": ["albums"],
        ])

    /// Fixed text that may appear in any request.
    public static var staticTexts: [String] {
        [system, nudge, onlySubmit, alreadySuggested, "Suggest albums, then call submit_albums with all.",
         tool.name, tool.description, tool.parameters.jsonString()] + TasteProfile.Heading.all
    }
}
