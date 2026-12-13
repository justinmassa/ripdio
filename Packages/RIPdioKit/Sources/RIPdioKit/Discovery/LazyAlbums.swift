import Foundation

/// An album list that is looked up on Spotify a page at a time. Every lookup is a request
/// against Spotify's daily quota, so picks wait in `pending` until the screen asks for them.
public struct LazyAlbums: Codable, Sendable, Equatable {
    public var albums: [Album]
    public var pending: [ExternalAlbum]

    /// Where a label's catalog browsing stands, so "More" can fetch older years. Nil for other lists.
    public var cursor: LabelCursor?

    public var canLoadMore: Bool { !pending.isEmpty || cursor != nil }
    public var isEmpty: Bool { albums.isEmpty && pending.isEmpty }

    public init(albums: [Album] = [], pending: [ExternalAlbum] = [], cursor: LabelCursor? = nil) {
        self.albums = albums; self.pending = pending; self.cursor = cursor
    }
}

/// Answers "does the user already have this?" from their saved albums, without a request.
public struct LibraryFilter: Sendable {
    private let ids: Set<String>
    private let names: Set<String>

    public init(_ snapshot: LibrarySnapshot) {
        ids = Set(snapshot.savedAlbums.map(\.id))
        names = Set(snapshot.savedAlbums.flatMap { a in
            a.artists.map { Self.key(artist: $0.name, title: a.name) }
        })
    }

    /// Matches on normalized artist and title ("The Artist", "Title (Deluxe)" count as owned).
    public func owns(artist: String, title: String) -> Bool {
        names.contains(Self.key(artist: artist, title: title))
    }

    public func owns(_ album: Album) -> Bool {
        ids.contains(album.id) || album.artists.contains { owns(artist: $0.name, title: album.name) }
    }

    private static func key(artist: String, title: String) -> String {
        TitleNormalizer.normalize(artist) + "|" + TitleNormalizer.normalize(title)
    }
}

/// Resolves the next page of a `LazyAlbums` list.
public struct LazyResolver: Sendable {
    private let resolver: any AlbumResolving
    private let quotaBlockedUntil: @Sendable () -> Date?
    private let now: @Sendable () -> Date

    public init(resolver: any AlbumResolving,
                quotaBlockedUntil: @escaping @Sendable () -> Date? = { SpotifyQuota.persistent.blockedUntil(path: "/search") },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.resolver = resolver; self.quotaBlockedUntil = quotaBlockedUntil; self.now = now
    }

    /// The error to show while Spotify's daily quota is spent, or nil when lookups may be sent.
    /// Callers check it before paying for picks (an AI batch) that couldn't be looked up anyway.
    public func quotaBlocked() -> SpotifyError? {
        guard let until = quotaBlockedUntil(), until > now() else { return nil }
        return .rateLimited(retryAfter: max(1, Int(until.timeIntervalSince(now()).rounded(.up))), quotaExceeded: true)
    }

    /// Looks up at most `count` pending picks. Picks the library already has cost nothing and
    /// don't count toward `count`. Misses and owned albums are dropped, found ones appended
    /// (no repeats by ID), failed ones stay at the front of `pending`.
    /// - Throws: `SpotifyError.rateLimited` (quota spent, nothing sent), or
    ///   `DiscoveryError.partialLazy` with the updated list when some lookups failed.
    public func next(_ list: LazyAlbums, count: Int, filter: LibraryFilter?) async throws -> LazyAlbums {
        if let blocked = quotaBlocked() { throw blocked }
        var batch: [ExternalAlbum] = []
        var rest = list.pending[...]
        while batch.count < count, let item = rest.first {
            rest = rest.dropFirst()
            if filter?.owns(artist: item.artist, title: item.title) == true { continue }
            batch.append(item)
        }
        guard !batch.isEmpty else { return LazyAlbums(albums: list.albums, pending: Array(rest), cursor: list.cursor) }

        let results = await resolver.resolve(batch, missTTL: nil)
        var albums = list.albums
        var seen = Set(albums.map(\.id))
        var failed: [ExternalAlbum] = []
        for (item, result) in zip(batch, results) {
            switch result {
            case .found(let a):
                if filter?.owns(a) != true, seen.insert(a.id).inserted { albums.append(a) }
            case .miss: break
            case .failed: failed.append(item)
            }
        }
        // A resolver that returned too few answers leaves the unanswered picks pending.
        if results.count < batch.count { failed += batch[results.count...] }
        let out = LazyAlbums(albums: albums, pending: failed + Array(rest), cursor: list.cursor)
        if !failed.isEmpty { throw DiscoveryError.partialLazy(out) }
        return out
    }
}
