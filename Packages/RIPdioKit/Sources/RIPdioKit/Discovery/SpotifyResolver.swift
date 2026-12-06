import Foundation

/// The one Spotify call the resolver needs. `SpotifyAPI` conforms; tests use a fake.
/// One song looked up by artist and title. `failed` is not `miss`: only misses are remembered.
public enum TrackResolution: Sendable, Equatable {
    case found(Track), miss, failed

    public var track: Track? { if case .found(let t) = self { t } else { nil } }
}

public protocol SpotifySearching: Sendable {
    func search(_ q: String, types: [SearchType], offset: Int) async throws -> SearchResults
}
extension SpotifyAPI: SpotifySearching {}

/// Finds Spotify albums, tracks and artists for names that came from ListenBrainz or Apple.
/// Only an exact normalized artist (and title) match counts; near misses return nil.
/// Hits are cached in memory and on disk for 30 days and misses for 7 (new releases reach
/// Spotify a few days late); failures are not cached. Every lookup spent is a request against
/// Spotify's daily quota, so a long hit life matters.
public actor SpotifyResolver {
    static let hitTTL: TimeInterval = 30 * 86_400
    static let missTTL: TimeInterval = 7 * 86_400
    static let maxConcurrentSearches = 4

    private struct Entry: Codable {
        var album: Album?
        var track: Track?
        var artist: ArtistRef?
        var storedAt: Date
    }

    private let search: SpotifySearching
    private let fileURL: URL
    private let now: @Sendable () -> Date
    private var cache: [String: Entry]
    private let limiter: RequestLimiter

    public static var defaultCacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RIPdio", isDirectory: true)
    }

    /// - Parameter limiter: shared with every other Spotify caller in discovery (at most four in flight).
    public init(search: SpotifySearching,
                cacheDirectory: URL = SpotifyResolver.defaultCacheDirectory,
                limiter: RequestLimiter = RequestLimiter(permits: 4),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.search = search
        self.limiter = limiter
        self.fileURL = cacheDirectory.appendingPathComponent("resolver.json")
        self.now = now
        if let data = try? Data(contentsOf: fileURL),
           let loaded = try? SpotifyAPI.decoder.decode([String: Entry].self, from: data) {
            cache = loaded
        } else {
            cache = [:]
        }
    }

    // MARK: Public

    public func album(artist: String, title: String, upc: String?) async -> Album? {
        await resolveAlbum(artist: artist, title: title, upc: upc, missTTL: nil).album
    }

    /// Found, a genuine miss (cached for `missTTL`, at most 7 days), or failed (not cached).
    public func resolveAlbum(artist: String, title: String, upc: String?, missTTL: TimeInterval?) async -> AlbumResolution {
        let upc = upc.flatMap { $0.isEmpty ? nil : $0 }
        let key = "album|\(N.n(artist))|\(N.n(title))|\(upc ?? "")"
        if let hit = fresh(key, missTTL: missTTL) { return hit.album.map { .found($0) } ?? .miss }
        let wantArtist = N.n(artist), wantTitle = N.n(title)

        func pick(_ list: [Album], needTitle: Bool) -> Album? {
            let byArtist = list.filter { a in a.artists.contains { N.n($0.name) == wantArtist } }
            let titled = needTitle ? byArtist.filter { N.n($0.name) == wantTitle } : byArtist
            if let upc, let exact = titled.first(where: { $0.upc == upc }) { return exact }
            return titled.first
        }

        do {
            if let upc,
               let r = try await limited({ try await self.search.search("upc:\(upc)", types: [.album], offset: 0) }),
               let found = pick(r.albums?.items ?? [], needTitle: false) {
                store(key, Entry(album: found, storedAt: now()))
                return .found(found)
            }
            let q = #"album:"\#(Self.clean(title))" artist:"\#(Self.clean(artist))""#
            let r = try await limited { try await self.search.search(q, types: [.album], offset: 0) }
            let found = pick(r?.albums?.items ?? [], needTitle: true)
            store(key, Entry(album: found, storedAt: now()))
            return found.map { .found($0) } ?? .miss
        } catch { return .failed }
    }

    public func track(artist: String, title: String) async -> Track? {
        await resolveTrack(artist: artist, title: title).track
    }

    /// Found, a genuine miss (cached for 7 days, hits 30), or failed (rate limit, network; never cached).
    public func resolveTrack(artist: String, title: String) async -> TrackResolution {
        let key = "track|\(N.n(artist))|\(N.n(title))"
        if let hit = fresh(key) { return hit.track.map { .found($0) } ?? .miss }
        let wantArtist = N.n(artist), wantTitle = N.n(title)
        do {
            let q = #"track:"\#(Self.clean(title))" artist:"\#(Self.clean(artist))""#
            let r = try await limited { try await self.search.search(q, types: [.track], offset: 0) }
            let found = r?.tracks?.items.first {
                N.n($0.name) == wantTitle && $0.artists.contains { N.n($0.name) == wantArtist }
            }
            store(key, Entry(track: found, storedAt: now()))
            return found.map { .found($0) } ?? .miss
        } catch { return .failed }
    }

    public func artist(_ name: String) async -> ArtistRef? {
        let key = "artist|\(N.n(name))"
        if let hit = fresh(key) { return hit.artist }
        let want = N.n(name)
        do {
            let q = #"artist:"\#(Self.clean(name))""#
            let r = try await limited { try await self.search.search(q, types: [.artist], offset: 0) }
            let found = r?.artists?.items.first { N.n($0.name) == want }
                .map { ArtistRef(id: $0.id, name: $0.name, uri: $0.uri) }
            store(key, Entry(artist: found, storedAt: now()))
            return found
        } catch { return nil }
    }

    /// Resolves many albums with at most four searches in flight; results keep input order.
    public func albums(_ list: [ExternalAlbum]) async -> [Album?] {
        await resolve(list, missTTL: nil).map(\.album)
    }

    public func resolve(_ list: [ExternalAlbum], missTTL: TimeInterval?) async -> [AlbumResolution] {
        let me = self
        return (try? await FanOut.map(list, limit: Self.maxConcurrentSearches) { item in
            await me.resolveAlbum(artist: item.artist, title: item.title, upc: item.upc, missTTL: missTTL)
        }) ?? Array(repeating: .failed, count: list.count)
    }

    // MARK: Cache

    /// A cached entry still in date. Misses can be given a shorter life (new releases reach
    /// Spotify a few days late).
    private func fresh(_ key: String, missTTL: TimeInterval? = nil) -> Entry? {
        guard let e = cache[key] else { return nil }
        let isMiss = e.album == nil && e.track == nil && e.artist == nil
        let ttl = isMiss ? min(missTTL ?? Self.missTTL, Self.missTTL) : Self.hitTTL
        guard now().timeIntervalSince(e.storedAt) < ttl else {
            if now().timeIntervalSince(e.storedAt) >= (isMiss ? Self.missTTL : Self.hitTTL) { cache[key] = nil }
            return nil
        }
        return e
    }

    private func store(_ key: String, _ e: Entry) {
        cache[key] = e
        let live = cache.filter { _, e in
            let isMiss = e.album == nil && e.track == nil && e.artist == nil
            return now().timeIntervalSince(e.storedAt) < (isMiss ? Self.missTTL : Self.hitTTL)
        }
        cache = live
        guard let data = try? JSONEncoder().encode(live) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: Limiter

    /// Runs `op` while holding one of the shared limiter's permits, so concurrent callers queue.
    private func limited<T: Sendable>(_ op: @Sendable () async throws -> T) async throws -> T? {
        try await limiter.run(op)
    }

    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\"", with: "").trimmingCharacters(in: .whitespaces)
    }
}

private typealias N = TitleNormalizer
extension TitleNormalizer { fileprivate static func n(_ s: String) -> String { normalize(s) } }
