import Foundation

public enum DiscoveryError: Error, Equatable, Sendable {
    public enum Service: String, Equatable, Sendable { case musicBrainz, listenBrainz }
    case network
    /// The service answered but is overloaded or failing (HTTP 503, other 5xx, 429), after the one
    /// retry. The internet connection is fine, so this never reads as "check your connection".
    case serviceBusy(Service)
    /// No ListenBrainz username (or token, for the calls that need one) is set up.
    case listenBrainzMissing
    /// ListenBrainz has no user with that name.
    case listenBrainzUnknownUser
    /// ListenBrainz hasn't finished computing this for the account yet (HTTP 204).
    case listenBrainzNotReady
    /// The AI assistant failed; the reason is carried along.
    case ai(RAIdioError)
    /// The AI assistant's terms haven't been accepted.
    case aiNotAccepted
    /// Some items couldn't be checked on Spotify (rate limit, network); these are the ones that
    /// could. Show them, but don't cache them.
    case partial([Album])
    /// Like `partial`, for a lazily resolved list: the albums found so far plus the picks still
    /// waiting (the ones that failed stay at the front).
    case partialLazy(LazyAlbums)
}

/// Trending's toggle: your own heavy rotation, or ListenBrainz's charts.
public enum TrendingScope: String, Codable, CaseIterable, Sendable {
    case you, everyone
}

/// The Spotify reads discovery needs. `SpotifyAPI` conforms; tests and the preview use fakes.
public protocol DiscoverySpotifyAPI: Sendable {
    func topTracks(range: TimeRange) async throws -> [Track]
    func topArtists(range: TimeRange) async throws -> [Artist]
    func recentlyPlayed(limit: Int) async throws -> [PlayHistory]
    func artistAlbums(id: String, groups: [AlbumGroup], offset: Int) async throws -> Page<Album>
}
extension SpotifyAPI: DiscoverySpotifyAPI {}

/// The ListenBrainz reads discovery needs. `ListenBrainz` conforms; tests use fakes.
public protocol ListenBrainzDiscovering: Sendable {
    func sitewideTopReleaseGroups(range: LBRange, count: Int, offset: Int) async throws -> [LBReleaseGroup]
    func sitewideTopArtists(range: LBRange, count: Int) async throws -> [LBArtist]
    func releaseGroupPopularity(_ mbids: [String]) async throws -> [String: Int]
}
extension ListenBrainz: ListenBrainzDiscovering {}

/// Albums tagged with a genre (MusicBrainz). `MusicBrainzLookup` conforms.
public protocol GenreAlbumSearching: Sendable {
    func releaseGroups(tag: String, limit: Int) async throws -> [LBReleaseGroup]
}
extension MusicBrainzLookup: GenreAlbumSearching {}

/// How listened-to each artist is across ListenBrainz: normalized name to rank (1 is the most).
public protocol ArtistRanking: Sendable {
    func artistRanks() async throws -> [String: Int]
}

/// One outside album looked up on Spotify. `failed` (rate limit, network) is not the same as
/// `miss` (Spotify has no such album): a list with failures must not be cached.
public enum AlbumResolution: Sendable, Equatable {
    case found(Album), miss, failed

    public var album: Album? { if case .found(let a) = self { a } else { nil } }
}

/// Finds Spotify albums for outside names; results keep input order.
public protocol AlbumResolving: Sendable {
    /// - Parameter missTTL: how long a miss is remembered; nil uses the resolver's default.
    func resolve(_ list: [ExternalAlbum], missTTL: TimeInterval?) async -> [AlbumResolution]
}
extension SpotifyResolver: AlbumResolving {}

extension [AlbumResolution] {
    /// The found albums, or `DiscoveryError.partial` with them when any lookup failed.
    func foundOrPartial() throws -> [Album] {
        let found = compactMap(\.album)
        if contains(.failed) { throw DiscoveryError.partial(found) }
        return found
    }
}

/// What the user already has, read from `LibraryStore` once it has loaded.
public struct LibrarySnapshot: Sendable {
    public var savedAlbums: [Album]
    public var followedArtists: [Artist]
    public var playlists: [Playlist]
    /// False while the library hasn't loaded (empty because nothing is known yet, not because
    /// nothing is saved): "New from your artists" then waits for it instead of being empty.
    public var isLoaded: Bool

    public init(savedAlbums: [Album] = [], followedArtists: [Artist] = [], playlists: [Playlist] = [],
                isLoaded: Bool = true) {
        self.savedAlbums = savedAlbums; self.followedArtists = followedArtists; self.playlists = playlists
        self.isLoaded = isLoaded
    }
}

/// New Releases, in the order the page shows them.
public struct NewReleaseSections: Codable, Sendable, Equatable {
    public enum Part: String, Sendable, Hashable { case fromYourArtists, outThisWeek, popular }

    public var fromYourArtists: [Album]
    public var outThisWeek: [Album]
    public var popular: [Album]
    /// Sections whose source failed this time (left empty). Not stored: a result with failures
    /// is never cached.
    public var failed: Set<Part> = []
    /// "New from your artists" couldn't be fetched in full and is fetched again once this is over
    /// (F76). Stored, so a relaunch knows the section isn't the day's answer.
    public var fromYourArtistsWait: NewReleaseWait?

    private enum CodingKeys: String, CodingKey { case fromYourArtists, outThisWeek, popular, fromYourArtistsWait }

    public init(fromYourArtists: [Album] = [], outThisWeek: [Album] = [], popular: [Album] = []) {
        self.fromYourArtists = fromYourArtists; self.outThisWeek = outThisWeek; self.popular = popular
    }

