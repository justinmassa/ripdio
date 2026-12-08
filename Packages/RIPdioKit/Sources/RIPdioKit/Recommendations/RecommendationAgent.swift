import Foundation
import os

let recommendationsLog = Logger(subsystem: "app.ripdio", category: "recommendations")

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
    /// The reply's output limit. Fifty albums with reasons, plus any thinking the model does
    /// first, overran rAIdio's chat limit (4,096 on Anthropic) and came back empty.
    public static let maxOutputTokens = 16_000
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

    /// Up to `count` picks, in the model's order, no duplicates. A pick needs an artist, an album
    /// and a real reason; stubs ("placeholder", "TBD") are dropped. A reply with fewer than a third
    /// of what was asked for is asked once, in the same conversation, for the rest.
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
        // Counts only: what the profile holds is the listener's data and never goes to the log.
        recommendationsLog.notice("\(RecommendationLog.profileLine(profile, exclude: excludeLines.count, asking: asking), privacy: .public)")
        // Picks from a reply that ran out of room, kept in case the shorter retry fails.
        var fallback: [RecommendationPick]?
        // Usable picks from the reply before the one "send the rest" follow-up.
        var kept: [RecommendationPick] = []
        var askedForRest = false
        func unique(_ picks: [RecommendationPick]) -> [RecommendationPick] {
            var seen = Set<String>()
            return Array(picks.filter { seen.insert($0.key).inserted }.prefix(count))
        }

        for index in 0..<Self.maxTurns {
            try Task.checkCancellation()
            let turn: LLMTurn, info: LLMTurnInfo?
            do {
                (turn, info) = try await provider.completeWithInfo(system: RecommendationPrompts.system, messages: messages,
                                                                   tools: tools, maxOutputTokens: Self.maxOutputTokens)
            } catch RAIdioError.badResponse {
                recommendationsLog.notice("\(RecommendationLog.failedLine(turn: index, asking: asking, error: .badResponse), privacy: .public)")
                // Usually a reply cut off at the provider's output limit: start over and ask for fewer.
                asking = min(asking, Self.retryCount)
                messages = start(asking)
                kept = []
                continue
            } catch let error as RAIdioError {
                recommendationsLog.notice("\(RecommendationLog.failedLine(turn: index, asking: asking, error: error), privacy: .public)")
                throw error
            }
            let raw = Self.parseRaw(turn)
            let usable = (raw ?? []).filter(Self.isUsable)
            recommendationsLog.notice("\(RecommendationLog.turnLine(turn: index, asking: asking, info: info, reply: turn, picks: usable.count), privacy: .public)")
            if let raw, !raw.isEmpty {
                let picks = unique(kept + usable)
                // Stopped at the output limit: the list may be a fraction of what was asked for.
                // Ask once for fewer, keeping these in case that fails too.
                if info?.wasCutOff == true, asking > Self.retryCount, !askedForRest {
                    if !picks.isEmpty { fallback = picks }
                    asking = Self.retryCount
                    messages = start(asking)
                    continue
                }
                // Too few usable: ask once for the rest, in the same conversation (the model sees
                // its own picks, nothing else is added).
                if !askedForRest, picks.count * 3 < asking, index < Self.maxTurns - 1 {
                    askedForRest = true
                    kept = picks
                    let rest = RecommendationPrompts.rest(have: picks.count, need: asking - picks.count)
                    requestGuard.allow(rest)
                    recommendationsLog.notice("\(RecommendationLog.restLine(turn: index, usable: picks.count, asking: asking), privacy: .public)")
                    reply(to: turn, with: rest, into: &messages)
                    continue
                }
                if !picks.isEmpty { return picks }
            }
            // The follow-up for the rest came back unreadable: keep what the first reply gave.
            if !kept.isEmpty { return kept }
            if Self.looksCutOff(turn) {
                asking = min(asking, Self.retryCount)
                messages = start(asking)
                continue
            }
            reply(to: turn, with: RecommendationPrompts.onlySubmit, into: &messages)
            messages.append(.user(RecommendationPrompts.nudge))
        }
        if let fallback { return fallback }
        if !kept.isEmpty { return kept }
        throw RAIdioError.tooManySteps
    }

    /// Puts the model's own turn back into the conversation, answering every tool call it made
    /// with `answer` (plain text gets no answer here; the caller adds the next user line).
    private func reply(to turn: LLMTurn, with answer: String, into messages: inout [ChatMessage]) {
        switch turn {
        case .text(let text):
            requestGuard.allow(text)
            // Anthropic and Gemini reject an empty assistant turn.
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                messages.append(.assistant(text: text, toolCalls: []))
            }
            if answer != RecommendationPrompts.onlySubmit { messages.append(.user(answer)) }
        case .toolCalls(let calls):
            self.answer(calls, with: answer, into: &messages)
        case .picks(_, _, let call):
            self.answer([call], with: answer, into: &messages)
        }
    }

    /// Every call in the model's turn gets the same fixed answer. The call's arguments are the
    /// model's own words, so they may be sent back.
    private func answer(_ calls: [ToolCall], with content: String, into messages: inout [ChatMessage]) {
        calls.forEach { requestGuard.allow($0.arguments.jsonString()) }
        messages.append(.assistant(text: nil, toolCalls: calls))
        for call in calls {
            messages.append(.toolResult(callID: call.id, name: call.name, content: content))
        }
    }

    // MARK: Reading the reply

    /// The usable picks (artist, album and a real reason) from a `submit_albums` call, or from JSON
    /// in plain text (`{"albums": [...]}` or a bare array, fenced or not). Nil when the turn holds neither.
    static func parse(_ turn: LLMTurn) -> [RecommendationPick]? {
        parseRaw(turn)?.filter(isUsable)
    }

    /// Like `parse`, keeping picks whose reason is missing or a stub.
    static func parseRaw(_ turn: LLMTurn) -> [RecommendationPick]? {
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

    /// Reasons that are a stand-in, not a reason (compared whole, ignoring case and the
    /// punctuation around them).
    static let stubReasons: Set<String> = [
        "placeholder", "tbd", "tba", "tbc", "n/a", "na", "none", "null", "nil", "todo", "to do", "reason",
        "no reason", "example", "lorem ipsum", "to be determined", "to be added", "xxx", "test", "same", "etc",
    ]

    /// True when the reason is missing, empty, or a stub such as "placeholder" or "TBD".
    static func isStubReason(_ reason: String?) -> Bool {
        let trim = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)
        let core = (reason ?? "").lowercased().trimmingCharacters(in: trim)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if core.isEmpty || stubReasons.contains(core) { return true }
        return core.hasPrefix("placeholder") || core.hasPrefix("lorem ipsum")
    }

    /// A pick worth looking up: artist, album and a real reason.
    static func isUsable(_ pick: RecommendationPick) -> Bool {
        !pick.artist.isEmpty && !pick.album.isEmpty && !isStubReason(pick.reason)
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

/// The diagnostic lines Recommendations writes (`log show --predicate 'subsystem == "app.ripdio"
/// AND category == "recommendations"'`). Section sizes and the model's own reply only: never the
/// taste profile's contents, the user's typed words, or anything from Spotify.
enum RecommendationLog {
    static let rawPrefix = 300

    static func profileLine(_ p: TasteProfile, exclude: Int, asking: Int) -> String {
        "taste profile: recent=\(p.recent.count) artistsMonth=\(p.topArtistsMonth.count) "
            + "artistsAllTime=\(p.topArtistsAllTime.count) albumsYear=\(p.topAlbumsYear.count) "
            + "albumsAllTime=\(p.topAlbumsAllTime.count) typedChars=\(p.typed.trimmingCharacters(in: .whitespacesAndNewlines).count) "
            + "excluded=\(exclude) asking=\(asking)"
    }

    static func turnLine(turn index: Int, asking: Int, info: LLMTurnInfo?, reply: LLMTurn, picks: Int) -> String {
        let (kind, raw) = Self.reply(reply)
        var line = "turn \(index + 1): provider=\(info?.provider ?? "unknown") model=\(info?.model ?? "unknown") "
            + "stop=\(info?.stopReason ?? "none") asked=\(asking) picks=\(picks) from=\(kind) "
            + "chars=\(raw.count) reply=\(flat(raw).prefix(rawPrefix))"
        // Text the model wrote beside its tool call (dropped from the turn itself).
        if kind == "tool", let side = info?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !side.isEmpty {
            line += " sideText(\(side.count))=\(flat(side).prefix(rawPrefix))"
        }
        return line
    }

    private static func flat(_ s: String) -> String { s.replacingOccurrences(of: "\n", with: "\\n") }

    static func restLine(turn index: Int, usable: Int, asking: Int) -> String {
        "turn \(index + 1): usable=\(usable) of asked=\(asking); asking once for the rest"
    }

    static func failedLine(turn index: Int, asking: Int, error: RAIdioError) -> String {
        "turn \(index + 1): asked=\(asking) failed=\(error)"
    }

    /// Where the reply came from and its text: the `submit_albums` arguments when there is such a
    /// call, every call otherwise, or the plain text.
    static func reply(_ turn: LLMTurn) -> (kind: String, raw: String) {
        switch turn {
        case .text(let text): return ("text", text)
        case .toolCalls(let calls):
            if let submit = calls.first(where: { $0.name == RecommendationAgent.submitAlbums }) {
                return ("tool", submit.arguments.jsonString())
            }
            return ("tool", calls.map { "\($0.name) \($0.arguments.jsonString())" }.joined(separator: " | "))
        case .picks(_, _, let call): return ("tool", "\(call.name) \(call.arguments.jsonString())")
        }
    }
}

/// The fixed text Recommendations sends. Nothing here is user data.
public enum RecommendationPrompts {
    public static let system = """
    You recommend albums to one listener inside a desktop music player. From their ListenBrainz \
    listening and their own words, suggest real, released albums they probably don't know yet and \
    are likely to love. List only albums you are confident exist: name each by its artist and its \
    exact album title as released. Suggest at most one album per artist in a batch, and never an \
    album from the list of albums already suggested. Give each a reason: a real phrase of at most \
    12 words about why this listener may love it, never placeholder text. Never invent albums. \
    Call submit_albums immediately, with no text before it, once with every album.
    """

    public static let nudge = "Please call submit_albums with your albums now."
    public static let onlySubmit = "Only submit_albums is available. Call it with your albums."
    public static let alreadySuggested = "Albums already suggested. Don't suggest these again:"

    static func instruction(_ count: Int) -> String {
        "Suggest \(count) albums, then call submit_albums with all \(count)."
    }

    /// After a reply with too few usable albums: ask once for the rest.
    static func rest(have: Int, need: Int) -> String {
        "Only \(have) of those albums had an artist, an album title and a real reason. Call submit_albums "
            + "again now with \(need) more real, released albums, none of them already suggested, each "
            + "with a reason of at most 12 words."
    }

    static func request(profile: String, exclude: [String], count: Int) -> String {
        var parts = [profile]
        if !exclude.isEmpty { parts.append(([alreadySuggested] + exclude.map { "- \($0)" }).joined(separator: "\n")) }
        parts.append(instruction(count))
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    public static let tool = ToolSpec(
        name: RecommendationAgent.submitAlbums,
        description: "Submit the album suggestions. Call this right away, once, with every album.",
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
                            "reason": ["type": "string", "description": "Why this listener may love it: a real phrase of at most 12 words, never placeholder text."],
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
         "Only of those albums had an artist, an album title and a real reason. Call submit_albums again now with more real, released albums, none of them already suggested, each with a reason of at most 12 words.",
         tool.name, tool.description, tool.parameters.jsonString()] + TasteProfile.Heading.all
    }
}
