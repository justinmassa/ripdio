import Foundation
import Testing
@testable import RIPdioKit

// MARK: - Fakes

/// Similar artists and top track names by artist. Names listed in `broken` throw (not cancellation).
struct FakeSimilarity: StationSimilarity {
    var similar: [String: [String]] = [:]
    var top: [String: [String]] = [:]
    var broken: Set<String> = []
    /// Artists whose similar-artist list fails while their top songs still answer.
    var brokenSimilar: Set<String> = []
    func similarArtistNames(_ artist: String, limit: Int) async throws -> [String] {
        if broken.contains(artist) || brokenSimilar.contains(artist) { throw URLError(.notConnectedToInternet) }
        return Array((similar[artist] ?? []).prefix(limit))
    }
    func topTrackNames(_ artist: String, limit: Int) async throws -> [String] {
        if broken.contains(artist) { throw URLError(.notConnectedToInternet) }
        return Array((top[artist] ?? []).prefix(limit))
    }
}

/// Resolves "Artist|Title" to a URI that spells the artist back out. `miss` and `failing` are keyed "Artist|Title".
final class FakeStationResolver: StationTrackResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    var miss: Set<String> = []
    var failing: Set<String> = []
    var calls: [String] { lock.withLock { _calls } }
    var delay: Duration = .zero
    private var inFlight = 0
    private var _peak = 0
    var peak: Int { lock.withLock { _peak } }
    func resolveStationTrack(artist: String, title: String) async -> StationTrackResolution {
        let key = "\(artist)|\(title)"
        lock.withLock { _calls.append(key); inFlight += 1; _peak = max(_peak, inFlight) }
        defer { lock.withLock { inFlight -= 1 } }
        if delay > .zero { try? await Task.sleep(for: delay) }
        if failing.contains(key) { return .failed }
        if miss.contains(key) { return .miss }
        return .found(StationTrack(uri: "spotify:track:\(key)", artist: artist))
    }
}

struct FakeStationCatalog: StationCatalog {
    var byArtist: [String: [StationTrack]] = [:]
    func tracks(byArtist name: String) async throws -> [StationTrack] { byArtist[name] ?? [] }
}

/// A catalog that records which artists it was asked about.
final class CountingCatalog: StationCatalog, @unchecked Sendable {
    private let lock = NSLock()
    private var _asked: [String] = []
    let byArtist: [String: [StationTrack]]
    init(_ byArtist: [String: [StationTrack]]) { self.byArtist = byArtist }
    var asked: [String] { lock.withLock { _asked } }
    func tracks(byArtist name: String) async throws -> [StationTrack] {
        lock.withLock { _asked.append(name) }
        return byArtist[name] ?? []
    }
}

func artistOf(_ uri: String) -> String {
    String(uri.dropFirst("spotify:track:".count).split(separator: "|")[0])
}

/// One seed artist, 10 library artists, 35 similar artists (five of which, L0 to L4, are in the library;
/// L5 to L9 are favorites unrelated to the seed).
struct World {
    static let seed = "Seed"
    static let libraryArtists = (0..<10).map { "L\($0)" }
    static let similarArtists = ["L0", "L1", "L2", "L3", "L4"] + (0..<30).map { "S\($0)" }   // first 30 are asked for
    static let tracks = (0..<10).map { "T\($0)" }

    static func similarity() -> FakeSimilarity {
        var f = FakeSimilarity()
        f.similar[seed] = similarArtists
        for a in [seed] + libraryArtists + similarArtists { f.top[a] = tracks }
        for (i, a) in libraryArtists.enumerated() { f.similar[a] = ["S\(i)", "S\(i + 10)"] }
        return f
    }

    static func library(savedTracks: [StationTrack] = []) -> StationLibrary {
        StationLibrary(artists: libraryArtists, tracks: savedTracks)
    }

