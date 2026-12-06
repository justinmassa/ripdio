import Foundation

/// The single choke point for rAIdio's privacy rule (spec 6, Policy III.14): the AI provider may
/// receive only what the user typed and their ListenBrainz data. Every provider hands this guard the
/// final encoded request body before sending; it throws `RAIdioError.blockedSpotifyData` on
/// - any `spotify:` URI (also percent-encoded), `open.spotify.com`, `api.spotify.com` or
///   `spotify.link` URL (so any Spotify ID in one),
/// - any `scdn.co` URL (Spotify's art and preview hosts),
/// - any name Spotify sent us this session (track, album, artist, playlist) that did not also
///   come from an allowed source: the user's own words, ListenBrainz tool results, the model's own
///   output, or RIPdio's fixed prompt and tool text.
public final class RAIdioRequestGuard: RequestChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var spotifyNames: Set<String> = []
    private var allowed = WordIndex()
    private let observer: (@Sendable (Data) -> Void)?

    /// - Parameter observer: sees each body that passes or fails (DEBUG request log). Bodies never
    ///   contain keys; keys travel in headers.
    public init(observer: (@Sendable (Data) -> Void)? = nil) {
        self.observer = observer
    }

    /// Names that came from Spotify responses.
    public func addSpotifyNames<S: Sequence>(_ names: S) where S.Element == String {
        lock.withLock { for n in names { let f = Fold.fold(n); if Fold.isMatchable(f) { spotifyNames.insert(f) } } }
    }

    /// Text that may be sent even if a Spotify name appears in it.
    public func allow(_ text: String) {
        lock.withLock { allowed.add(text) }
    }

    public func check(_ body: Data) throws {
        observer?(body)
        let corpus = lock.withLock { spotifyNames.filter { !allowed.contains($0) } }
        try Self.check(body, spotifyCorpus: corpus)
    }

    // MARK: The rule

    /// Throws if `requestBody` carries a Spotify URI or URL, a Spotify art URL, or any name in
    /// `spotifyCorpus` (whole words, ignoring case and accents) in its free text.
    public static func check(_ requestBody: Data, spotifyCorpus: Set<String>) throws {
        let raw = String(decoding: requestBody, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
        for pattern in patterns where raw.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
            throw RAIdioError.blockedSpotifyData
        }
        guard !spotifyCorpus.isEmpty else { return }
        let text: WordIndex
        if let json = try? JSONDecoder().decode(JSONValue.self, from: requestBody) {
            var values: [String] = []
            freeText(json, key: nil, into: &values)
            text = WordIndex(values)
        } else {
            text = WordIndex([raw])
        }
        for name in spotifyCorpus {
            let f = Fold.fold(name)
            if Fold.isMatchable(f), text.contains(f) { throw RAIdioError.blockedSpotifyData }
        }
    }

    static let patterns = [
        // A Spotify URI, with either colon plain or percent-encoded once or more (%3A, %253A, ...).
        #"spotify(:|%(25)*3a)[a-z]+(:|%(25)*3a)"#,
        // Spotify's short links, which redirect to open.spotify.com.
        #"\bspotify\.link\b"#,
        #"open\.spotify\.com"#,
        #"api\.spotify\.com"#,
        #"[a-z0-9.-]*\bscdn\.co\b"#,
    ]

    /// Protocol plumbing (roles, block types, ids, model name) is not free text: an artist called
    /// Tool must not block OpenAI's `"role": "tool"`.
    static let structuralKeys: Set<String> = ["role", "type", "id", "tool_use_id", "tool_call_id", "model",
                                              "thoughtSignature", "finish_reason", "stop_reason"]

    private static func freeText(_ v: JSONValue, key: String?, into out: inout [String]) {
        switch v {
        case .string(let s): if key.map({ !structuralKeys.contains($0) }) ?? true { out.append(s) }
        case .array(let a): for e in a { freeText(e, key: key, into: &out) }
        case .object(let o): for (k, e) in o { freeText(e, key: k, into: &out) }
        case .number, .bool, .null: break
        }
    }
}

/// Case- and accent-folded text with whole-word search. A word set makes the common case (a
/// library name that appears nowhere) cheap.
struct WordIndex {
    private var texts: [String] = []
    private var words: Set<Substring> = []

    init(_ texts: [String] = []) { for t in texts { add(t) } }

    mutating func add(_ text: String) {
        let f = Fold.fold(text)
        guard !f.isEmpty else { return }
        texts.append(f)
        words.formUnion(f.split(whereSeparator: { !Fold.isWordChar($0) }))
    }

    /// True if folded `name` appears as whole words in any text.
    func contains(_ name: String) -> Bool {
        let nameWords = name.split(whereSeparator: { !Fold.isWordChar($0) })
        guard let first = nameWords.first, words.contains(first) else { return false }
        if nameWords.count == 1 && name.allSatisfy({ Fold.isWordChar($0) }) { return true }
        return texts.contains { Fold.containsWord(name, in: $0) }
    }
}

enum Fold {
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Names with fewer than two letters or digits can't be told apart from ordinary text.
    static func isMatchable(_ folded: String) -> Bool {
        folded.filter { $0.isLetter || $0.isNumber }.count >= 2
    }

    static func containsWord(_ needle: String, in hay: String) -> Bool {
        var start = hay.startIndex
        while let r = hay.range(of: needle, range: start..<hay.endIndex) {
            let before = r.lowerBound == hay.startIndex ? nil : hay[hay.index(before: r.lowerBound)]
            let after = r.upperBound == hay.endIndex ? nil : hay[r.upperBound]
            if !isWordChar(before) && !isWordChar(after) { return true }
            start = hay.index(after: r.lowerBound)
        }
        return false
    }

    static func isWordChar(_ c: Character?) -> Bool {
        guard let c else { return false }
        return c.isLetter || c.isNumber || c == "_"
    }
}
