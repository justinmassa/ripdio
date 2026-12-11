import Foundation
import NaturalLanguage

/// What an artist page shows under its header (owner polish 2026-12-10): the artist's official
/// website and a short bio from Wikipedia. Spotify's API has neither.
public struct ArtistAbout: Codable, Equatable, Sendable {
    /// The artist's own site, from MusicBrainz's "official homepage" links.
    public let website: URL?
    /// Two to four sentences from the start of the English Wikipedia article.
    public let bio: String?
    /// The article the bio came from (the "More" link; CC BY-SA asks for credit and a link).
    public let wikipediaPage: URL?

    public init(website: URL?, bio: String?, wikipediaPage: URL?) {
        self.website = website
        self.bio = bio
        self.wikipediaPage = bio == nil ? nil : wikipediaPage
    }

    public var isEmpty: Bool { website == nil && bio == nil }
}

/// Finds an artist's website and bio: the artist's MBID (MusicBrainzLookup, cached), its links
/// (one MusicBrainz lookup), then the English Wikipedia summary, reached through MusicBrainz's
/// Wikipedia link or its Wikidata item. Only the artist's name goes to MusicBrainz; Wikidata and
/// Wikipedia get only the item or title MusicBrainz named. No Spotify request; nothing goes to
/// an AI. Answers are kept on disk (found 30 days, nothing found 7); a failure at any step is
/// never kept, so the next visit asks again.
public actor ArtistAboutSource {
    static let hitTTL: TimeInterval = 30 * 86400
    static let missTTL: TimeInterval = 7 * 86400
    /// At most this many sentences of the summary are shown.
    static let maxSentences = 4

    private struct Entry: Codable { var about: ArtistAbout?; var storedAt: Date }
    /// A step failed (network, server, unreadable answer): show what there is, keep nothing.
    private struct Unanswered: Error {}

    private let musicBrainz: MusicBrainzLookup
    private let session: URLSession
    private let throttle: PoliteThrottle
    private let fileURL: URL
    private let now: @Sendable () -> Date
    private var cache: [String: Entry]
    private var inFlight: [String: Task<ArtistAbout?, Never>] = [:]

    public init(musicBrainz: MusicBrainzLookup, session: URLSession = .shared, throttle: PoliteThrottle = .wikimedia,
                cacheDirectory: URL = SpotifyResolver.defaultCacheDirectory,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.musicBrainz = musicBrainz
        self.session = session
        self.throttle = throttle
        self.fileURL = cacheDirectory.appendingPathComponent("artist-about.json")
        self.now = now
        if let data = try? Data(contentsOf: fileURL),
           let loaded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            cache = loaded
        } else {
            cache = [:]
        }
    }

    /// The website and bio for a Spotify artist, or nil when nothing was found (or a step failed
    /// before anything was). Never throws: an artist page shows nothing rather than an error.
    public func about(spotifyArtistID id: String, name: String) async -> ArtistAbout? {
        guard !id.isEmpty, !TitleNormalizer.normalize(name).isEmpty else { return nil }
        if let e = cache[id], now().timeIntervalSince(e.storedAt) <= (e.about == nil ? Self.missTTL : Self.hitTTL) {
            return e.about
        }
        if let running = inFlight[id] { return await running.value }
        let task = Task { await self.fetch(id: id, name: name) }
        inFlight[id] = task
        let result = await task.value
        inFlight[id] = nil
        return result
    }

    // MARK: - Steps

    private func fetch(id: String, name: String) async -> ArtistAbout? {
        let relations: [MBURLRelation]
        do {
            guard let mbid = try await musicBrainz.artistMBID(name) else { return keep(nil, for: id) }
            relations = try await musicBrainz.artistURLRelations(mbid: mbid)
        } catch {
            return nil
        }
        // MusicBrainz names this artist's Spotify page, and it isn't this one: a namesake.
        if Self.namesAnotherSpotifyArtist(relations, spotifyID: id) { return keep(nil, for: id) }
        let website = Self.homepage(relations, artistName: name)
        do {
            let summary = try await wikipediaSummary(relations)
            let about = ArtistAbout(website: website, bio: summary?.bio, wikipediaPage: summary?.page)
            return keep(about.isEmpty ? nil : about, for: id)
        } catch {
            let partial = ArtistAbout(website: website, bio: nil, wikipediaPage: nil)
            return partial.isEmpty ? nil : partial
        }
    }

    private func keep(_ about: ArtistAbout?, for id: String) -> ArtistAbout? {
        cache[id] = Entry(about: about, storedAt: now())
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(cache) { try? data.write(to: fileURL, options: .atomic) }
        return about
    }

    /// The English article's summary, or nil when MusicBrainz links none or it has no usable text.
    private func wikipediaSummary(_ relations: [MBURLRelation]) async throws -> (bio: String, page: URL?)? {
        var title = Self.englishWikipediaTitle(relations)
        if title == nil, let qid = Self.wikidataItem(relations) {
            title = try await englishTitle(wikidataItem: qid)
        }
        guard let title, let url = Self.summaryURL(title: title) else { return nil }
        guard let data = try await getJSON(url) else { return nil }
        guard let page = try? JSONDecoder().decode(WikiSummary.self, from: data) else { throw Unanswered() }
        guard page.type != "disambiguation", let bio = Self.shortBio(page.extract ?? "") else { return nil }
        let link = page.contentURLs?.desktop?.page.flatMap(URL.init(string:)).flatMap(Self.webURL)
            ?? URL(string: "https://en.wikipedia.org/wiki/\(Self.encodeTitle(title))")
        return (bio, link)
    }

    private func englishTitle(wikidataItem qid: String) async throws -> String? {
        guard let url = URL(string: "https://www.wikidata.org/wiki/Special:EntityData/\(qid).json"),
              let data = try await getJSON(url) else { return nil }
        guard let doc = try? JSONDecoder().decode(WikidataDoc.self, from: data) else { throw Unanswered() }
        // A merged item answers under the item it was merged into, so take whichever came back.
        return doc.entities.values.first?.sitelinks?["enwiki"]?.title
    }

    /// A GET with RIPdio's User-Agent. A 404 is "nothing there" (nil); any other failure throws.
    private func getJSON(_ url: URL) async throws -> Data? {
        var req = URLRequest(url: url)
        req.setValue(RIPdioKit.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        await throttle.wait()
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: req) } catch { throw Unanswered() }
        guard let http = response as? HTTPURLResponse else { throw Unanswered() }
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else { throw Unanswered() }
        return data
    }

    // MARK: - Reading MusicBrainz's links (pure)

    /// The artist's own site among MusicBrainz's "official homepage" links: current ones only,
    /// web addresses only; one whose address carries the artist's name first (a label's artist
    /// page is often listed too), then https, then MusicBrainz's order.
    static func homepage(_ relations: [MBURLRelation], artistName: String) -> URL? {
        let squashed = TitleNormalizer.normalize(artistName).filter { $0.isLetter || $0.isNumber }
        let candidates = relations.enumerated().filter { $0.element.type == "official homepage" && !$0.element.ended }
            .compactMap { pair in webURL(pair.element.url).map { (index: pair.offset, url: $0) } }
        func rank(_ url: URL) -> Int {
            let host = (url.host ?? "").lowercased()
            let named = !squashed.isEmpty && host.filter { $0.isLetter || $0.isNumber }.contains(squashed)
            return (named ? 0 : 2) + (url.scheme == "https" ? 0 : 1)
        }
        return candidates.min { (rank($0.url), $0.index) < (rank($1.url), $1.index) }?.url
    }

    /// The title of a current English Wikipedia link, if MusicBrainz has one.
    static func englishWikipediaTitle(_ relations: [MBURLRelation]) -> String? {
        for r in relations where r.type == "wikipedia" && !r.ended {
            guard r.url.host?.lowercased() == "en.wikipedia.org" else { continue }
            let path = r.url.path   // percent-decoded
            guard path.hasPrefix("/wiki/") else { continue }
            let title = String(path.dropFirst("/wiki/".count))
            if !title.isEmpty { return title }
        }
        return nil
    }

    /// The Wikidata item (Q123) of a current Wikidata link.
    static func wikidataItem(_ relations: [MBURLRelation]) -> String? {
        for r in relations where r.type == "wikidata" && !r.ended {
            guard r.url.host?.lowercased().hasSuffix("wikidata.org") == true else { continue }
            let last = r.url.lastPathComponent
            if last.first == "Q", last.count > 1, last.dropFirst().allSatisfy(\.isNumber) { return last }
        }
        return nil
    }

    /// True when MusicBrainz lists Spotify artist pages for this artist and none is `spotifyID`.
    static func namesAnotherSpotifyArtist(_ relations: [MBURLRelation], spotifyID: String) -> Bool {
        let ids = relations.compactMap { r -> String? in
            guard r.url.host?.lowercased() == "open.spotify.com" else { return nil }
            let parts = r.url.pathComponents.filter { $0 != "/" }
            guard let i = parts.firstIndex(of: "artist"), i + 1 < parts.count else { return nil }
            return parts[i + 1]
        }
        return !ids.isEmpty && !ids.contains(spotifyID)
    }

    /// The REST summary URL for an article title; every character but letters, digits and
    /// `-._~` is percent-encoded, so "AC/DC" stays one title.
    static func summaryURL(title: String) -> URL? {
        URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/\(encodeTitle(title))")
    }

    static func encodeTitle(_ title: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let underscored = title.replacingOccurrences(of: " ", with: "_")
        return underscored.addingPercentEncoding(withAllowedCharacters: allowed) ?? underscored
    }

    /// The first `maxSentences` sentences of the plain-text extract, or nil when it is empty.
    /// A one-word "sentence" ("St." in "St. Vincent") is joined to the one after it.
    static func shortBio(_ extract: String) -> String? {
        let text = extract.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var sentences: [String] = []
        var carry = ""
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let piece = carry + text[range]
            if !piece.trimmingCharacters(in: .whitespaces).contains(" ") {
                carry = piece
                return true
            }
            carry = ""
            sentences.append(piece.trimmingCharacters(in: .whitespacesAndNewlines))
            return sentences.count < maxSentences
        }
        if sentences.count < maxSentences, !carry.isEmpty { sentences.append(carry.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let joined = sentences.filter { !$0.isEmpty }.joined(separator: " ")
        return joined.isEmpty ? text : joined
    }

    /// Only http and https addresses are ever opened.
    static func webURL(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }

    // MARK: - Answers

    private struct WikiSummary: Decodable {
        struct Desktop: Decodable { let page: String? }
        struct ContentURLs: Decodable { let desktop: Desktop? }
        let type: String?
        let extract: String?
        let contentURLs: ContentURLs?
        enum CodingKeys: String, CodingKey { case type, extract, contentURLs = "content_urls" }
    }

    private struct WikidataDoc: Decodable {
        struct Sitelink: Decodable { let title: String }
        struct Item: Decodable { let sitelinks: [String: Sitelink]? }
        let entities: [String: Item]
    }
}

/// Whether an artist page's bio shows whole (owner polish: three lines by default, "More" to open
/// it in place, "Less" to close it). Opening one artist's bio never carries to the next artist.
public struct ArtistBioExpansion: Equatable, Sendable {
    public static let collapsedLines = 3

    public enum Control: Equatable, Sendable { case none, more, less }

    public private(set) var artistID: String?
    public private(set) var expanded = false

    public init() {}

    /// The page now shows this artist: a different one starts collapsed.
    public mutating func show(artistID: String) {
        guard artistID != self.artistID else { return }
        self.artistID = artistID
        expanded = false
    }

    public mutating func toggle() { expanded.toggle() }

    /// The line limit for the bio text: three collapsed, none open.
    public var lineLimit: Int? { expanded ? nil : Self.collapsedLines }

    /// "More" only when three lines cut the bio short; "Less" whenever it is open.
    public func control(truncated: Bool) -> Control {
        expanded ? .less : truncated ? .more : .none
    }
}