    static func builder(resolver: FakeStationResolver = FakeStationResolver(),
                        catalog: FakeStationCatalog = FakeStationCatalog(),
                        similarity: FakeSimilarity? = similarity(),
                        library: StationLibrary = library(),
                        seed: UInt64 = 7) -> StationBuilder {
        StationBuilder(similarity: { similarity }, resolver: resolver, catalog: catalog, library: { library },
                       rng: SeededRNG(seed))
    }

    /// Known for an artist station: the seed or a similar artist the library holds.
    static func isKnown(_ artist: String) -> Bool { artist == seed || (libraryArtists.contains(artist) && similarArtists.contains(artist)) }
    static func isSimilar(_ artist: String) -> Bool { artist.hasPrefix("S") && artist != seed }
}

private func seed(_ a: Double) -> StationSeed { StationSeed(kind: .artist(name: World.seed), adventurousness: a) }

/// Runs `batches` batches of `size`, feeding every URI back as `exclude`.
private func run(_ b: StationBuilder, seed: StationSeed, batches: Int, size: Int) async throws -> [String] {
    var all: [String] = []
    for _ in 0..<batches {
        all += try await b.nextBatch(for: seed, size: size, exclude: Set(all))
    }
    return all
}

// MARK: - Tests

@Suite struct StationBuilderTests {
    @Test func adventurousnessZeroStaysWithSeedAndTheSimilarArtistsTheLibraryHolds() async throws {
        let uris = try await run(World.builder(), seed: seed(0), batches: 5, size: 10)
        #expect(uris.count == 50)
        #expect(uris.allSatisfy { World.isKnown(artistOf($0)) })
    }

    @Test func adventurousnessOneIsMostlySimilarArtistsNotInLibrary() async throws {
        let uris = try await run(World.builder(), seed: seed(1), batches: 5, size: 10)
        let similar = uris.filter { World.isSimilar(artistOf($0)) }.count
        #expect(Double(similar) / Double(uris.count) >= 0.8)
    }

    @Test func adventurousnessHalfSplitsFiftyFiftyOver100Tracks() async throws {
        for rngSeed: UInt64 in [1, 7, 99] {
            let b = World.builder(seed: rngSeed)
            let uris = try await run(b, seed: seed(0.5), batches: 10, size: 10)
            #expect(uris.count == 100)
            let share = Double(uris.filter { World.isSimilar(artistOf($0)) }.count) / 100
            #expect(abs(share - 0.5) <= 0.10, "seed \(rngSeed): \(share)")
        }
    }

    @Test func oneBigBatchAlsoSplitsEvenly() async throws {
        let uris = try await World.builder().nextBatch(for: seed(0.5), size: 100, exclude: [])
        let share = Double(uris.filter { World.isSimilar(artistOf($0)) }.count) / Double(uris.count)
        #expect(uris.count == 100)
        #expect(abs(share - 0.5) <= 0.10)
    }

