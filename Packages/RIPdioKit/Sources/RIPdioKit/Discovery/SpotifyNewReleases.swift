import Foundation

/// New Releases' "Out this week": Spotify's own `tag:new` album search (albums released in about
/// the past two weeks). MusicBrainz can't do this: its search dates recent releases by year only
/// (docs/spike-results.md). With a Last.fm key the list is ranked by each artist's listener count.
public actor SpotifyNewReleases {
    public static let query = "tag:new"
    static let pageSize = 10   // Spotify's Dev Mode search maximum
    static let maxPages = 10
    static let keep = 60
    static let listTTL: TimeInterval = 86_400
    static let maxListenerLookups = 100
    static let listenerTTL: TimeInterval = 7 * 86_400

    private let search: any SpotifySearching
    private let limiter: RequestLimiter
    private let listeners: @Sendable () -> (any ListenerCounting)?
    private let listURL: URL
    private let listenersURL: URL
    private let now: @Sendable () -> Date

    private struct ListCache: Codable { let storedAt: Date; let albums: [Album] }
    private struct Count: Codable { let listeners: Int; let storedAt: Date }
    private var counts: [String: Count]

    /// - Parameter limiter: the Spotify limiter shared with the resolver and artist polls.
    public init(search: any SpotifySearching,
                limiter: RequestLimiter = RequestLimiter(),
                listeners: @escaping @Sendable () -> (any ListenerCounting)? = { nil },
                cacheDirectory: URL = SpotifyResolver.defaultCacheDirectory,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.search = search
        self.limiter = limiter
        self.listeners = listeners
        self.listURL = cacheDirectory.appendingPathComponent("spotify-new-releases.json")
        self.listenersURL = cacheDirectory.appendingPathComponent("lastfm-listeners.json")
        self.now = now
        counts = (try? Data(contentsOf: listenersURL))
            .flatMap { try? JSONDecoder().decode([String: Count].self, from: $0) } ?? [:]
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

    /// Listener-count order when a Last.fm key exists (at most 100 new lookups per refresh,
    /// counts cached 7 days); otherwise Spotify's order.
    private func rank(_ albums: [Album]) async -> [Album] {
        guard let lfm = listeners() else { return albums }
        var lookups = 0
        var dirty = false
        for name in albums.compactMap(\.artists.first?.name) where fresh(name) == nil {
            guard lookups < Self.maxListenerLookups, !Task.isCancelled else { break }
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
        func score(_ a: Album) -> Int { a.artists.first.flatMap { fresh($0.name) } ?? 0 }
        return albums.enumerated()
            .sorted { (score($0.element), -$0.offset) > (score($1.element), -$1.offset) }
            .map(\.element)
    }

    private func fresh(_ artist: String) -> Int? {
        guard let c = counts[key(artist)], now().timeIntervalSince(c.storedAt) < Self.listenerTTL else { return nil }
        return c.listeners
    }

    private func key(_ artist: String) -> String { TitleNormalizer.normalize(artist) }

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
