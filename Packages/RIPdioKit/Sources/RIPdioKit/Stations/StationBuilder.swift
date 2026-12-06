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

/// Last.fm names to Spotify songs. `SpotifyResolver` conforms.
public protocol StationTrackResolving: Sendable {
    func resolveStationTrack(artist: String, title: String) async -> StationTrackResolution
}

/// The two Last.fm reads a station needs. `LastFM` conforms.
public protocol StationLastFM: Sendable {
    func similarArtistNames(_ artist: String, limit: Int) async throws -> [String]
    func topTrackNames(_ artist: String, limit: Int) async throws -> [String]
}

/// An artist's songs straight from Spotify, for stations built without Last.fm.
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

/// Builds station batches: "known" tracks (the seed artist and library artists) mixed with
/// "similar" tracks (Last.fm similar artists the library doesn't hold), in the proportion the
/// adventurousness slider sets. Spotify removed its recommendation APIs, so this is all RIPdio's own.
///
/// Without a Last.fm key an artist station is that artist's own Spotify albums plus library songs
/// by them, You FM is a shuffle of saved songs, and the slider has no effect.
public actor StationBuilder {
    /// Resolve attempts allowed per batch, as a multiple of the batch size.
    static let attemptsPerSlot = 3
    private static let topTrackLimit = 20
    private static let similarLimit = 30
    private static let youFMSampleArtists = 5

    private let lastFM: @Sendable () -> (any StationLastFM)?
    private let resolver: any StationTrackResolving
    private let catalog: any StationCatalog
    private let library: @Sendable () async -> StationLibrary
    private var rng: any RandomNumberGenerator & Sendable
    /// The artist of the last track handed out, so the next batch doesn't open with the same one.
    private var lastArtist: String?
    private var similarCache: [String: [String]] = [:]
    private var topCache: [String: [String]] = [:]
    private var catalogCache: [String: [StationTrack]] = [:]

    public init(lastFM: @escaping @Sendable () -> (any StationLastFM)?,
                resolver: any StationTrackResolving,
                catalog: any StationCatalog,
                library: @escaping @Sendable () async -> StationLibrary,
                rng: any RandomNumberGenerator & Sendable = SystemRandomNumberGenerator()) {
        self.lastFM = lastFM
        self.resolver = resolver
        self.catalog = catalog
        self.library = library
        self.rng = rng
    }

    /// Track URIs for the station's next stretch, never including `exclude`. Throws
    /// `StationError.empty` when nothing at all could be found, and rethrows cancellation.
    public func nextBatch(for seed: StationSeed, size: Int = 10, exclude: Set<String>) async throws -> [String] {
        guard size > 0 else { return [] }
        try Task.checkCancellation()
        let lib = await library()
        try Task.checkCancellation()
        var picked: [StationTrack] = []
        if let fm = lastFM() {
            picked = try await withLastFM(fm, seed: seed, size: size, exclude: exclude, library: lib)
        }
        if picked.isEmpty {
            picked = try await withoutLastFM(seed: seed, size: size, exclude: exclude, library: lib)
        }
        guard let last = picked.last else { throw StationError.empty }
        lastArtist = Self.key(last.artist)
        return picked.map(\.uri)
    }

    // MARK: Last.fm path

    private func withLastFM(_ fm: any StationLastFM, seed: StationSeed, size: Int, exclude: Set<String>,
                            library lib: StationLibrary) async throws -> [StationTrack] {
        let seedName = seed.kind.seedArtist
        let seedKey = seedName.map(Self.key)
        let libKeys = Set(lib.artists.map(Self.key))
        let savedByArtist = Dictionary(grouping: lib.tracks) { Self.key($0.artist) }

        var knownNames = Self.unique(lib.artists).filter { Self.key($0) != seedKey }
        knownNames.shuffle(using: &rng)
        if let seedName { knownNames.insert(seedName, at: 0) }

        var similarNames: [String] = []
        if let seedName {
            similarNames = try await similar(of: seedName, fm)
        } else {
            for name in Self.unique(lib.artists).shuffled(using: &rng).prefix(Self.youFMSampleArtists) {
                similarNames += try await similar(of: name, fm)
            }
        }
        similarNames = Self.unique(similarNames).filter { !libKeys.contains(Self.key($0)) && Self.key($0) != seedKey }
        similarNames.shuffle(using: &rng)

        let p = min(max(seed.adventurousness, 0), 1)
        let similarCount = min(size, max(0, Int((Double(size) * p + Double.random(in: 0..<1, using: &rng)).rounded(.down))))
        var slots = Array(repeating: true, count: similarCount) + Array(repeating: false, count: size - similarCount)
        slots.shuffle(using: &rng)

        var run = Run(used: exclude, attempts: Self.attemptsPerSlot * size, previous: lastArtist,
                      seedKey: seedKey, saved: savedByArtist)
        var out: [StationTrack] = []
        for wantSimilar in slots {
            guard run.attempts > 0 else { break }
            var got: StationTrack?
            search: for relaxed in [false, true] {
                for isSimilar in [wantSimilar, !wantSimilar] {
                    got = try await draw(from: isSimilar ? similarNames : knownNames, favoring: isSimilar ? nil : seedKey,
                                         relaxed: relaxed, run: &run, fm: fm)
                    if got != nil { break search }
                }
            }
            guard let t = got else { break }
            out.append(t)
            run.used.insert(t.uri)
            run.previous = Self.key(t.artist)
        }
        return out
    }

    /// Per-batch bookkeeping.
    private struct Run {
        var used: Set<String>
        var attempts: Int
        var previous: String?
        var seedKey: String?
        var saved: [String: [StationTrack]]
        var exhausted: Set<String> = []
        var tried: Set<String> = []
    }

    /// One track from one of `pool`'s artists. Strict draws skip the artist just played; relaxed
    /// draws allow it when nothing else is left.
    private func draw(from pool: [String], favoring seedKey: String?, relaxed: Bool, run: inout Run,
                      fm: any StationLastFM) async throws -> StationTrack? {
        while run.attempts > 0 {
            let open = pool.filter { !run.exhausted.contains(Self.key($0)) && (relaxed || Self.key($0) != run.previous) }
            guard !open.isEmpty else { return nil }
            var artist: String?
            if let seedKey, Bool.random(using: &rng), let s = open.first(where: { Self.key($0) == seedKey }) {
                artist = s
            }
            guard let chosen = artist ?? open.randomElement(using: &rng) else { return nil }
            if let t = try await take(from: chosen, run: &run, fm: fm) { return t }
            run.exhausted.insert(Self.key(chosen))
        }
        return nil
    }

    private func take(from artist: String, run: inout Run, fm: any StationLastFM) async throws -> StationTrack? {
        let k = Self.key(artist)
        let mine = (run.saved[k] ?? []).filter { !run.used.contains($0.uri) }
        if let t = mine.randomElement(using: &rng) { return t }
        for title in try await topTracks(of: artist, fm) {
            let id = "\(k)|\(Self.key(title))"
            guard !run.tried.contains(id) else { continue }
            guard run.attempts > 0 else { return nil }
            run.tried.insert(id)
            run.attempts -= 1
            let outcome = await resolver.resolveStationTrack(artist: artist, title: title)
            try Task.checkCancellation()
            if case .found(let t) = outcome, !run.used.contains(t.uri) { return t }
        }
        return nil
    }

    private func similar(of artist: String, _ fm: any StationLastFM) async throws -> [String] {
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
    private func topTracks(of artist: String, _ fm: any StationLastFM) async throws -> [String] {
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

    // MARK: Without Last.fm

    private func withoutLastFM(seed: StationSeed, size: Int, exclude: Set<String>,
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

    private static func key(_ name: String) -> String { TitleNormalizer.normalize(name) }

    private static func unique(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { seen.insert(key($0)).inserted }
    }
}