    @Test func noArtistTwiceInARowInsideOrAcrossBatches() async throws {
        for a in [0.0, 0.5, 1.0] {
            let uris = try await run(World.builder(), seed: seed(a), batches: 6, size: 10)
            let artists = uris.map(artistOf)
            for (x, y) in zip(artists, artists.dropFirst()) { #expect(x != y, "adventurousness \(a)") }
        }
    }

    @Test func excludedURIsNeverComeBack() async throws {
        // Exclude everything the seed artist has; a station at 0 must still fill from its known neighbours.
        let blocked = Set(World.tracks.map { "spotify:track:Seed|\($0)" })
        for _ in 0..<5 {
            let uris = try await World.builder().nextBatch(for: seed(0), size: 20, exclude: blocked)
            #expect(uris.count == 20)
            #expect(Set(uris).isDisjoint(with: blocked))
            #expect(Set(uris).count == uris.count)
        }
    }

    @Test func unresolvedCandidatesAreSkippedAndTheBatchIsStillFull() async throws {
        let resolver = FakeStationResolver()
        // Four in ten of every artist's tracks miss or fail (two attempts per slot can absorb that).
        for a in [World.seed] + World.libraryArtists + World.similarArtists {
            for (i, t) in World.tracks.enumerated() {
                if i % 4 == 0 { resolver.miss.insert("\(a)|\(t)") }
                if i == 1 { resolver.failing.insert("\(a)|\(t)") }
            }
        }
        let uris = try await World.builder(resolver: resolver).nextBatch(for: seed(0.5), size: 10, exclude: [])
        #expect(uris.count == 10)
    }

    @Test func givesUpAfterBoundedAttemptsWhenNothingResolves() async throws {
        let resolver = FakeStationResolver()
        for a in [World.seed] + World.libraryArtists + World.similarArtists {
            for t in World.tracks { resolver.miss.insert("\(a)|\(t)") }
        }
        let b = World.builder(resolver: resolver,
                              catalog: FakeStationCatalog(byArtist: [World.seed: [StationTrack(uri: "spotify:track:Seed|cat", artist: "Seed")]]))
        let uris = try await b.nextBatch(for: seed(0.5), size: 10, exclude: [])
        #expect(resolver.calls.count <= 20)
        #expect(uris == ["spotify:track:Seed|cat"])   // fell back to the catalog, did not spin
    }

    @Test func libraryTracksAreUsedWithoutResolving() async throws {
        let saved = (0..<4).map { StationTrack(uri: "spotify:track:L1|saved\($0)", artist: "L1") }   // L1 is similar to the seed
        let resolver = FakeStationResolver()
        let b = World.builder(resolver: resolver, similarity: World.similarity(), library: World.library(savedTracks: saved))
        let uris = try await run(b, seed: seed(0), batches: 6, size: 10)
        #expect(uris.contains { $0.contains("saved") })
        #expect(!resolver.calls.contains { $0.contains("saved") })
    }

    @Test func youFMMixesLibraryWithSimilarOfLibraryArtists() async throws {
        let b = World.builder()
        let known = try await b.nextBatch(for: StationSeed(kind: .youFM, adventurousness: 0), size: 30, exclude: [])
        #expect(known.count == 30)
        #expect(known.allSatisfy { World.libraryArtists.contains(artistOf($0)) })
        let mixed = try await World.builder().nextBatch(for: StationSeed(kind: .youFM, adventurousness: 1), size: 20, exclude: [])
        #expect(mixed.filter { World.isSimilar(artistOf($0)) }.count >= 16)
    }

    @Test func autoPlayBehavesLikeAnArtistStation() async throws {
        let uris = try await World.builder().nextBatch(
            for: StationSeed(kind: .autoPlay(fromArtist: World.seed), adventurousness: 0), size: 20, exclude: [])
        #expect(uris.count == 20)
        #expect(uris.allSatisfy { World.isKnown(artistOf($0)) })
        #expect(uris.contains { artistOf($0) == World.seed })
    }

    @Test func similarityErrorsDegradeToWhatIsKnown() async throws {
        var f = World.similarity()
        f.brokenSimilar.insert(World.seed)
        let uris = try await World.builder(similarity: f).nextBatch(for: seed(1), size: 10, exclude: [])
        #expect(uris.count == 10)   // seed's similar list failed; the seed's own songs fill in
        #expect(uris.allSatisfy { artistOf($0) == World.seed })
    }

    // MARK: No similarity source

    @Test func fromCatalogWhenNoSimilarityAnArtistStationUsesTheArtistsCatalogAndLibraryTracks() async throws {
        let cat = (0..<6).map { StationTrack(uri: "spotify:track:Seed|c\($0)", artist: "Seed") }
        let saved = [StationTrack(uri: "spotify:track:Seed|saved", artist: "Seed"),
                     StationTrack(uri: "spotify:track:Other|saved", artist: "Other")]
        let b = World.builder(catalog: FakeStationCatalog(byArtist: ["Seed": cat]), similarity: nil,
                              library: World.library(savedTracks: saved))
        let uris = try await b.nextBatch(for: seed(1), size: 10, exclude: [])
        #expect(Set(uris) == Set(cat.map(\.uri) + ["spotify:track:Seed|saved"]))   // slider ignored
    }

    @Test func fromCatalogWhenNoSimilarityYouFMIsAShuffleOfSavedTracks() async throws {
        let saved = (0..<12).map { StationTrack(uri: "spotify:track:A\($0 % 4)|s\($0)", artist: "A\($0 % 4)") }
        let b = World.builder(similarity: nil, library: World.library(savedTracks: saved))
        let uris = try await b.nextBatch(for: StationSeed(kind: .youFM, adventurousness: 1), size: 10,
                                         exclude: [saved[0].uri])
        #expect(uris.count == 10)
        #expect(Set(uris).isSubset(of: Set(saved.map(\.uri))))
        #expect(!uris.contains(saved[0].uri))
        let artists = uris.map(artistOf)
        for (x, y) in zip(artists, artists.dropFirst()) { #expect(x != y) }
    }

    @Test func fromCatalogWhenNoSimilarityAutoPlayIsTheArtistStation() async throws {
        let cat = (0..<4).map { StationTrack(uri: "spotify:track:Seed|c\($0)", artist: "Seed") }
        let b = World.builder(catalog: FakeStationCatalog(byArtist: ["Seed": cat]), similarity: nil)
        let uris = try await b.nextBatch(for: StationSeed(kind: .autoPlay(fromArtist: "Seed"), adventurousness: 0.5),
                                         size: 10, exclude: [])
        #expect(Set(uris) == Set(cat.map(\.uri)))
    }

    @Test func builderFallsBackToCatalogWhenSimilarityEmpty() async throws {
        // A similarity source that knows nothing (no token, unknown artist, service down).
        let cat = CountingCatalog(["Seed": (0..<6).map { StationTrack(uri: "spotify:track:Seed|c\($0)", artist: "Seed") }])
        let b = StationBuilder(similarity: { FakeSimilarity() }, resolver: FakeStationResolver(), catalog: cat,
                               library: { StationLibrary(artists: [], tracks: []) }, rng: SeededRNG(3))
        let uris = try await b.nextBatch(for: seed(0.5), size: 10, exclude: [])
        #expect(!uris.isEmpty)
        #expect(cat.asked.contains("Seed"))
        #expect(uris.allSatisfy { artistOf($0) == "Seed" })
    }

    @Test func artistsWithNoKnownSongsUseTheirOwnCatalogSongs() async throws {
        // Similar artists exist but nobody has top songs (no ListenBrainz token): similar artists' songs come from Spotify albums.
        var f = FakeSimilarity()
        f.similar[World.seed] = ["S0", "S1", "S2"]
        var byArtist: [String: [StationTrack]] = [:]
        for a in [World.seed, "S0", "S1", "S2"] {
            byArtist[a] = (0..<6).map { StationTrack(uri: "spotify:track:\(a)|c\($0)", artist: a) }
        }
        let resolver = FakeStationResolver()
        let sim = f
        let b = StationBuilder(similarity: { sim }, resolver: resolver, catalog: CountingCatalog(byArtist),
                               library: { StationLibrary(artists: [], tracks: []) }, rng: SeededRNG(5))
        let uris = try await b.nextBatch(for: seed(1), size: 8, exclude: [])
        #expect(uris.count == 8)
        #expect(uris.contains { World.isSimilar(artistOf($0)) })
        #expect(resolver.calls.isEmpty)
        #expect(Set(uris).count == uris.count)
    }

    @Test func catalogFallbackFetchesAtMostTwoArtistsPerBatch() async throws {
        var f = FakeSimilarity()
        f.similar[World.seed] = (0..<30).map { "S\($0)" }
        var byArtist: [String: [StationTrack]] = [:]
        for a in [World.seed] + (0..<30).map({ "S\($0)" }) {
            byArtist[a] = (0..<3).map { StationTrack(uri: "spotify:track:\(a)|c\($0)", artist: a) }
        }
        let cat = CountingCatalog(byArtist)
        let sim = f
        let b = StationBuilder(similarity: { sim }, resolver: FakeStationResolver(), catalog: cat,
                               library: { StationLibrary(artists: [], tracks: []) }, rng: SeededRNG(11))
        let uris = try await b.nextBatch(for: seed(1), size: 10, exclude: [])
        #expect(!uris.isEmpty)
        #expect(Set(cat.asked).count <= StationBuilder.catalogArtistsPerBatch, "asked \(cat.asked)")
        let before = Set(cat.asked)
        _ = try await b.nextBatch(for: seed(1), size: 10, exclude: Set(uris))
        #expect(Set(cat.asked).subtracting(before).count <= StationBuilder.catalogArtistsPerBatch)
    }

    @Test func batchBudget() async throws {
        let resolver = FakeStationResolver()
        for a in [World.seed] + World.libraryArtists + World.similarArtists {
            for t in World.tracks { resolver.miss.insert("\(a)|\(t)") }
        }
        let b = World.builder(resolver: resolver)
        _ = try? await b.nextBatch(for: seed(0.5), size: 10, exclude: [])
        #expect(resolver.calls.count <= 20)
        #expect(StationBuilder.attemptsPerSlot == 2)
    }

    @Test func nothingResolvingThrowsEmptyInsteadOfReturningAnEmptyStation() async {
        let b = World.builder(similarity: nil, library: StationLibrary(artists: [], tracks: []))
        await #expect(throws: StationError.empty) {
            _ = try await b.nextBatch(for: seed(0.5), size: 10, exclude: [])
        }
    }

    @Test func resolvesSeveralCandidatesAtOnceButNeverMoreThanFour() async throws {
        let resolver = FakeStationResolver()
        resolver.delay = .milliseconds(20)
        let b = World.builder(resolver: resolver)
        let blocked = Set(World.tracks.prefix(4).map { "spotify:track:Seed|\($0)" })
        var all: [String] = []
        for _ in 0..<3 { all += try await b.nextBatch(for: seed(0.5), size: 10, exclude: blocked.union(all)) }
        #expect(all.count == 30)
        #expect(resolver.peak > 1 && resolver.peak <= 4, "peak \(resolver.peak)")
        #expect(resolver.calls.count <= 60)
        #expect(Set(all).isDisjoint(with: blocked) && Set(all).count == all.count)
        let artists = all.map(artistOf)
        for (x, y) in zip(artists, artists.dropFirst()) { #expect(x != y) }
    }

    // MARK: Artist stations stay in the seed's neighbourhood (F85)

    @Test func artistStationPicksOnlyTheSeedAndItsSimilarArtists() async throws {
        // Saved songs by library artists that are not similar to the seed (L5, L7) must never leak in.
        let saved = ["L5", "L7", "L3"].flatMap { a in (0..<4).map { StationTrack(uri: "spotify:track:\(a)|saved\($0)", artist: a) } }
        let neighbourhood = Set([World.seed] + World.similarArtists)
        for a in [0.0, 0.5, 1.0] {
            for kind in [StationKind.artist(name: World.seed), .autoPlay(fromArtist: World.seed)] {
                let b = World.builder(library: World.library(savedTracks: saved))
                let uris = try await run(b, seed: StationSeed(kind: kind, adventurousness: a), batches: 5, size: 10)
                #expect(uris.count == 50)
                let outside = uris.map(artistOf).filter { !neighbourhood.contains($0) }
                #expect(outside.isEmpty, "adventurousness \(a), \(kind): \(outside)")
            }
        }
    }

    @Test func artistStationAtZeroIsTheSeedAndTheSimilarArtistsYouKnow() async throws {
        let uris = try await World.builder().nextBatch(for: seed(0), size: 10, exclude: [])
        #expect(uris.count == 10)
        // L0 to L4 are the similar artists the library holds; they count as "known" for this station.
        #expect(uris.allSatisfy { World.isKnown(artistOf($0)) })
        #expect(uris.contains { artistOf($0) == World.seed })
    }

    @Test func youFMStillMixesInLibraryArtists() async throws {
        let uris = try await World.builder().nextBatch(for: StationSeed(kind: .youFM, adventurousness: 0.5), size: 20, exclude: [])
        #expect(uris.contains { World.libraryArtists.contains(artistOf($0)) })
    }

    @Test func cancellationIsRethrown() async {
        let b = World.builder()
        let task = Task { () throws -> [String] in
            while !Task.isCancelled { await Task.yield() }   // cancelled before the builder is asked
            return try await b.nextBatch(for: seed(0.5), size: 10, exclude: [])
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }
}

final class Gauge: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0, _peak = 0
    var peak: Int { lock.withLock { _peak } }
    func enter() { lock.withLock { current += 1; _peak = max(_peak, current) } }
    func leave() { lock.withLock { current -= 1 } }
}

struct FakeStationSpotify: StationSpotify {
    var albums: [String: [Album]] = [:]
    var tracksByAlbum: [String: [Track]] = [:]
    var failingAlbums: Set<String> = []
    var gauge: Gauge?
    func artistAlbums(id: String, groups: [AlbumGroup], offset: Int) async throws -> Page<Album> {
        Make.page(albums[id] ?? [])
    }
    func albumTracks(id: String, offset: Int) async throws -> Page<Track> {
        gauge?.enter(); defer { gauge?.leave() }
        if gauge != nil { try await Task.sleep(for: .milliseconds(20)) }
        if failingAlbums.contains(id) { throw URLError(.notConnectedToInternet) }
        return Make.page(tracksByAlbum[id] ?? [])
    }
}

@Suite struct SpotifyStationCatalogTests {
    @Test func collectsTheFirstAlbumsTracksAndSurvivesOneAlbumFailing() async throws {
        var fake = FakeStationSpotify()
        fake.albums["ar1"] = (1...8).map { Make.album("al\($0)", "Album \($0)", artist: "Seed") }
        for n in 1...8 { fake.tracksByAlbum["al\(n)"] = [Make.track("t\(n)", "Song \(n)", artist: "Seed")] }
        fake.failingAlbums = ["al2"]
        let catalog = SpotifyStationCatalog(spotify: fake, artistID: { $0 == "Seed" ? "ar1" : nil }, albumLimit: 6)
        let tracks = try await catalog.tracks(byArtist: "Seed")
        #expect(tracks.map(\.uri) == ["spotify:track:t1", "spotify:track:t3", "spotify:track:t4",
                                       "spotify:track:t5", "spotify:track:t6"])
        #expect(tracks.allSatisfy { $0.artist == "Seed" })
        #expect(try await catalog.tracks(byArtist: "Nobody").isEmpty)
    }

