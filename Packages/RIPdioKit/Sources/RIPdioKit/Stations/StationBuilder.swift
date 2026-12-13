import Foundation

/// One playable song a station can queue, with the artist it counts under ("no artist twice in a row").
public struct StationTrack: Sendable, Hashable {
    public var uri: String
    public var artist: String
    public init(uri: String, artist: String) {
        self.uri = uri
        self.artist = artist
    }
}

public enum StationTrackResolution: Sendable, Equatable {
    case found(StationTrack), miss, failed
}

/// Artist and song names to Spotify songs. `SpotifyResolver` conforms.
public protocol StationTrackResolving: Sendable {
    func resolveStationTrack(artist: String, title: String) async -> StationTrackResolution
}

/// The two reads a station needs: artists like this one, and an artist's best-known songs by name.
/// `ListenBrainzStationSource` conforms. An empty answer is a normal answer ("nothing known"),
/// and the builder then falls back to the artist's own Spotify songs.
public protocol StationSimilarity: Sendable {
    func similarArtistNames(_ artist: String, limit: Int) async throws -> [String]
    func topTrackNames(_ artist: String, limit: Int) async throws -> [String]
}

/// An artist's songs straight from Spotify, for artists the similarity source knows no songs for.
public protocol StationCatalog: Sendable {
    func tracks(byArtist name: String) async throws -> [StationTrack]
}

/// What the station knows about the listener: artist names (followed, saved albums, saved songs)
/// and the saved songs themselves.
public struct StationLibrary: Sendable {
    public var artists: [String]
    public var tracks: [StationTrack]
    public init(artists: [String], tracks: [StationTrack]) {
        self.artists = artists
        self.tracks = tracks
    }
}

public enum StationError: Error, Equatable {
    /// Nothing playable could be found for this station.
    case empty
}

