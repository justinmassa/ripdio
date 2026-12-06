import Foundation

/// Discovery for Home, Trending, New Releases, Recommendations and Browse (spec 5.2 to 5.6).
/// Pure fetching: no caching here (see `DiscoveryCache`), and nothing involves AI. Last.fm-backed
/// calls throw `DiscoveryError.lastfmMissing` when no key is stored.
public actor DiscoveryService {
    /// How far back "New from your artists" looks.
    public static let newFromArtistsWindow: TimeInterval = 28 * 86_400
    static let maxArtistsPolled = 40
    static let chartArtists = 24
    static let recommendationSeeds = 5
    static let similarPerSeed = 10
    static let maxRecommendations = 30
    static let maxPopular = 40
    /// Misses for brand-new albums are retried after a day; they reach Spotify late.
    static let newReleaseMissTTL: TimeInterval = 86_400

    private let spotify: any DiscoverySpotifyAPI
    private let lastFMProvider: @Sendable () -> (any LastFMDiscovering)?
    private let resolver: any AlbumResolving
    private let library: @Sendable () async -> LibrarySnapshot
    private let playLog: PlayLog?
    private let outThisWeek: @Sendable () async throws -> [Album]
    private let popularNew: @Sendable () async throws -> [ExternalAlbum]
    private let limiter: RequestLimiter
    private let now: @Sendable () -> Date

    /// - Parameters:
    ///   - lastFM: read on every call, so a key added in Settings takes effect without a relaunch.
    ///   - library: what the user has saved and follows; the caller should wait for it to load.
    ///   - outThisWeek: "Out this week" (Spotify `tag:new`), already ranked.
    ///   - popularNew: Apple's most-played albums released recently.
    ///   - limiter: the Spotify request limiter, shared with the resolver.
    public init(spotify: any DiscoverySpotifyAPI,
                lastFM: @escaping @Sendable () -> (any LastFMDiscovering)?,
                resolver: any AlbumResolving,
                library: @escaping @Sendable () async -> LibrarySnapshot,
                playLog: PlayLog?,
                outThisWeek: @escaping @Sendable () async throws -> [Album] = { [] },
                popularNew: @escaping @Sendable () async throws -> [ExternalAlbum] = { [] },
                limiter: RequestLimiter = RequestLimiter(),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.spotify = spotify
        self.lastFMProvider = lastFM
        self.resolver = resolver
        self.library = library
        self.playLog = playLog
        self.outThisWeek = outThisWeek
        self.popularNew = popularNew
        self.limiter = limiter
        self.now = now
    }

    public var hasLastFM: Bool { lastFMProvider() != nil }

    private func lastFM() throws -> any LastFMDiscovering {
        guard let l = lastFMProvider() else { throw DiscoveryError.lastfmMissing }
        return l
    }

    // MARK: Home

    /// The last 10 albums and playlists played: RIPdio's play log merged with Spotify's
    /// recently-played contexts, newest first, each once. Playlists Spotify reports are kept only
    /// when they are in the user's library (that is where their name and art come from).
    public func keepListening() async throws -> [QueueItem] {
        var candidates: [(key: String, item: QueueItem, at: Date)] = []
        for p in playLog?.recentPlayed(limit: 50) ?? [] {
            guard let key = Self.contextKey(p.item.kind) else { continue }
            candidates.append((key, p.item, p.playedAt))
        }
        let history = try await spotify.recentlyPlayed(limit: 50)
        let playlists = await library().playlists
        for h in history {
            guard let uri = h.context?.uri, let at = Self.parseTime(h.playedAt) else { continue }
            let parts = uri.split(separator: ":").map(String.init)
            guard parts.count == 3 else { continue }
            switch parts[1] {
            case "album":
                guard let album = h.track.album, album.id == parts[2] else { continue }
                let item = QueueItem(kind: .album(id: album.id), title: album.name,
                                     subtitle: h.track.artists.map(\.name).joined(separator: ", "),
                                     artURL: QueueItem.artURL(album.images), trackURIs: [])
                candidates.append(("album:\(album.id)", item, at))
            case "playlist":
                guard let p = playlists.first(where: { $0.id == parts[2] }) else { continue }
                let item = QueueItem(kind: .playlist(id: p.id), title: p.name, subtitle: "by \(p.ownerName)",
                                     artURL: QueueItem.artURL(p.images), trackURIs: [])
                candidates.append(("playlist:\(p.id)", item, at))
            default: continue
            }
        }
        var seen = Set<String>()
        return candidates.enumerated()
            .sorted { $0.element.at == $1.element.at ? $0.offset < $1.offset : $0.element.at > $1.element.at }
            .filter { seen.insert($0.element.key).inserted }
            .prefix(10)
            .map(\.element.item)
    }

    private static func contextKey(_ kind: QueueItemKind) -> String? {
        switch kind {
        case .album(let id): "album:\(id)"
        case .playlist(let id): "playlist:\(id)"
        case .track, .station: nil
        }
    }

    /// Albums released on or after `since` by followed artists and the artists of saved albums,
    /// newest first. Polls at most 40 artists (followed first), four at a time, first page only.
    public func newFromYourArtists(since: Date) async throws -> [Album] {
        let lib = await library()
        var ids: [String] = []
        var seen = Set<String>()
        for id in lib.followedArtists.map(\.id) + lib.savedAlbums.compactMap(\.artists.first?.id)
        where seen.insert(id).inserted {
            ids.append(id)
        }
        let spotify = spotify, limiter = limiter
        let polled = Array(ids.prefix(Self.maxArtistsPolled))
        // One artist failing is skipped; every artist failing is an outage, not "nothing new".
        let pages: [[Album]?] = try await FanOut.map(polled, limit: 4) { id in
            try? await limiter.run { try await spotify.artistAlbums(id: id, groups: [.album], offset: 0).items }
        }
        // Cancelled pages also come back nil; that is not an outage, and the list is incomplete.
        if Task.isCancelled { throw CancellationError() }
        if !polled.isEmpty, pages.allSatisfy({ $0 == nil }) { throw DiscoveryError.network }
        var albumIDs = Set<String>()
        return pages.compactMap { $0 }.joined()
            .compactMap { a -> (Album, Date)? in
                guard let d = DayDate.parse(a.releaseDate), d >= since, d <= now() else { return nil }
                return (a, d)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
            .filter { albumIDs.insert($0.id).inserted }
    }

    // MARK: Trending

    /// `.you`: albums ranked by how many of your top tracks (about four weeks) they hold.
    /// `.everyone`: Last.fm's chart artists, each represented by their top album on Spotify.
    public func trending(scope: TrendingScope) async throws -> [Album] {
        switch scope {
        case .you:
            let tracks = try await spotify.topTracks(range: .shortTerm)
            var counts: [String: Int] = [:]
            var order: [String] = []
            var albums: [String: Album] = [:]
            for t in tracks {
                guard let ref = t.album else { continue }
                if counts[ref.id] == nil {
                    order.append(ref.id)
                    albums[ref.id] = Album(id: ref.id, name: ref.name, uri: ref.uri, artists: t.artists, images: ref.images)
                }
                counts[ref.id, default: 0] += 1
            }
            return order.enumerated()
                .sorted { (counts[$0.element]!, -$0.offset) > (counts[$1.element]!, -$1.offset) }
                .compactMap { albums[$0.element] }
        case .everyone:
            let lfm = try lastFM()
            let artists = try await lfm.chartTopArtists(limit: Self.chartArtists)
            return try await topAlbums(of: artists.map(\.name), lastFM: lfm)
        }
    }

    // MARK: New releases

    /// "New from your artists", "Out this week" (Spotify `tag:new`), "Popular new albums" (Apple), each
    /// album in only its first section. A section that fails is left empty and listed in `failed`;
    /// if all fail, this throws.
    public func newReleaseSections() async throws -> NewReleaseSections {
        let since = now().addingTimeInterval(-Self.newFromArtistsWindow)
        var failed: Set<NewReleaseSections.Part> = []
        var firstError: Error?
        let mineOutcome = await outcome { try await newFromYourArtists(since: since) }
        let weekOutcome = await outcome { try await outThisWeek() }
        let popularOutcome = await outcome {
            let external = Array(try await popularNew().prefix(Self.maxPopular))
            return try await resolver.resolve(external, missTTL: Self.newReleaseMissTTL).foundOrPartial()
        }
        // A partial section keeps what it found and is marked failed (so it isn't cached).
        func take(_ part: NewReleaseSections.Part, _ o: Outcome) throws -> [Album] {
            switch o {
            case .ok(let a): return a
            case .partial(let a): failed.insert(part); return a
            case .cancelled: throw CancellationError()
            case .failed(let e): failed.insert(part); firstError = firstError ?? e; return []
            }
        }
        let mine = try take(.fromYourArtists, mineOutcome)
        let week = try take(.outThisWeek, weekOutcome)
        let popular = try take(.popular, popularOutcome)
        if failed.count == 3, let firstError { throw firstError }
        var seen = Set(mine.map(\.id))
        let weekOnly = week.filter { seen.insert($0.id).inserted }
        var sections = NewReleaseSections(fromYourArtists: mine, outThisWeek: weekOnly,
                                          popular: popular.filter { seen.insert($0.id).inserted })
        sections.failed = failed
        return sections
    }

    private enum Outcome: Sendable {
        case ok([Album]), partial([Album]), cancelled, failed(any Error)
    }

    private func outcome(_ op: () async throws -> [Album]) async -> Outcome {
        do { return .ok(try await op()) } catch DiscoveryError.partial(let found) {
            return .partial(found)
        } catch {
            return isCancellation(error) ? .cancelled : .failed(error)
        }
    }

    /// The three sections as one list: your artists first, no duplicates, unresolved dropped.
    public func newReleases() async throws -> [Album] {
        try await newReleaseSections().all
    }

    // MARK: Recommendations

    /// Albums by Last.fm artists similar to your Spotify top artists, leaving out albums you saved
    /// and artists you already follow (or that seeded the list).
    public func recommendations() async throws -> [Album] {
        let lfm = try lastFM()
        let seeds = try await spotify.topArtists(range: .mediumTerm).prefix(Self.recommendationSeeds)
        let lib = await library()
        let known = Set((lib.followedArtists.map(\.name) + seeds.map(\.name)).map(TitleNormalizer.normalize))
        var names: [String] = []
        var seen = known
        for seed in seeds {
            for a in try await lfm.similarArtists(seed.name, limit: Self.similarPerSeed)
            where seen.insert(TitleNormalizer.normalize(a.name)).inserted {
                names.append(a.name)
            }
        }
        let saved = Set(lib.savedAlbums.map(\.id))
        let followedIDs = Set(lib.followedArtists.map(\.id))
        return try await topAlbums(of: Array(names.prefix(Self.maxRecommendations)), lastFM: lfm)
            .filter { a in !saved.contains(a.id) && !a.artists.contains { followedIDs.contains($0.id) } }
    }

    // MARK: Browse

    public func browseTags() async throws -> [String] {
        try await lastFM().topTags(limit: 30)
    }

    public func albums(forTag tag: String) async throws -> [Album] {
        let found = try await lastFM().topAlbums(tag: tag, limit: 30)
        let external = found.map { ExternalAlbum(artist: $0.artist, title: $0.name, releaseDate: nil, upc: nil) }
        return Self.unique(try await resolver.resolve(external, missTTL: nil).foundOrPartial())
    }

    // MARK: Helpers

    /// Each artist's top Last.fm album, resolved on Spotify; misses dropped, order kept.
    private func topAlbums(of artists: [String], lastFM lfm: any LastFMDiscovering) async throws -> [Album] {
        let picks = try await FanOut.map(artists, limit: 4) { name -> ExternalAlbum? in
            guard let top = try await lfm.artistTopAlbums(name, limit: 1).first else { return nil }
            return ExternalAlbum(artist: top.artist, title: top.name, releaseDate: nil, upc: nil)
        }
        return Self.unique(try await resolver.resolve(picks.compactMap { $0 }, missTTL: nil).foundOrPartial())
    }

    private static func unique(_ albums: [Album]) -> [Album] {
        var seen = Set<String>()
        return albums.filter { seen.insert($0.id).inserted }
    }

    /// Spotify's `played_at`, with or without fractional seconds.
    static func parseTime(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}