    @Test func defaultsToTheFirstTwoAlbums() async throws {
        var fake = FakeStationSpotify()
        fake.albums["ar1"] = (1...8).map { Make.album("al\($0)", "Album \($0)", artist: "Seed") }
        for n in 1...8 { fake.tracksByAlbum["al\(n)"] = [Make.track("t\(n)", "Song \(n)", artist: "Seed")] }
        let catalog = SpotifyStationCatalog(spotify: fake, artistID: { _ in "ar1" })
        #expect(try await catalog.tracks(byArtist: "Seed").map(\.uri) == ["spotify:track:t1", "spotify:track:t2"])
    }

    @Test func fetchesAlbumsConcurrentlyUpToTheLimiterAndKeepsAlbumOrder() async throws {
        var fake = FakeStationSpotify()
        let gauge = Gauge()
        fake.gauge = gauge
        fake.albums["ar1"] = (1...6).map { Make.album("al\($0)", "Album \($0)", artist: "Seed") }
        for n in 1...6 { fake.tracksByAlbum["al\(n)"] = [Make.track("t\(n)", "Song \(n)", artist: "Seed")] }
        let catalog = SpotifyStationCatalog(spotify: fake, artistID: { _ in "ar1" }, limiter: RequestLimiter(permits: 4), albumLimit: 6)
        let tracks = try await catalog.tracks(byArtist: "Seed")
        #expect(tracks.map(\.uri) == (1...6).map { "spotify:track:t\($0)" })
        #expect(gauge.peak > 1 && gauge.peak <= 4, "peak \(gauge.peak)")
    }
}

