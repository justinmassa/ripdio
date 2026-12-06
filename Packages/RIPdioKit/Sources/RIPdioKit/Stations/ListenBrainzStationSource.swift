import Foundation

/// Station reads from ListenBrainz: artists like a seed (the public labs similar-artists service)
/// and an artist's most-listened songs. Names go to MusicBrainz IDs through `MusicBrainzLookup`
/// (cached there), and every answer is cached on disk for 7 days in `lb-cache/`.
///
/// Anything it can't answer comes back as an empty list rather than an error, so the station
/// falls back to the artist's own Spotify songs: an artist MusicBrainz doesn't know, labs being
/// down, or no ListenBrainz token (top songs need one; similar artists don't).
public actor ListenBrainzStationSource: StationSimilarity {
    static let ttl: TimeInterval = 7 * 86400
    /// Always ask labs for this many and cut to the caller's limit, so a cached list serves any limit.
    private static let fetchLimit = 50

    private struct Entry: Codable { var names: [String]; var storedAt: Date }

    private let listenBrainz: ListenBrainz
    private let artists: MusicBrainzLookup
    private let directory: URL
    private let now: @Sendable () -> Date
    private var similar: [String: Entry]
    private var top: [String: Entry]
    /// Set once ListenBrainz refuses top songs for lack of a token. Memory only, never saved: adding a token fixes it.
    private var topRefused = false

    public init(listenBrainz: ListenBrainz, artists: MusicBrainzLookup,
                cacheDirectory: URL = SpotifyResolver.defaultCacheDirectory.appendingPathComponent("lb-cache", isDirectory: true),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.listenBrainz = listenBrainz
        self.artists = artists
        self.directory = cacheDirectory
        self.now = now
        similar = Self.load(cacheDirectory.appendingPathComponent("similar.json"))
        top = Self.load(cacheDirectory.appendingPathComponent("top.json"))
    }

    public func similarArtistNames(_ artist: String, limit: Int) async throws -> [String] {
        guard limit > 0, let mbid = try await mbid(of: artist) else { return [] }
        if let hit = fresh(similar[mbid]) { return Array(hit.prefix(limit)) }
        do {
            let found = try await listenBrainz.similarArtists(artistMBID: mbid, limit: Self.fetchLimit)
            try Task.checkCancellation()
            await artists.remember(found.compactMap { a in a.mbid.map { (a.name, $0) } })
            let names = found.map(\.name)
            similar[mbid] = Entry(names: names, storedAt: now())
            save(similar, "similar.json")
            return Array(names.prefix(limit))
        } catch {
            if isCancellation(error) || Task.isCancelled { throw CancellationError() }
            return []   // labs down: nothing cached, the next batch tries again
        }
    }

    public func topTrackNames(_ artist: String, limit: Int) async throws -> [String] {
        // Top songs need a token. Without one, don't spend a throttled request per artist to be refused.
        guard limit > 0, listenBrainz.hasToken, !topRefused, let mbid = try await mbid(of: artist) else { return [] }
        if let hit = fresh(top[mbid]) { return Array(hit.prefix(limit)) }
        do {
            let recordings = try await listenBrainz.topRecordings(artistMBID: mbid)
            try Task.checkCancellation()
            var seen = Set<String>()
            let names = recordings.map(\.title).filter { seen.insert(TitleNormalizer.normalize($0)).inserted }
            top[mbid] = Entry(names: names, storedAt: now())
            save(top, "top.json")
            return Array(names.prefix(limit))
        } catch {
            if isCancellation(error) || Task.isCancelled { throw CancellationError() }
            if case DiscoveryError.listenBrainzMissing = error { topRefused = true }
            return []   // no token (401), not ready, or down: the builder uses the artist's Spotify songs
        }
    }

    // MARK: - Private

    private func mbid(of artist: String) async throws -> String? {
        do {
            let id = try await artists.artistMBID(artist)
            try Task.checkCancellation()
            return id?.lowercased()
        } catch {
            if isCancellation(error) || Task.isCancelled { throw CancellationError() }
            return nil
        }
    }

    private func fresh(_ e: Entry?) -> [String]? {
        guard let e, now().timeIntervalSince(e.storedAt) <= Self.ttl else { return nil }
        return e.names
    }

    private static func load(_ url: URL) -> [String: Entry] {
        guard let data = try? Data(contentsOf: url),
              let loaded = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return loaded
    }

    private func save(_ cache: [String: Entry], _ file: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(cache) {
            try? data.write(to: directory.appendingPathComponent(file), options: .atomic)
        }
    }
}
