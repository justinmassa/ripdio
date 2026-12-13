import Foundation

/// Discovery for Home, Trending, New Releases and Browse (spec 5.2 to 5.6), on ListenBrainz and
/// MusicBrainz. Pure fetching: no caching here (see `DiscoveryCache`), and nothing involves AI.
/// Recommendations live elsewhere.
public actor DiscoveryService {
    /// How far back "New from your artists" looks.
    public static let newFromArtistsWindow: TimeInterval = 28 * 86_400
    /// At most this many `artists/{id}/albums` requests per New Releases refresh; the rest of the
    /// artists come from `ArtistAlbumsCache` and are refreshed in turn on later days.
    static let maxArtistFetches = 10
    /// The endpoint Spotify's daily allowance is counted against for artist albums.
    public static let artistAlbumsEndpoint = "/artists/{id}/albums"
    static let trendingFetch = 48
    static let trendingFirstPage = 24
    static let genreFetch = 100
    static let genreKeep = 60
    static let genrePage = 20
    /// Albums looked up on Spotify per label page, and the most waiting before "More" fetches another span.
    public static let labelPage = 20
    static let maxPopular = 40
    /// Misses for brand-new albums are retried after a day; they reach Spotify late.
    static let newReleaseMissTTL: TimeInterval = 86_400

    private let spotify: any DiscoverySpotifyAPI
    private let listenBrainz: any ListenBrainzDiscovering
    private let genres: any GenreAlbumSearching
    private let labelFetcher: LabelFetcher?
    private let lazy: LazyResolver
    private let resolver: any AlbumResolving
    private let library: @Sendable () async -> LibrarySnapshot
    private let playLog: PlayLog?
    private let outThisWeek: @Sendable () async throws -> [Album]
    private let popularNew: @Sendable () async throws -> [ExternalAlbum]
    private let limiter: RequestLimiter
    private let artistAlbums: ArtistAlbumsCache
    private let artistAlbumsBlocked: @Sendable () -> Bool
    private let artistAlbumsBlockedUntil: @Sendable () -> Date?
    private let now: @Sendable () -> Date

    /// - Parameters:
    ///   - listenBrainz: sitewide charts and popularity (public data, no token).
    ///   - genres: MusicBrainz's albums by tag.
    ///   - library: what the user has saved and follows; the caller should wait for it to load.
    ///   - outThisWeek: "Out this week" (Spotify `tag:new`), already ranked.
    ///   - popularNew: Apple's most-played albums released recently.
    ///   - limiter: the Spotify request limiter, shared with the resolver.
    ///   - quotaBlockedUntil: when Spotify's daily quota is spent; lazy lists send nothing until then.
    ///   - artistAlbums: each artist's albums page, shared with the Stations catalog (memory only by default).
    ///   - artistAlbumsBlocked: true while Spotify's allowance for `artists/{id}/albums` is spent;
    ///     "New from your artists" then comes from the cache alone.
    ///   - artistAlbumsBlockedUntil: the same, with when the allowance comes back (the app's
    ///     source); the section then records that it waits for that time (`NewReleaseWait`).
    public init(spotify: any DiscoverySpotifyAPI,
                listenBrainz: any ListenBrainzDiscovering,
                genres: any GenreAlbumSearching,
                resolver: any AlbumResolving,
                library: @escaping @Sendable () async -> LibrarySnapshot,
                playLog: PlayLog?,
                outThisWeek: @escaping @Sendable () async throws -> [Album] = { [] },
                popularNew: @escaping @Sendable () async throws -> [ExternalAlbum] = { [] },
                limiter: RequestLimiter = RequestLimiter(),
                now: @escaping @Sendable () -> Date = { Date() },
                quotaBlockedUntil: @escaping @Sendable () -> Date? = { SpotifyQuota.persistent.blockedUntil(path: "/search") },
                artistAlbums: ArtistAlbumsCache? = nil,
                artistAlbumsBlocked: @escaping @Sendable () -> Bool = { false },
                artistAlbumsBlockedUntil: @escaping @Sendable () -> Date? = { nil },
                labels: (any LabelReleaseSearching)? = nil) {
        self.spotify = spotify
        self.listenBrainz = listenBrainz
        self.genres = genres
        self.labelFetcher = labels.map { LabelFetcher(source: $0, now: now) }
        self.lazy = LazyResolver(resolver: resolver, quotaBlockedUntil: quotaBlockedUntil, now: now)
        self.resolver = resolver
        self.library = library
        self.playLog = playLog
        self.outThisWeek = outThisWeek
        self.popularNew = popularNew
        self.limiter = limiter
        self.artistAlbums = artistAlbums ?? ArtistAlbumsCache(now: now)
        self.artistAlbumsBlocked = { artistAlbumsBlocked() || artistAlbumsBlockedUntil() != nil }
        self.artistAlbumsBlockedUntil = artistAlbumsBlockedUntil
        self.now = now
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
    /// newest first (full albums only). Every artist known to `ArtistAlbumsCache` is free; at most
    /// 10 missing or week-old artists are fetched per call, longest-waiting first, so the whole
    /// list is refreshed in turn over the days. While Spotify's allowance for that endpoint is
    /// spent nothing is fetched and the cache alone answers.
    public func newFromYourArtists(since: Date) async throws -> [Album] {
        try await newFromYourArtistsResult(since: since).albums
    }

    /// `newFromYourArtists`, with what the list still waits on when it couldn't be fetched in full
    /// (F76): the spent allowance while artists were due, a library not loaded yet, or failures
    /// that left it empty.
    func newFromYourArtistsResult(since: Date) async throws -> (albums: [Album], wait: NewReleaseWait?) {
        let lib = await library()
        var ids: [String] = []
        var seen = Set<String>()
        for id in lib.followedArtists.map(\.id) + lib.savedAlbums.compactMap(\.artists.first?.id)
        where seen.insert(id).inserted {
            ids.append(id)
        }
        let blocked = artistAlbumsBlocked
        let wanted = await artistAlbums.due(ids, limit: Self.maxArtistFetches)
        let blockedAtStart = blocked()
        let due = blockedAtStart ? [] : wanted
        let spotify = spotify, limiter = limiter
        let results: [FetchResult] = try await FanOut.map(due, limit: 4) { id in
            // Refused mid-refresh: the rest wait for tomorrow and count as nothing.
            if blocked() { return .skipped }
            do {
                return .found(try await limiter.run {
                    try await spotify.artistAlbums(id: id, groups: ArtistAlbumsCache.groups, offset: 0)
                })
            } catch {
                if isCancellation(error) { return .skipped }
                // The daily limit tripped by this fetch itself: a wait, not a failure (M5).
                if case SpotifyError.rateLimited(_, quotaExceeded: true) = error { return .skipped }
                return .failed
            }
        }
        // Cancelled pages come back as skipped; the list is incomplete and nothing is recorded.
        if Task.isCancelled { throw CancellationError() }
        var fetched: [String: [Album]] = [:], failed: [String] = [], skipped = false
        var unsettled: [(id: String, offset: Int)] = []
        for (id, r) in zip(due, results) {
            switch r {
            case .found(let page):
                fetched[id] = page.items
                if Self.mayHoldMoreNew(page, since: since) { unsettled.append((id, page.rows)) }
            case .failed: failed.append(id)
            case .skipped: skipped = true
            }
        }
        // A first page of only albums, all inside the window, doesn't settle what's new: read the
        // next page with the requests left under the cap (second review M9). Spotify lists an
        // artist's albums before its singles, newest first (assumed: not documented).
        var budget = Self.maxArtistFetches - due.count
        for (id, offset) in unsettled where budget > 0 && !blocked() {
            budget -= 1
            do {
                let more = try await limiter.run {
                    try await spotify.artistAlbums(id: id, groups: ArtistAlbumsCache.groups, offset: offset)
                }
                fetched[id, default: []] += more.items
            } catch {
                if isCancellation(error) { throw CancellationError() }
                if case SpotifyError.rateLimited(_, quotaExceeded: true) = error { skipped = true }
                // Otherwise the first page stands; the next refresh reads this artist again in a week.
            }
        }
        await artistAlbums.record(fetched: fetched, failed: failed)
        var pages: [[Album]] = []
        for id in ids { if let a = await artistAlbums.albums(id) { pages.append(a) } }
        // Every fetch failing with nothing on file is an outage, not "nothing new". Some failing
        // is not: those artists are tried again on a later refresh.
        if !failed.isEmpty, fetched.isEmpty, pages.isEmpty { throw DiscoveryError.network }
        let albums = Self.recent(pages, since: since, now: now())
        let wait: NewReleaseWait?
        if (blockedAtStart && !wanted.isEmpty) || (skipped && blocked()) {
            wait = .limit(until: artistAlbumsBlockedUntil())
        } else if !lib.isLoaded {
            wait = .library
        } else if !failed.isEmpty, albums.isEmpty {
            wait = .failed(attempts: 1)
        } else {
            wait = nil
        }
        return (albums, wait)
    }

    private static func recent(_ pages: [[Album]], since: Date, now: Date) -> [Album] {
        var albumIDs = Set<String>()
        let dated = pages.joined()
            .compactMap { a -> (Album, Date)? in
                guard SpotifyNewReleases.isAlbum(a), let d = DayDate.parse(a.releaseDate), d >= since, d <= now
                else { return nil }
                return (a, d)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
            .filter { albumIDs.insert($0.id).inserted }
        return NewReleaseFilter.clean(dated)
    }

    private enum FetchResult: Sendable { case found(Page<Album>), failed, skipped }

    /// A first page that may not hold everything new: full, with more to come, only albums (the
    /// singles that follow them weren't reached) and every one released inside the window.
    static func mayHoldMoreNew(_ page: Page<Album>, since: Date) -> Bool {
        guard page.next != nil, page.rows >= SpotifyAPI.artistAlbumsPageSize, !page.items.isEmpty else { return false }
        return page.items.allSatisfy { a in
            a.albumType != "single" && (DayDate.parse(a.releaseDate).map { $0 >= since } ?? false)
        }
    }

    // MARK: Trending

    /// `.you`: albums ranked by how many of your top tracks (about four weeks) they hold.
    /// `.everyone`: the first page of `trendingEveryone()`.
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
            return try await trendingEveryone().albums
        }
    }

    /// What everyone on ListenBrainz played this week: the top 48 release groups in chart order, the
    /// first 24 looked up on Spotify, the rest waiting in `pending` for `more(_:)`.
    public func trendingEveryone() async throws -> LazyAlbums {
        let groups = try await listenBrainz.sitewideTopReleaseGroups(range: .thisWeek, count: Self.trendingFetch, offset: 0)
        let list = LazyAlbums(pending: Self.externals(groups))
        return try await lazy.next(list, count: Self.trendingFirstPage, filter: nil)
    }

    // MARK: New releases

    /// "New from your artists", "Out this week" (Spotify `tag:new`), "Popular new albums" (Apple), each
    /// album in only its first section. A section that fails is left empty and listed in `failed`;
    /// if all fail, this throws.
    public func newReleaseSections() async throws -> NewReleaseSections {
        let since = now().addingTimeInterval(-Self.newFromArtistsWindow)
        var failed: Set<NewReleaseSections.Part> = []
        var firstError: Error?
        var mineWait: NewReleaseWait?
        let mineOutcome = await outcome {
            let r = try await newFromYourArtistsResult(since: since)
            mineWait = r.wait
            return r.albums
        }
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
        // Each release once across the sections, by artist and title too (F26).
        var sections = NewReleaseSections(fromYourArtists: mine, outThisWeek: weekOnly,
                                          popular: popular.filter { seen.insert($0.id).inserted }).cleaned()
        sections.failed = failed
        sections.fromYourArtistsWait = mineWait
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

    // MARK: Browse

    /// The fixed genre list; no network.
    public nonisolated func browseGenres() -> [String] { BrowseGenres.all }

    /// A genre's albums: MusicBrainz's 100 tagged release groups ranked by ListenBrainz play counts
    /// (MusicBrainz's order when that call fails), the top 60 kept, the first 20 looked up on Spotify.
    public func albums(forGenre genre: String) async throws -> LazyAlbums {
        var groups = try await genres.releaseGroups(tag: genre, limit: Self.genreFetch)
        let ids = groups.compactMap(\.mbid)
        if !ids.isEmpty {
            do {
                let plays = try await listenBrainz.releaseGroupPopularity(ids)
                groups = groups.enumerated()
                    .sorted { (plays[$0.element.mbid ?? ""] ?? 0, -$0.offset) > (plays[$1.element.mbid ?? ""] ?? 0, -$1.offset) }
                    .map(\.element)
            } catch {
                if isCancellation(error) { throw CancellationError() }
            }
        }
        let list = LazyAlbums(pending: Array(Self.externals(groups).prefix(Self.genreKeep)))
        return try await lazy.next(list, count: Self.genrePage, filter: nil)
    }

    /// The next 20 of a lazy list.
    /// A label's list first fetches an older span of years when fewer than 20 are waiting, unless
    /// Spotify's quota is spent (then nothing is asked of MusicBrainz either).
    public func more(_ list: LazyAlbums) async throws -> LazyAlbums {
        var list = list
        if list.cursor != nil, list.pending.count < Self.labelPage, let fetcher = labelFetcher {
            if let blocked = lazy.quotaBlocked() { throw blocked }
            list = try await fetcher.fill(list, target: Self.labelPage)
        }
        return try await lazy.next(list, count: Self.genrePage, filter: nil)
    }

    /// A label's albums from MusicBrainz, newest first: the first 20 looked up on Spotify, the rest
    /// waiting, with a cursor (big labels) so "More" walks back through the years. Empty without a
    /// label source. While Spotify's quota is spent it throws before asking MusicBrainz anything.
    public func albums(forLabel id: String) async throws -> LazyAlbums {
        guard let fetcher = labelFetcher else { return LazyAlbums() }
        if let blocked = lazy.quotaBlocked() { throw blocked }
        let list = try await fetcher.start(labelID: id, target: Self.labelPage)
        return try await lazy.next(list, count: Self.labelPage, filter: nil)
    }

    // MARK: Helpers

    /// Release groups as lookups, each artist and title once.
    private static func externals(_ groups: [LBReleaseGroup]) -> [ExternalAlbum] {
        var seen = Set<String>()
        return groups.compactMap { g in
            guard seen.insert(TitleNormalizer.normalize(g.artist) + "|" + TitleNormalizer.normalize(g.title)).inserted else { return nil }
            return ExternalAlbum(artist: g.artist, title: g.title, releaseDate: nil, upc: nil)
        }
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