@Suite struct StationQueueItemTests {
    @Test func titlesAndSubtitle() {
        let a = QueueItem.station(StationSeed(kind: .artist(name: "Radiohead"), adventurousness: 0.5), trackURIs: ["x"])
        #expect(a.title == "Radiohead station" && a.subtitle == "Station")
        let f = QueueItem.station(StationSeed(kind: .youFM, adventurousness: 0.5), trackURIs: ["x"])
        #expect(f.title == "You FM" && f.subtitle == "Station")
        let p = QueueItem.station(StationSeed(kind: .autoPlay(fromArtist: "Beck"), adventurousness: 0.5), trackURIs: ["x"])
        #expect(p.title == "Beck station")
    }
}

/// A label source that hands back a fixed answer and records what it was asked.
private final class FakeLabelTracks: LabelStationTracks, @unchecked Sendable {
    private let lock = NSLock()
    private var _asked: [String] = []
    let answer: [StationTrack]
    init(_ answer: [StationTrack]) { self.answer = answer }
    var asked: [String] { lock.withLock { _asked } }
    func tracks(labelID: String, size: Int, exclude: Set<String>) async throws -> [StationTrack] {
        lock.withLock { _asked.append(labelID) }
        return answer
    }
}

@Suite struct LabelSeedBuilderTests {
    private let seed = StationSeed(kind: .label(id: "L1", name: "Sub Pop Records"), adventurousness: 0.5)