/// Builds station batches: "known" tracks mixed with "similar" tracks, in the proportion the
/// adventurousness slider sets. For an artist station (and AutoPlay) known is the seed artist plus
/// the similar artists the library holds, and similar is the seed's other similar artists: it never
/// leaves the seed's neighbourhood. For You FM known is the library's artists and similar is artists
/// like them that the library doesn't hold. Spotify removed its recommendation APIs, so this is all RIPdio's own.
///
/// When the similarity source knows nothing (no match for the artist, service down, no ListenBrainz
/// token for top songs) an artist's songs come from their own Spotify albums instead. If nothing
/// at all is similar, an artist station is that artist's albums plus library songs by them, You FM
/// is a shuffle of saved songs, and the slider has no effect.
public actor StationBuilder {
    /// Resolve attempts allowed per batch, as a multiple of the batch size.
    static let attemptsPerSlot = 2
    private static let topTrackLimit = 20
    private static let similarLimit = 30
    private static let youFMSampleArtists = 5
    /// Artists a batch may fetch Spotify catalogs for, when ListenBrainz knows no songs for them.
    static let catalogArtistsPerBatch = 2

    private let similarity: @Sendable () -> (any StationSimilarity)?
    private let resolver: any StationTrackResolving
    private let catalog: any StationCatalog
    private let library: @Sendable () async -> StationLibrary
    private let labels: (any LabelStationTracks)?
    private var rng: any RandomNumberGenerator & Sendable
    /// The artist of the last track handed out, so the next batch doesn't open with the same one.
    private var lastArtist: String?
    private var similarCache: [String: [String]] = [:]
    private var topCache: [String: [String]] = [:]
    private var catalogCache: [String: [StationTrack]] = [:]
    /// "artist|title" to the URI it resolved to, so a song already queued or played isn't looked up
    /// again just to be thrown away (that spent a third of a later batch's resolve budget).
    private var resolvedURIs: [String: String] = [:]

    public init(similarity: @escaping @Sendable () -> (any StationSimilarity)?,
                resolver: any StationTrackResolving,
                catalog: any StationCatalog,
                library: @escaping @Sendable () async -> StationLibrary,
                labels: (any LabelStationTracks)? = nil,
                rng: any RandomNumberGenerator & Sendable = SystemRandomNumberGenerator()) {
        self.similarity = similarity
        self.resolver = resolver
        self.catalog = catalog
        self.library = library
        self.labels = labels
        self.rng = rng
    }

    /// Track URIs for the station's next stretch, never including `exclude`. Throws
    /// `StationError.empty` when nothing at all could be found, and rethrows cancellation.
    public func nextBatch(for seed: StationSeed, size: Int = 10, exclude: Set<String>) async throws -> [String] {
        guard size > 0 else { return [] }
        try Task.checkCancellation()
        if case .label(let id, _) = seed.kind {
            // A label station is the label's own albums: no similarity, catalog or library involved.
            guard let labels else { throw StationError.empty }
            let picked = try await labels.tracks(labelID: id, size: size, exclude: exclude)
            try Task.checkCancellation()
            guard let last = picked.last else { throw StationError.empty }
            lastArtist = Self.key(last.artist)
            return picked.map(\.uri)
        }
        let lib = await library()
        try Task.checkCancellation()
        var picked: [StationTrack] = []
        if let sim = similarity() {
            picked = try await withSimilarity(sim, seed: seed, size: size, exclude: exclude, library: lib)
        }
        if picked.isEmpty {
            picked = try await fromCatalog(seed: seed, size: size, exclude: exclude, library: lib)
        }
        guard let last = picked.last else { throw StationError.empty }
        lastArtist = Self.key(last.artist)
        return picked.map(\.uri)
    }

    // MARK: Similarity path

    private func withSimilarity(_ fm: any StationSimilarity, seed: StationSeed, size: Int, exclude: Set<String>,
                            library lib: StationLibrary) async throws -> [StationTrack] {
        let seedName = seed.kind.seedArtist
        let seedKey = seedName.map(Self.key)
        let libKeys = Set(lib.artists.map(Self.key))
        let savedByArtist = Dictionary(grouping: lib.tracks) { Self.key($0.artist) }

        var knownNames: [String]
        var similarNames: [String] = []
        if let seedName {
            // An artist station stays in the seed's neighbourhood (Rdio's): the seed and its similar
            // artists only. "Known" is the seed plus the similar artists the library holds; the
            // listener's other favorites never join (that is You FM).
            let neighbours = Self.unique(try await similar(of: seedName, fm)).filter { Self.key($0) != seedKey }
            knownNames = neighbours.filter { libKeys.contains(Self.key($0)) }
            knownNames.shuffle(using: &rng)
            knownNames.insert(seedName, at: 0)
            similarNames = neighbours.filter { !libKeys.contains(Self.key($0)) }
        } else {
            knownNames = Self.unique(lib.artists)
            knownNames.shuffle(using: &rng)
            for name in Self.unique(lib.artists).shuffled(using: &rng).prefix(Self.youFMSampleArtists) {
                similarNames += try await similar(of: name, fm)
            }
            similarNames = Self.unique(similarNames).filter { !libKeys.contains(Self.key($0)) }
        }
        similarNames.shuffle(using: &rng)

        let p = min(max(seed.adventurousness, 0), 1)
        let similarCount = min(size, max(0, Int((Double(size) * p + Double.random(in: 0..<1, using: &rng)).rounded(.down))))
        var slots = Array(repeating: true, count: similarCount) + Array(repeating: false, count: size - similarCount)
        slots.shuffle(using: &rng)

        var run = Run(used: exclude, attempts: Self.attemptsPerSlot * size, previous: lastArtist,
                      seedKey: seedKey, saved: savedByArtist)
        var out: [StationTrack] = []
        // Each round plans up to four candidates, looks them up together (the resolver's shared
        // limiter keeps Spotify at four in flight), then accepts them in order, so the
        // adjacency rule holds on the results.
        while out.count < size, run.attempts > 0 {
            var planned: [Candidate] = []
            var plannedPrevious = run.previous
            for i in 0..<min(Self.parallelLookups, size - out.count) {
                run.previous = plannedPrevious
                guard let c = try await plan(wantSimilar: slots[out.count + i], known: knownNames,
                                             similar: similarNames, run: &run, fm: fm) else { break }
                planned.append(c)
                plannedPrevious = Self.key(c.artist)
            }
            run.previous = out.last.map { Self.key($0.artist) } ?? lastArtist
            guard !planned.isEmpty else { break }
            let outcomes = try await resolve(planned)
            for (c, outcome) in zip(planned, outcomes) {
                let track: StationTrack?
                switch (c.saved, outcome) {
                case (let saved?, _): track = saved
                case (nil, .found(let t)):
                    track = t
                    if let title = c.title { resolvedURIs[Self.songID(c.artist, title)] = t.uri }
                default: track = nil
                }
                guard let t = track, out.count < size else { continue }
                // An earlier candidate failing can leave this one next to the same artist.
                if !c.relaxed, Self.key(t.artist) == run.previous { continue }
                guard run.used.insert(t.uri).inserted || c.saved != nil else { continue }
                out.append(t)
                run.previous = Self.key(t.artist)
            }
        }
        return out
    }

    static let parallelLookups = 4

    /// One planned pick: a saved song (nothing to look up) or an (artist, title) to resolve.
    private struct Candidate {
        var artist: String
        var title: String?
        var saved: StationTrack?
        var relaxed: Bool
    }

    /// Per-batch bookkeeping.
    private struct Run {
        var used: Set<String>
        var attempts: Int
        var previous: String?
        var seedKey: String?
        var saved: [String: [StationTrack]]
        var catalogBudget = StationBuilder.catalogArtistsPerBatch
        var exhausted: Set<String> = []
        var tried: Set<String> = []
    }

    private func plan(wantSimilar: Bool, known: [String], similar: [String], run: inout Run,
                      fm: any StationSimilarity) async throws -> Candidate? {
        for relaxed in [false, true] {
            for isSimilar in [wantSimilar, !wantSimilar] {
                if var c = try await draw(from: isSimilar ? similar : known, favoring: isSimilar ? nil : run.seedKey,
                                          relaxed: relaxed, run: &run, fm: fm) {
                    c.relaxed = relaxed
                    return c
                }
            }
        }
        return nil
    }

    /// Looks the lookups up, up to four at once; outcomes keep the planned order.
    private func resolve(_ planned: [Candidate]) async throws -> [StationTrackResolution] {
        let resolver = self.resolver
        let outcomes = await withTaskGroup(of: (Int, StationTrackResolution).self) { group in
            for (i, c) in planned.enumerated() {
                guard let title = c.title else { continue }
                let artist = c.artist
                group.addTask { (i, await resolver.resolveStationTrack(artist: artist, title: title)) }
            }
            var all = [StationTrackResolution](repeating: .miss, count: planned.count)
            for await (i, r) in group { all[i] = r }
            return all
        }
        try Task.checkCancellation()
        return outcomes
    }

    /// One candidate from one of `pool`'s artists. Strict draws skip the artist just played; relaxed
    /// draws allow it when nothing else is left.
    private func draw(from pool: [String], favoring seedKey: String?, relaxed: Bool, run: inout Run,
                      fm: any StationSimilarity) async throws -> Candidate? {
        while run.attempts > 0 {
            let open = pool.filter { !run.exhausted.contains(Self.key($0)) && (relaxed || Self.key($0) != run.previous) }
            guard !open.isEmpty else { return nil }
            var artist: String?
            if let seedKey, Bool.random(using: &rng), let s = open.first(where: { Self.key($0) == seedKey }) {
                artist = s
            }
            guard let chosen = artist ?? open.randomElement(using: &rng) else { return nil }
            if let c = try await candidate(from: chosen, run: &run, fm: fm) { return c }
            run.exhausted.insert(Self.key(chosen))
        }
        return nil
    }

    private func candidate(from artist: String, run: inout Run, fm: any StationSimilarity) async throws -> Candidate? {
        let k = Self.key(artist)
        let mine = (run.saved[k] ?? []).filter { !run.used.contains($0.uri) }
        if let t = mine.randomElement(using: &rng) {
            run.used.insert(t.uri)
            return Candidate(artist: artist, title: nil, saved: t, relaxed: false)
        }
        let titles = try await topTracks(of: artist, fm)
        if titles.isEmpty {
            // Nothing known about this artist's songs (no ListenBrainz match or token): use their Spotify
            // albums. Fetching a catalog is costly, so a batch fetches at most a couple; artists already
            // fetched (this batch or earlier) are free, and the rest of the slots fill from them and the library.
            if catalogCache[k] == nil {
                guard run.catalogBudget > 0 else { return nil }
                run.catalogBudget -= 1
            }
            let theirs = try await catalogTracks(artist).filter { !run.used.contains($0.uri) }
            guard let t = theirs.randomElement(using: &rng) else { return nil }
            run.used.insert(t.uri)
            return Candidate(artist: artist, title: nil, saved: t, relaxed: false)
        }
        for title in titles {
            let id = Self.songID(artist, title)
            guard !run.tried.contains(id) else { continue }
            if let uri = resolvedURIs[id], run.used.contains(uri) { continue }
            guard run.attempts > 0 else { return nil }
            run.tried.insert(id)
            run.attempts -= 1
            return Candidate(artist: artist, title: title, saved: nil, relaxed: false)
        }
        return nil
    }

    private func similar(of artist: String, _ fm: any StationSimilarity) async throws -> [String] {
        let k = Self.key(artist)
        if let hit = similarCache[k] { return hit }
        do {
            let names = try await fm.similarArtistNames(artist, limit: Self.similarLimit)
            try Task.checkCancellation()
            similarCache[k] = names
            return names
        } catch {
            if isCancellation(error) { throw CancellationError() }
            return []
        }
    }

    /// Top songs by name, in a fresh random order each batch so a restarted station isn't a replay.
    private func topTracks(of artist: String, _ fm: any StationSimilarity) async throws -> [String] {
        let k = Self.key(artist)
        if topCache[k] == nil {
            do {
                topCache[k] = try await fm.topTrackNames(artist, limit: Self.topTrackLimit)
                try Task.checkCancellation()
            } catch {
                if isCancellation(error) { throw CancellationError() }
                return []
            }
        }
        return (topCache[k] ?? []).shuffled(using: &rng)
    }

    // MARK: Catalog path

    private func fromCatalog(seed: StationSeed, size: Int, exclude: Set<String>,
                               library lib: StationLibrary) async throws -> [StationTrack] {
        var pool: [StationTrack]
        if let name = seed.kind.seedArtist {
            let key = Self.key(name)
            pool = try await catalogTracks(name) + lib.tracks.filter { Self.key($0.artist) == key }
        } else {
            pool = lib.tracks
        }
        var seen = exclude
        pool = pool.filter { seen.insert($0.uri).inserted }
        pool.shuffle(using: &rng)
        var out: [StationTrack] = []
        var previous = lastArtist
        while out.count < size, !pool.isEmpty {
            let i = pool.firstIndex { Self.key($0.artist) != previous } ?? 0
            let t = pool.remove(at: i)
            out.append(t)
            previous = Self.key(t.artist)
        }
        return out
    }

    private func catalogTracks(_ name: String) async throws -> [StationTrack] {
        let k = Self.key(name)
        if let hit = catalogCache[k] { return hit }
        do {
            let tracks = try await catalog.tracks(byArtist: name)
            try Task.checkCancellation()
            catalogCache[k] = tracks
            return tracks
        } catch {
            if isCancellation(error) { throw CancellationError() }
            return []
        }
    }

    // MARK: Names

    private static func songID(_ artist: String, _ title: String) -> String { "\(key(artist))|\(key(title))" }

    private static func key(_ name: String) -> String { TitleNormalizer.normalize(name) }

    private static func unique(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { seen.insert(key($0)).inserted }
    }
}
