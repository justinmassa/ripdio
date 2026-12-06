import Foundation

/// The one Spotify call the resolver needs. `SpotifyAPI` conforms; tests use a fake.
public protocol SpotifySearching: Sendable {
    func search(_ q: String, types: [SearchType], offset: Int) async throws -> SearchResults
}
extension SpotifyAPI: SpotifySearching {}

/// Finds Spotify albums, tracks and artists for names that came from Last.fm or Apple.
/// Only an exact normalized artist (and title) match counts; near misses return nil.
/// Hits and misses are cached in memory and on disk for 7 days; failures are not cached.
public actor SpotifyResolver {
    static let ttl: TimeInterval = 7 * 86_400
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
    private var permits = SpotifyResolver.maxConcurrentSearches
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public static var defaultCacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RIPdio", isDirectory: true)
    }

    public init(search: SpotifySearching,
                cacheDirectory: URL = SpotifyResolver.defaultCacheDirectory,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.search = search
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
        let upc = upc.flatMap { $0.isEmpty ? nil : $0 }
        let key = "album|\(N.n(artist))|\(N.n(title))|\(upc ?? "")"
        if let hit = fresh(key) { return hit.album }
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
                return found
            }
            let q = #"album:"\#(Self.clean(title))" artist:"\#(Self.clean(artist))""#
            let r = try await limited { try await self.search.search(q, types: [.album], offset: 0) }
            let found = pick(r?.albums?.items ?? [], needTitle: true)
            store(key, Entry(album: found, storedAt: now()))
            return found
        } catch { return nil }
    }

    public func track(artist: String, title: String) async -> Track? {
        let key = "track|\(N.n(artist))|\(N.n(title))"
        if let hit = fresh(key) { return hit.track }
        let wantArtist = N.n(artist), wantTitle = N.n(title)
        do {
            let q = #"track:"\#(Self.clean(title))" artist:"\#(Self.clean(artist))""#
            let r = try await limited { try await self.search.search(q, types: [.track], offset: 0) }
            let found = r?.tracks?.items.first {
                N.n($0.name) == wantTitle && $0.artists.contains { N.n($0.name) == wantArtist }
            }
            store(key, Entry(track: found, storedAt: now()))
            return found
        } catch { return nil }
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
        let me = self
        return (try? await FanOut.map(list, limit: Self.maxConcurrentSearches) { item in
            await me.album(artist: item.artist, title: item.title, upc: item.upc)
        }) ?? Array(repeating: nil, count: list.count)
    }

    // MARK: Cache

    private func fresh(_ key: String) -> Entry? {
        guard let e = cache[key] else { return nil }
        guard now().timeIntervalSince(e.storedAt) < Self.ttl else { cache[key] = nil; return nil }
        return e
    }

    private func store(_ key: String, _ e: Entry) {
        cache[key] = e
        let live = cache.filter { now().timeIntervalSince($0.value.storedAt) < Self.ttl }
        cache = live
        guard let data = try? JSONEncoder().encode(live) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: Limiter

    /// Runs `op` while holding one of four permits, so concurrent callers queue.
    private func limited<T: Sendable>(_ op: @Sendable () async throws -> T) async throws -> T? {
        await acquire()
        defer { release() }
        return try await op()
    }

    private func acquire() async {
        if permits > 0 { permits -= 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { permits += 1 } else { waiters.removeFirst().resume() }
    }

    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\"", with: "").trimmingCharacters(in: .whitespaces)
    }
}

private typealias N = TitleNormalizer
extension TitleNormalizer { fileprivate static func n(_ s: String) -> String { normalize(s) } }
