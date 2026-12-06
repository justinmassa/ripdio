import Foundation

/// New Releases' "Out this week": Spotify's own `tag:new` album search (albums released in about
/// the past two weeks). MusicBrainz can't do this: its search dates recent releases by year only
/// (docs/spike-results.md). The list is ranked by each artist's sitewide ListenBrainz rank when one is available.
public actor SpotifyNewReleases {
    public static let query = "tag:new"
    static let pageSize = 10   // Spotify's Dev Mode search maximum
    static let maxPages = 10
    static let keep = 60
    static let listTTL: TimeInterval = 86_400

    private let search: any SpotifySearching
    private let limiter: RequestLimiter
    private let ranks: @Sendable () -> (any ArtistRanking)?
    private let listURL: URL
    private let now: @Sendable () -> Date

    private struct ListCache: Codable { let storedAt: Date; let albums: [Album] }

    /// - Parameter limiter: the Spotify limiter shared with the resolver and artist polls.
    public init(search: any SpotifySearching,
                limiter: RequestLimiter = RequestLimiter(),
                ranks: @escaping @Sendable () -> (any ArtistRanking)? = { nil },
                cacheDirectory: URL = SpotifyResolver.defaultCacheDirectory,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.search = search
        self.limiter = limiter
        self.ranks = ranks
        self.listURL = cacheDirectory.appendingPathComponent("spotify-new-releases.json")
        self.now = now
    }

    /// Up to 60 new albums (album type "album" only), best first. Refreshes at most once a day; the last complete list is
    /// kept on disk. A later page failing gives `DiscoveryError.partial` (shown, not cached); the
    /// first page failing is a network error; cancellation is passed on and nothing is cached.
    public func albums() async throws -> [Album] {
        if let data = try? Data(contentsOf: listURL),
           let cached = try? JSONDecoder().decode(ListCache.self, from: data),
           now().timeIntervalSince(cached.storedAt) < Self.listTTL {
            return cached.albums.filter(Self.isAlbum)
        }
        var found: [Album] = []
        var seen = Set<String>()
        var failed = false
        for page in 0..<Self.maxPages {
            let offset = page * Self.pageSize
            let search = search
            let result: SearchResults
            do {
                result = try await limiter.run { try await search.search(Self.query, types: [.album], offset: offset) }
            } catch {
                if isCancellation(error) { throw CancellationError() }
                if found.isEmpty { throw DiscoveryError.network }
                failed = true
                break
            }
            let items = result.albums?.items ?? []
            for a in items where Self.isAlbum(a) && seen.insert(a.id).inserted { found.append(a) }
            if items.isEmpty || result.albums?.next == nil { break }
        }
        if Task.isCancelled { throw CancellationError() }
        let kept = Array(await rank(found).prefix(Self.keep))
        if Task.isCancelled { throw CancellationError() }
        if failed { throw DiscoveryError.partial(kept) }
        if !kept.isEmpty, let data = try? JSONEncoder().encode(ListCache(storedAt: now(), albums: kept)) {
            write(data, to: listURL)
        }
        return kept
    }

    /// Full albums only: `tag:new` also returns singles and compilations.
    static func isAlbum(_ a: Album) -> Bool { a.albumType.lowercased() == "album" }

    /// Sitewide-artist-rank order when ranks are available (best rank first); unranked albums
    /// follow in Spotify's order. A failed or missing ranking keeps Spotify's order.
    private func rank(_ albums: [Album]) async -> [Album] {
        guard let source = ranks(), let table = try? await source.artistRanks(), !table.isEmpty else { return albums }
        func score(_ a: Album) -> Int {
            a.artists.compactMap { table[TitleNormalizer.normalize($0.name)] }.min() ?? Int.max
        }
        return albums.enumerated()
            .sorted { (score($0.element), $0.offset) < (score($1.element), $1.offset) }
            .map(\.element)
    }

    private func write(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// Trending's default follows whether a Last.fm key is stored: Everyone with one, You without.
public struct LastFMKeyTracker: Sendable {
    public private(set) var hasKey: Bool

    public init(hasKey: Bool) { self.hasKey = hasKey }

    public var defaultScope: TrendingScope { hasKey ? .everyone : .you }

    /// The new default scope when presence changed, else nil.
    public mutating func update(hasKey now: Bool) -> TrendingScope? {
        guard now != hasKey else { return nil }
        hasKey = now
        return defaultScope
    }
}

/// ListenBrainz's most-listened artists of the month (top 1000), as name to rank. Kept 24 hours in
/// memory and in `lb-cache/sitewide-artists.json`; a failed refresh falls back to the stale copy.
public actor SitewideArtistRanks: ArtistRanking {
    static let ttl: TimeInterval = 86_400
    static let count = 1000

    private struct Stored: Codable { let storedAt: Date; let ranks: [String: Int] }

    private let listenBrainz: any ListenBrainzDiscovering
    private let fileURL: URL
    private let now: @Sendable () -> Date
    private var memory: Stored?

    public init(listenBrainz: any ListenBrainzDiscovering,
                cacheDirectory: URL = SpotifyResolver.defaultCacheDirectory,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.listenBrainz = listenBrainz
        self.fileURL = cacheDirectory.appendingPathComponent("lb-cache").appendingPathComponent("sitewide-artists.json")
        self.now = now
    }

    public func artistRanks() async throws -> [String: Int] {
        let stored = memory ?? (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        if let stored, now().timeIntervalSince(stored.storedAt) < Self.ttl {
            memory = stored
            return stored.ranks
        }
        do {
            let artists = try await listenBrainz.sitewideTopArtists(range: .thisMonth, count: Self.count)
            var ranks: [String: Int] = [:]
            for (i, a) in artists.enumerated() {
                let key = TitleNormalizer.normalize(a.name)
                if ranks[key] == nil { ranks[key] = i + 1 }
            }
            let fresh = Stored(storedAt: now(), ranks: ranks)
            memory = fresh
            if let data = try? JSONEncoder().encode(fresh) {
                try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: fileURL, options: .atomic)
            }
            return ranks
        } catch {
            if isCancellation(error) { throw CancellationError() }
            if let stored { return stored.ranks }
            throw error
        }
    }
}