    @Test func labelSeedUsesLabelSource() async throws {
        let labels = FakeLabelTracks([StationTrack(uri: "spotify:track:a", artist: "A"),
                                      StationTrack(uri: "spotify:track:b", artist: "B")])
        let resolver = FakeStationResolver()
        let b = StationBuilder(similarity: { World.similarity() }, resolver: resolver, catalog: FakeStationCatalog(),
                               library: { World.library() }, labels: labels, rng: SeededRNG(1))
        let uris = try await b.nextBatch(for: seed, size: 10, exclude: [])
        #expect(uris == ["spotify:track:a", "spotify:track:b"])
        #expect(labels.asked == ["L1"])
        #expect(resolver.calls.isEmpty)
    }

    @Test func labelSeedWithoutASourceIsEmpty() async {
        let b = StationBuilder(similarity: { World.similarity() }, resolver: FakeStationResolver(),
                               catalog: FakeStationCatalog(), library: { World.library() }, rng: SeededRNG(1))
        await #expect(throws: StationError.empty) { _ = try await b.nextBatch(for: seed, size: 10, exclude: []) }
    }

    @Test func labelSeedWithAnEmptyAnswerIsEmpty() async {
        let b = StationBuilder(similarity: { World.similarity() }, resolver: FakeStationResolver(),
                               catalog: FakeStationCatalog(), library: { World.library() },
                               labels: FakeLabelTracks([]), rng: SeededRNG(1))
        await #expect(throws: StationError.empty) { _ = try await b.nextBatch(for: seed, size: 10, exclude: []) }
    }
}
