import Foundation
import Testing
@testable import RIPdioKit

// MARK: - Fakes

private final class LabelFakePool: @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    let albums: [ExternalAlbum]
    var error: Error?
    init(_ albums: [ExternalAlbum], error: Error? = nil) { self.albums = albums; self.error = error }
    var calls: Int { lock.withLock { _calls } }
    func fetch(_ id: String) async throws -> [ExternalAlbum] {
        lock.withLock { _calls += 1 }
        if let error { throw error }
        return albums
    }
}

/// Resolves "Title" to a Spotify album whose ID is the title; `miss` and `failing` are keyed by title.
private final class LabelFakeAlbumResolver: AlbumResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var _rounds: [Int] = []
    var miss: Set<String> = []
    var failing: Set<String> = []
    var rounds: [Int] { lock.withLock { _rounds } }
    func resolve(_ list: [ExternalAlbum], missTTL: TimeInterval?) async -> [AlbumResolution] {
        lock.withLock { _rounds.append(list.count) }
        return list.map { a in
            if failing.contains(a.title) { return .failed }
            if miss.contains(a.title) { return .miss }
            return .found(Album(id: a.title, name: a.title, uri: "spotify:album:\(a.title)",
                                artists: [ArtistRef(id: "x", name: a.artist, uri: "spotify:artist:x")], images: []))
        }
    }
}

private final class LabelFakeSpotify: StationSpotify, @unchecked Sendable {
    private let lock = NSLock()
    private var _fetched: [String] = []
    var tracksByAlbum: [String: [Track]] = [:]
    var failingAlbums: Set<String> = []
    var fetched: [String] { lock.withLock { _fetched } }
    func artistAlbums(id: String, groups: [AlbumGroup], offset: Int) async throws -> Page<Album> {
        Page(items: [], next: nil, total: 0)
    }
    func albumTracks(id: String, offset: Int) async throws -> Page<Track> {
        lock.withLock { _fetched.append(id) }
        if failingAlbums.contains(id) { throw URLError(.notConnectedToInternet) }
        let items = tracksByAlbum[id] ?? []
        return Page(items: items, next: nil, total: items.count)
    }
}

private func labelExt(_ title: String) -> ExternalAlbum {
    ExternalAlbum(artist: "Artist \(title)", title: title, releaseDate: nil, upc: nil)
}

private func labelTrk(_ album: String, _ n: Int, playable: Bool? = nil, local: Bool = false) -> Track {
    Track(id: "\(album)-\(n)", name: "Song \(n)", uri: local ? "spotify:local:\(album)-\(n)" : "spotify:track:\(album)-\(n)",
          durationMs: 1000, trackNumber: n, explicit: false,
          artists: [ArtistRef(id: "a", name: "Artist \(album)", uri: "spotify:artist:a")], album: nil, isPlayable: playable)
}

private struct LabelRig {
    var pool: LabelFakePool
    var resolver = LabelFakeAlbumResolver()
    var spotify = LabelFakeSpotify()
    var station: LabelStation

    init(albumCount: Int = 12, tracksPerAlbum: Int = 8, seed: UInt64 = 5, poolError: Error? = nil,
         configure: (LabelFakeAlbumResolver, LabelFakeSpotify) -> Void = { _, _ in }) {
        let titles = (0..<albumCount).map { "A\($0)" }
        pool = LabelFakePool(titles.map(labelExt), error: poolError)
        let r = resolver, s = spotify
        for t in titles { s.tracksByAlbum[t] = (1...max(tracksPerAlbum, 1)).map { labelTrk(t, $0) } }
        if tracksPerAlbum == 0 { for t in titles { s.tracksByAlbum[t] = [] } }
        configure(r, s)
        let p = pool
        station = LabelStation(pool: { try await p.fetch($0) }, resolver: r, spotify: s,
                               limiter: RequestLimiter(permits: 4), rng: SeededRNG(seed))
    }
}

private func labelAlbumOf(_ uri: String) -> String {
    String(uri.dropFirst("spotify:track:".count).split(separator: "-")[0])
}

