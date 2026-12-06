import CoreGraphics
import Foundation

/// Where the blurred backgrounds get their pixels. Never a Spotify URL.
public enum BlurSource: Sendable, Equatable {
    case image(URL)
    case mesh([RGBColor])
}

/// Finds a non-Spotify copy of an album's cover (Apple's iTunes catalog, then the Cover Art
/// Archive), falling back to a color mesh built from an already-loaded cover image.
public actor BlurArtSource {
    private let session: URLSession
    private let cache: ArtCache
    private let sleep: @Sendable (Double) async -> Void
    private let musicBrainzInterval: Double = 1.0
    private var lastMusicBrainz: ContinuousClock.Instant?
    private var memo: [String: BlurSource] = [:]

    /// - Parameter sleep: waits the given seconds; injected so tests don't pause.
    public init(session: URLSession = .shared,
                cache: ArtCache,
                sleep: @escaping @Sendable (Double) async -> Void = { s in
                    try? await Task.sleep(for: .seconds(s))
                }) {
        self.session = session
        self.cache = cache
        self.sleep = sleep
    }

    /// Cached bytes for a `.image` URL, via the disk cache.
    public func imageData(for url: URL) async throws -> Data {
        try await cache.data(for: url)
    }

    /// Never throws. `coverImage` is the already-loaded Spotify cover, used only to derive
    /// mesh colors; this type never fetches Spotify art itself.
    public func blurSource(upc: String?, artist: String, album: String,
                           coverImage: @Sendable () async -> CGImage? = { nil }) async -> BlurSource {
        let key = (upc.flatMap { $0.isEmpty ? nil : $0 }).map { "upc:\($0)" }
            ?? "name:\(Self.normalize(artist))|\(Self.normalize(album))"
        if let hit = memo[key] { return hit }

        if let found = await findImage(upc: upc, artist: artist, album: album) {
            let s = BlurSource.image(found)
            memo[key] = s
            return s
        }
        if let image = await coverImage() {
            return .mesh(dominantColors(of: image))
        }
        return .mesh([RdioTheme.Color.toolbar])
    }

    private func findImage(upc: String?, artist: String, album: String) async -> URL? {
        let upc = upc.flatMap { $0.isEmpty ? nil : $0 }
        if let upc, let u = await itunesLookup(upc: upc) { return u }
        if let u = await itunesSearch(artist: artist, album: album) { return u }
        if let upc, let u = await coverArtArchive(upc: upc) { return u }
        return nil
    }

    // MARK: iTunes

    private struct ITunesResponse: Decodable {
        struct Item: Decodable {
            let artistName: String?
            let collectionName: String?
            let artworkUrl100: String?
        }
        let results: [Item]
    }

    private func itunesLookup(upc: String) async -> URL? {
        guard let url = Self.url("https://itunes.apple.com/lookup",
                                 ["upc": upc, "entity": "album"]),
              let items = await itunes(url) else { return nil }
        return items.lazy.compactMap { Self.artwork($0.artworkUrl100) }.first
    }

    private func itunesSearch(artist: String, album: String) async -> URL? {
        guard let url = Self.url("https://itunes.apple.com/search",
                                 ["term": "\(artist) \(album)", "entity": "album", "limit": "5"]),
              let items = await itunes(url) else { return nil }
        let wantArtist = Self.normalize(artist), wantAlbum = Self.normalize(album)
        return items.lazy.compactMap { item -> URL? in
            guard Self.normalize(item.artistName ?? "") == wantArtist,
                  Self.normalize(item.collectionName ?? "") == wantAlbum else { return nil }
            return Self.artwork(item.artworkUrl100)
        }.first
    }

    private func itunes(_ url: URL) async -> [ITunesResponse.Item]? {
        guard let data = await fetch(URLRequest(url: url)) else { return nil }
        return (try? JSONDecoder().decode(ITunesResponse.self, from: data))?.results
    }

    private static func artwork(_ s: String?) -> URL? {
        guard let s, !s.isEmpty else { return nil }
        let rewritten = s.replacingOccurrences(of: "100x100bb", with: "600x600bb")
        guard let u = URL(string: rewritten), u.host?.contains("scdn.co") == false else { return nil }
        return u
    }

    // MARK: MusicBrainz and Cover Art Archive

    private struct MBResponse: Decodable {
        struct Release: Decodable { let id: String }
        let releases: [Release]
    }

    private func coverArtArchive(upc: String) async -> URL? {
        guard let url = Self.url("https://musicbrainz.org/ws/2/release/",
                                 ["query": "barcode:\(upc)", "fmt": "json"]) else { return nil }
        await throttleMusicBrainz()
        var req = URLRequest(url: url)
        req.setValue("RIPdio/\(RIPdioKit.version) ( https://github.com/ripdio )", forHTTPHeaderField: "User-Agent")
        guard let data = await fetch(req),
              let mbid = (try? JSONDecoder().decode(MBResponse.self, from: data))?.releases.first?.id,
              let art = URL(string: "https://coverartarchive.org/release/\(mbid)/front-500") else { return nil }
        // The archive answers a missing cover with 404; confirm it exists before trusting it.
        var head = URLRequest(url: art)
        head.httpMethod = "HEAD"
        guard await fetch(head) != nil else { return nil }
        return art
    }

    /// Keeps MusicBrainz requests at least one second apart. The slot is reserved before
    /// suspending, so concurrent callers (actor reentrancy) each get their own later slot.
    private func throttleMusicBrainz() async {
        let clock = ContinuousClock()
        let now = clock.now
        let interval = Duration.seconds(musicBrainzInterval)
        let next = max(now, lastMusicBrainz.map { $0 + interval } ?? now)
        lastMusicBrainz = next
        guard next > now else { return }
        let d = now.duration(to: next)
        await sleep(Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)
    }

    // MARK: Helpers

    /// Body of a 2xx response, or nil on any failure.
    private func fetch(_ request: URLRequest) async -> Data? {
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return data
    }

    private static func url(_ base: String, _ query: [String: String]) -> URL? {
        var c = URLComponents(string: base)
        c?.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return c?.url
    }

    /// Lowercase, no diacritics or punctuation, single spaces; drops "(Deluxe...)"-style
    /// suffixes and a leading "the".
    static func normalize(_ s: String) -> String {
        var t = s
        let marks = ["deluxe", "remaster", "expanded", "anniversary", "edition"]
        while let r = t.range(of: #"\s*[\(\[][^\)\]]*[\)\]]\s*$"#, options: .regularExpression),
              marks.contains(where: { t[r].lowercased().contains($0) }) {
            t.removeSubrange(r)
        }
        // Also drop an unbracketed " - Remastered 2011" style tail.
        if let r = t.range(of: #"\s+-\s+[^-]*(remaster|deluxe|expanded|anniversary|edition)[^-]*$"#,
                           options: [.regularExpression, .caseInsensitive]) {
            t.removeSubrange(r)
        }
        t = t.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en_US"))
        t = String(t.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
        var words = t.split(separator: " ").map(String.init)
        if words.first == "the", words.count > 1 { words.removeFirst() }
        return words.joined(separator: " ")
    }
}
