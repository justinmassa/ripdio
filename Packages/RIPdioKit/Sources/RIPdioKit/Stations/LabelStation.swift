import Foundation

/// Songs from a record label's albums, for a label station. `LabelStation` conforms; the builder
/// holds this so tests and the app can swap the source.
public protocol LabelStationTracks: Sendable {
    /// A batch of songs from the label, never including `exclude`. An empty answer means nothing
    /// playable was found; a thrown error is why the label's album list could not be read.
    func tracks(labelID: String, size: Int, exclude: Set<String>) async throws -> [StationTrack]
}

/// Builds label station batches the way Rdio did: a few of the label's albums, a couple of songs
/// from each, mixed together, and a different handful of albums next time.
///
/// The label's album list comes from `pool` (the app passes `LabelFetcher.pool`), so this never
/// talks to MusicBrainz. Each album is found on Spotify through the shared resolver and its first
/// page of songs is read through the shared limiter. Everything is remembered in memory for the
/// session: the pool and each album's songs are fetched once, and albums already used come last.
public actor LabelStation: LabelStationTracks {
    public static let poolSize = 40
    public static let albumsPerBatch = 5
    public static let songsPerAlbum = 2

    private let pool: @Sendable (String) async throws -> [ExternalAlbum]
    private let resolver: any AlbumResolving
    private let spotify: any StationSpotify
    private let limiter: RequestLimiter
    private var rng: any RandomNumberGenerator & Sendable

    private var pools: [String: [ExternalAlbum]] = [:]
    /// Per label, the albums that already gave songs this session.
    private var used: [String: Set<ExternalAlbum>] = [:]
    /// Spotify album ID to its first page of songs. Only successful reads are kept.
    private var trackCache: [String: [Track]] = [:]

    public init(pool: @escaping @Sendable (String) async throws -> [ExternalAlbum],
                resolver: any AlbumResolving,
                spotify: any StationSpotify,
                limiter: RequestLimiter,
                rng: any RandomNumberGenerator & Sendable = SystemRandomNumberGenerator()) {
        self.pool = pool
        self.resolver = resolver
        self.spotify = spotify
        self.limiter = limiter
        self.rng = rng
    }

    public func tracks(labelID: String, size: Int, exclude: Set<String>) async throws -> [StationTrack] {
        guard size > 0 else { return [] }
        try Task.checkCancellation()
        let albums = try await albums(for: labelID)
        guard !albums.isEmpty else { return [] }

        // Albums not used yet come first; once all have been used, start over in a fresh shuffle.
        var usedHere = used[labelID] ?? []
        if usedHere.count >= albums.count { usedHere = [] }
        var fresh = albums.filter { !usedHere.contains($0) }
        var old = albums.filter { usedHere.contains($0) }
        fresh.shuffle(using: &rng)
        old.shuffle(using: &rng)
        var candidates = fresh + old

        var picks: [(album: ExternalAlbum, songs: [StationTrack])] = []
        while picks.count < Self.albumsPerBatch, !candidates.isEmpty {
            let chunk = Array(candidates.prefix(Self.albumsPerBatch))
            candidates.removeFirst(chunk.count)
            let resolutions = await resolver.resolve(chunk, missTTL: nil)
            try Task.checkCancellation()
            var found: [(ExternalAlbum, Album)] = []
            for (external, resolution) in zip(chunk, resolutions) {
                if let album = resolution.album { found.append((external, album)) }
            }
            let pages = try await firstPages(of: found.map(\.1))
            for ((external, album), page) in zip(found, pages) {
                guard picks.count < Self.albumsPerBatch, let page else { continue }
                var eligible = page.filter { $0.isPlayable != false && !$0.uri.hasPrefix("spotify:local:") && !exclude.contains($0.uri) }
                guard !eligible.isEmpty else { continue }
                eligible.shuffle(using: &rng)
                let songs = eligible.prefix(Self.songsPerAlbum).map {
                    StationTrack(uri: $0.uri, artist: $0.artists.first?.name ?? album.artists.first?.name ?? external.artist)
                }
                picks.append((external, songs))
            }
        }
        for p in picks { usedHere.insert(p.album) }
        used[labelID] = usedHere

        // Interleave: every album's first song, then every album's second.
        var out: [StationTrack] = []
        for round in 0..<Self.songsPerAlbum {
            for p in picks where round < p.songs.count { out.append(p.songs[round]) }
        }
        return Array(out.prefix(size))
    }

    private func albums(for labelID: String) async throws -> [ExternalAlbum] {
        if let hit = pools[labelID] { return hit }
        let fetched = try await pool(labelID)
        try Task.checkCancellation()
        var seen = Set<ExternalAlbum>()
        let unique = fetched.filter { seen.insert($0).inserted }
        pools[labelID] = unique
        return unique
    }

    /// Each album's first page of songs, in order; nil where the read failed (that album is skipped).
    /// Cached albums cost nothing. Cancellation is rethrown.
    private func firstPages(of albums: [Album]) async throws -> [[Track]?] {
        var result: [[Track]?] = albums.map { trackCache[$0.id] }
        let spotify = self.spotify, limiter = self.limiter
        let fetched = try await withThrowingTaskGroup(of: (Int, [Track]?).self) { group in
            for (i, album) in albums.enumerated() where result[i] == nil {
                let id = album.id
                group.addTask {
                    do {
                        return (i, try await limiter.run { try await spotify.albumTracks(id: id, offset: 0) }.items)
                    } catch {
                        if isCancellation(error) { throw CancellationError() }
                        return (i, nil)
                    }
                }
            }
            var all: [(Int, [Track]?)] = []
            for try await r in group { all.append(r) }
            return all
        }
        for (i, tracks) in fetched {
            result[i] = tracks
            if let tracks { trackCache[albums[i].id] = tracks }
        }
        return result
    }
}