    public var isEmpty: Bool { fromYourArtists.isEmpty && outThisWeek.isEmpty && popular.isEmpty }

    /// This result with each failed section taken from `previous`, so a source that is down
    /// doesn't wipe what was on screen.
    /// A failed section that still found something keeps it when there was nothing before.
    public func keepingFailed(from previous: NewReleaseSections) -> NewReleaseSections {
        func pick(_ part: Part, _ new: [Album], _ old: [Album]) -> [Album] {
            failed.contains(part) && !old.isEmpty ? old : new
        }
        // A waiting section that came out empty keeps what was on screen too.
        let mineWaits = fromYourArtistsWait != nil && fromYourArtists.isEmpty && !previous.fromYourArtists.isEmpty
        var out = self
        out.fromYourArtists = mineWaits ? previous.fromYourArtists
            : pick(.fromYourArtists, fromYourArtists, previous.fromYourArtists)
        out.outThisWeek = pick(.outThisWeek, outThisWeek, previous.outThisWeek)
        out.popular = pick(.popular, popular, previous.popular)
        return out
    }

    /// All three, each album once (its first section wins).
    public var all: [Album] {
        var seen = Set<String>()
        return (fromYourArtists + outThisWeek + popular).filter { seen.insert($0.id).inserted }
    }
}

/// Per-section discovery results on disk (`~/Library/Caches/RIPdio/discovery/<key>.json`), so a
/// screen paints its last results at once and refreshes when they are older than its TTL.
/// Empty results are never stored: an empty list usually means a failure or a library still loading.
public struct DiscoveryCache: Sendable {
    public let directory: URL
    private let now: @Sendable () -> Date

    public init(directory: URL = SpotifyResolver.defaultCacheDirectory.appendingPathComponent("discovery"),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.now = now
    }

    private struct Box<T: Codable>: Codable { let storedAt: Date; let value: T }

    /// The stored value and its age in seconds.
    public func load<T: Codable>(_ type: T.Type, key: String) -> (value: T, age: TimeInterval)? {
        guard let data = try? Data(contentsOf: url(key)),
              let box = try? JSONDecoder().decode(Box<T>.self, from: data) else { return nil }
        return (box.value, now().timeIntervalSince(box.storedAt))
    }

    public func store<T: Codable & Collection>(_ value: T, key: String) {
        guard !value.isEmpty else { return }
        write(value, key: key)
    }

    public func store(_ value: LazyAlbums, key: String) {
        guard !value.isEmpty else { return }
        write(value, key: key)
    }

    public func store(_ value: NewReleaseSections, key: String) {
        guard !value.isEmpty else { return }
        write(value, key: key)
    }

    /// Saves a longer list ("More") under the date the list was first stored, so its TTL still
    /// counts from the original fetch. With nothing stored yet, it is stored as new.
    public func replace(_ value: LazyAlbums, key: String) {
        guard !value.isEmpty else { return }
        let storedAt = (try? Data(contentsOf: url(key)))
            .flatMap { try? JSONDecoder().decode(Stamp.self, from: $0) }?.storedAt
        write(value, key: key, storedAt: storedAt ?? now())
    }

    private struct Stamp: Codable { let storedAt: Date }

    /// Where a key's file lives. The Recommendations feed is stored here by its own actor, under
    /// `Key.recommendationsFeed`, so sign-out's `removeAccountData` deletes it.
    public func fileURL(_ key: String) -> URL { url(key) }

    /// The cache key of each discovery section. `DiscoveryModel` stores under these, so
    /// `accountKeys` always names the files it writes.
    public enum Key {
        public static let keepListening = "keep-listening"
        public static let recommendations = "recommendations"
        /// `RecommendationFeed`'s batch and history (the AI's past picks): account data.
        public static let recommendationsFeed = "recommendations-feed"
        public static let newReleases = "new-releases"
        public static let tags = "tags"
        public static func trending(_ scope: TrendingScope) -> String { "trending-\(scope.rawValue)" }
        public static func tag(_ tag: String) -> String { "tag-\(tag)" }
        /// A Browse genre page (MusicBrainz genre, ranked by ListenBrainz plays).
        public static func genre(_ genre: String) -> String { "genre-\(genre)" }
        /// A record label's page (its first albums and where "More" resumes).
        public static func label(_ id: String) -> String { "label-\(id)" }
    }

    /// Sections built from the signed-in account (recently played, top tracks and artists,
    /// followed artists, the Recommendations feed). Trending Everyone, Browse and genre pages hold
    /// no account data.
    public static let accountKeys = [Key.keepListening, Key.trending(.you), Key.recommendations,
                                     Key.recommendationsFeed, Key.newReleases]

    /// Deletes the account's sections (sign-out), so the next account never sees them.
    public func removeAccountData() {
        for key in Self.accountKeys { try? FileManager.default.removeItem(at: url(key)) }
    }

    private func write<T: Codable>(_ value: T, key: String, storedAt: Date? = nil) {
        guard let data = try? JSONEncoder().encode(Box(storedAt: storedAt ?? now(), value: value)) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url(key), options: .atomic)
    }

    private func url(_ key: String) -> URL {
        let safe = key.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return directory.appendingPathComponent(String(safe) + ".json")
    }
}

/// "YYYY-MM-DD" in UTC; year- or month-only dates (Spotify's coarse precisions) are nil.
enum DayDate {
    static func parse(_ s: String) -> Date? {
        let p = s.split(separator: "-")
        guard p.count == 3, let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]) else { return nil }
        return calendar.date(from: DateComponents(year: y, month: m, day: d))
    }

    static func format(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }()
}
