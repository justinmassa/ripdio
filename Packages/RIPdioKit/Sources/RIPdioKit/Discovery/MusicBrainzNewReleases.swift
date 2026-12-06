import Foundation

/// New Releases' "Out this week": official album releases MusicBrainz dates within the past week
/// (release search, one entry per release group). Apple has no public new-releases feed (docs/spike-results.md), MusicBrainz has no
/// popularity, so with a Last.fm key the list is ranked by each artist's listener count.
public actor MusicBrainzNewReleases {
    static let pageSize = 100
    static let maxPages = 5
    /// New albums often reach Spotify a few days late, so a miss is only remembered for a day.
    static let missTTL: TimeInterval = 86_400
    static let keep = 60
    static let maxListenerLookups = 100
    static let listTTL: TimeInterval = 86_400
    static let listenerTTL: TimeInterval = 7 * 86_400

    private let session: URLSession
    private let throttle: MusicBrainzThrottle
    private let listeners: @Sendable () -> (any ListenerCounting)?
    private let resolver: any AlbumResolving
    private let listURL: URL
    private let listenersURL: URL
    private let now: @Sendable () -> Date

    private struct ListCache: Codable { let storedAt: Date; let albums: [Album] }
    private struct Count: Codable { let listeners: Int; let storedAt: Date }
    private var counts: [String: Count]

    public init(session: URLSession = .shared,
                throttle: MusicBrainzThrottle = .shared,
                listeners: @escaping @Sendable () -> (any ListenerCounting)? = { nil },
                resolver: any AlbumResolving,
                cacheDirectory: URL = SpotifyResolver.defaultCacheDirectory,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.session = session
        self.throttle = throttle
        self.listeners = listeners
        self.resolver = resolver
        self.listURL = cacheDirectory.appendingPathComponent("musicbrainz-new-releases.json")
        self.listenersURL = cacheDirectory.appendingPathComponent("lastfm-listeners.json")
        self.now = now
        counts = (try? Data(contentsOf: listenersURL))
            .flatMap { try? JSONDecoder().decode([String: Count].self, from: $0) } ?? [:]
    }

    // MARK: Out this week

    /// Up to 60 albums from the past seven days that resolve on Spotify, best first. Refreshes at
    /// most once a day; the last good list is kept on disk.
    public func outThisWeek() async throws -> [Album] {
        if let data = try? Data(contentsOf: listURL),
           let cached = try? JSONDecoder().decode(ListCache.self, from: data),
           now().timeIntervalSince(cached.storedAt) < Self.listTTL {
            return cached.albums
        }
        let found = try await albums(since: now().addingTimeInterval(-7 * 86_400))
        let ranked = await rank(found)
        var kept: [Album] = []
        var seen = Set<String>()
        var anyFailed = false
        var start = 0
        while kept.count < Self.keep, start < ranked.count {
            let chunk = Array(ranked[start..<min(start + 20, ranked.count)])
            start += chunk.count
            for result in await resolver.resolve(chunk, missTTL: Self.missTTL) {
                switch result {
                case .found(let album): if seen.insert(album.id).inserted { kept.append(album) }
                case .failed: anyFailed = true
                case .miss: break
                }
            }
        }
        kept = Array(kept.prefix(Self.keep))
        // A cancelled or partly failed refresh is shown, never cached.
        if Task.isCancelled { throw CancellationError() }
        if anyFailed { throw DiscoveryError.partial(kept) }
        if !kept.isEmpty, let data = try? JSONEncoder().encode(ListCache(storedAt: now(), albums: kept)) {
            write(data, to: listURL)
        }
        return kept
    }

    /// Listener count order when a Last.fm key exists (at most 100 new lookups per refresh,
    /// counts cached 7 days); otherwise MusicBrainz's own order.
    private func rank(_ albums: [ExternalAlbum]) async -> [ExternalAlbum] {
        guard let lfm = listeners() else { return albums }
        var lookups = 0
        var dirty = false
        for name in albums.map(\.artist) where fresh(name) == nil {
            guard lookups < Self.maxListenerLookups else { break }
            lookups += 1
            // A failed lookup is retried next refresh; "no count" is remembered as zero.
            // (`try?` would flatten the nil count into a failure.)
            let n: Int?
            do { n = try await lfm.artistListeners(name) } catch { continue }
            counts[key(name)] = Count(listeners: n ?? 0, storedAt: now())
            dirty = true
        }
        if dirty, let data = try? JSONEncoder().encode(counts.filter { now().timeIntervalSince($0.value.storedAt) < Self.listenerTTL }) {
            write(data, to: listenersURL)
        }
        return albums.enumerated()
            .sorted { (fresh($0.element.artist) ?? 0, -$0.offset) > (fresh($1.element.artist) ?? 0, -$1.offset) }
            .map(\.element)
    }

    private func fresh(_ artist: String) -> Int? {
        guard let c = counts[key(artist)], now().timeIntervalSince(c.storedAt) < Self.listenerTTL else { return nil }
        return c.listeners
    }

    private func key(_ artist: String) -> String { TitleNormalizer.normalize(artist) }

    // MARK: MusicBrainz search

    /// Official album releases dated between `since` and today, one per release group, in
    /// MusicBrainz score order. Reads pages of 100 (at most five) until `limit` results have been
    /// read or the results run out. Only full YYYY-MM-DD dates in range are kept. The artist is the
    /// first credited artist (what Spotify and Last.fm match best).
    public func albums(since: Date, limit: Int = 500) async throws -> [ExternalAlbum] {
        var found: [(album: ExternalAlbum, score: Int)] = []
        var groups = Set<String>()
        let start = Self.day(since), today = now()
        var offset = 0
        var pages = 0
        while offset < limit, pages < Self.maxPages {
            let page = try await fetch(since: since, offset: offset, size: min(Self.pageSize, limit - offset))
            pages += 1
            offset += page.releases.count
            for r in page.releases {
                guard let date = DayDate.parse(r.date ?? ""), date >= start, date <= today,
                      let artist = r.artistCredit?.first?.name, !artist.isEmpty else { continue }
                if let g = r.releaseGroup?.id, !groups.insert(g).inserted { continue }
                found.append((ExternalAlbum(artist: artist, title: r.title, releaseDate: date, upc: nil), r.score ?? 0))
            }
            if page.releases.isEmpty || offset >= page.count { break }
        }
        return found.enumerated()
            .sorted { ($0.element.score, -$0.offset) > ($1.element.score, -$1.offset) }
            .map(\.element.album)
    }

    private struct SearchPage: Decodable {
        struct Credit: Decodable { let name: String }
        struct Group: Decodable { let id: String }
        struct Release: Decodable {
            let title: String
            let score: Int?
            let date: String?
            let artistCredit: [Credit]?
            let releaseGroup: Group?
            enum CodingKeys: String, CodingKey {
                case title, score, date, artistCredit = "artist-credit", releaseGroup = "release-group"
            }
        }
        let count: Int
        let releases: [Release]
    }

    private func fetch(since: Date, offset: Int, size: Int) async throws -> SearchPage {
        let query = "date:[\(DayDate.format(since)) TO \(DayDate.format(now()))] AND primarytype:album AND status:official"
        let encoded = query.addingPercentEncoding(withAllowedCharacters: Self.queryAllowed) ?? ""
        guard let url = URL(string: "https://musicbrainz.org/ws/2/release/?query=\(encoded)&fmt=json&limit=\(size)&offset=\(offset)")
        else { throw DiscoveryError.network }
        var req = URLRequest(url: url)
        req.setValue(MusicBrainz.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        await throttle.wait()
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw DiscoveryError.network
            }
            return try JSONDecoder().decode(SearchPage.self, from: data)
        } catch {
            if isCancellation(error) { throw CancellationError() }
            throw DiscoveryError.network
        }
    }

    /// Unreserved ASCII only, so `:`, `[`, `]`, `*` and spaces are all escaped.
    private static let queryAllowed = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    /// Start of `date`'s UTC day, matching the day-precision release dates.
    private static func day(_ date: Date) -> Date { DayDate.parse(DayDate.format(date)) ?? date }

    private func write(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