@Suite struct LabelStationTests {
    @Test func batchIsFiveAlbumsTwoSongs() async throws {
        let rig = LabelRig { _, s in
            s.tracksByAlbum["A0"]?.append(labelTrk("A0", 99, playable: false))
            s.tracksByAlbum["A0"]?.append(labelTrk("A0", 98, local: true))
        }
        let out = try await rig.station.tracks(labelID: "L", size: 10, exclude: ["spotify:track:A1-1"])
        #expect(out.count == 10)
        #expect(Set(out.map { labelAlbumOf($0.uri) }).count == 5)
        for (_, group) in Dictionary(grouping: out, by: { labelAlbumOf($0.uri) }) { #expect(group.count == 2) }
        #expect(!out.contains { $0.uri == "spotify:track:A1-1" })
        #expect(!out.contains { $0.uri.hasPrefix("spotify:local:") || $0.uri.hasSuffix("-99") })
        #expect(out.allSatisfy { $0.artist == "Artist \(labelAlbumOf($0.uri))" })
        // Interleaved: first five songs come from five different albums.
        #expect(Set(out.prefix(5).map { labelAlbumOf($0.uri) }).count == 5)
    }

    @Test func resolvesInChunksOfFive() async throws {
        let rig = LabelRig()
        _ = try await rig.station.tracks(labelID: "L", size: 10, exclude: [])
        #expect(rig.resolver.rounds == [5])
    }

    @Test func poolAndTracksCachedPerLabel() async throws {
        let rig = LabelRig()
        _ = try await rig.station.tracks(labelID: "L", size: 10, exclude: [])
        _ = try await rig.station.tracks(labelID: "L", size: 10, exclude: [])
        #expect(rig.pool.calls == 1)
        let fetched = rig.spotify.fetched
        #expect(Set(fetched).count == fetched.count)
    }

    @Test func trackPagesAreFetchedOncePerAlbum() async throws {
        let rig = LabelRig(albumCount: 5)
        _ = try await rig.station.tracks(labelID: "L", size: 10, exclude: [])
        _ = try await rig.station.tracks(labelID: "L", size: 10, exclude: [])
        #expect(rig.spotify.fetched.count == 5)
    }

    @Test func failedTrackPageIsNotCached() async throws {
        let rig = LabelRig(albumCount: 5) { _, s in s.failingAlbums = ["A0"] }
        let first = try await rig.station.tracks(labelID: "L", size: 10, exclude: [])
        #expect(first.count == 8)
        rig.spotify.failingAlbums = []
        let second = try await rig.station.tracks(labelID: "L", size: 10, exclude: Set(first.map(\.uri)))
        #expect(rig.spotify.fetched.filter { $0 == "A0" }.count == 2)
        #expect(second.contains { labelAlbumOf($0.uri) == "A0" })
        #expect(rig.spotify.fetched.filter { $0 != "A0" }.count == 4)
    }

    @Test func prefersAlbumsNotYetUsed() async throws {
        let rig = LabelRig()
        let first = try await rig.station.tracks(labelID: "L", size: 10, exclude: [])
        let second = try await rig.station.tracks(labelID: "L", size: 10, exclude: Set(first.map(\.uri)))
        let a = Set(first.map { labelAlbumOf($0.uri) }), b = Set(second.map { labelAlbumOf($0.uri) })
        #expect(a.count == 5 && b.count == 5)
        #expect(a.isDisjoint(with: b))
    }

    @Test func reusesAlbumsOnceAllAreUsed() async throws {
        let rig = LabelRig(albumCount: 5)
        let first = try await rig.station.tracks(labelID: "L", size: 10, exclude: [])
        let second = try await rig.station.tracks(labelID: "L", size: 10, exclude: Set(first.map(\.uri)))
        #expect(second.count == 10)
        #expect(Set(first.map(\.uri)).isDisjoint(with: Set(second.map(\.uri))))
    }

    @Test func failedResolvesSkipped() async throws {
        let rig = LabelRig { r, _ in
            r.failing = ["A0", "A1", "A2"]
            r.miss = ["A3", "A4"]
        }
        let out = try await rig.station.tracks(labelID: "L", size: 10, exclude: [])
        #expect(out.count == 10)
        let albums = Set(out.map { labelAlbumOf($0.uri) })
        #expect(albums.count == 5)
        #expect(albums.isDisjoint(with: ["A0", "A1", "A2", "A3", "A4"]))
    }

    @Test func allFailIsEmpty() async throws {
        let rig = LabelRig { r, _ in r.failing = Set((0..<12).map { "A\($0)" }) }
        let out = try await rig.station.tracks(labelID: "L", size: 10, exclude: [])
        #expect(out.isEmpty)
        // Every album was tried once, then the pool was spent.
        #expect(rig.resolver.rounds.reduce(0, +) == 12)
    }

    @Test func albumWithOneEligibleSongContributesOne() async throws {
        let rig = LabelRig(albumCount: 5) { _, s in
            s.tracksByAlbum["A0"] = [labelTrk("A0", 1), labelTrk("A0", 2, playable: false)]
        }
        let out = try await rig.station.tracks(labelID: "L", size: 10, exclude: [])
        #expect(out.filter { labelAlbumOf($0.uri) == "A0" }.count == 1)
        #expect(out.count == 9)
    }

    @Test func trackPageFailureSkipsThatAlbum() async throws {
        let rig = LabelRig { _, s in s.failingAlbums = ["A0", "A1", "A2"] }
        let out = try await rig.station.tracks(labelID: "L", size: 10, exclude: [])
        #expect(out.count == 10)
        #expect(Set(out.map { labelAlbumOf($0.uri) }).isDisjoint(with: ["A0", "A1", "A2"]))
    }

    @Test func albumsWithNoEligibleSongsAreSkipped() async throws {
        let rig = LabelRig { _, s in for t in ["A0", "A1", "A2"] { s.tracksByAlbum[t] = [] } }
        let out = try await rig.station.tracks(labelID: "L", size: 10, exclude: [])
        #expect(out.count == 10)
        #expect(Set(out.map { labelAlbumOf($0.uri) }).count == 5)
    }

    @Test func poolErrorIsRethrown() async {
        let rig = LabelRig(poolError: URLError(.timedOut))
        await #expect(throws: URLError.self) {
            _ = try await rig.station.tracks(labelID: "L", size: 10, exclude: [])
        }
    }

    @Test func emptyPoolIsEmpty() async throws {
        let rig = LabelRig(albumCount: 0)
        #expect(try await rig.station.tracks(labelID: "L", size: 10, exclude: []).isEmpty)
    }
}
