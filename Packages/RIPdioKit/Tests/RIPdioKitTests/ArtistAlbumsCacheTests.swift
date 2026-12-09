import Foundation
import Testing
@testable import RIPdioKit

/// Station-side Spotify reads that count artist-album calls.
final class CountingStationSpotify: StationSpotify, @unchecked Sendable {
    let albums: [String: [Album]]
    let tracks: [String: [Track]]
    let artistAlbumCalls = LockedBox<[String]>([])
    init(albums: [String: [Album]], tracks: [String: [Track]]) { self.albums = albums; self.tracks = tracks }
    func artistAlbums(id: String, groups: [AlbumGroup], offset: Int) async throws -> Page<Album> {
        artistAlbumCalls.mutate { $0.append(id) }
        return Make.page(albums[id] ?? [])
    }
    func albumTracks(id: String, offset: Int) async throws -> Page<Track> { Make.page(tracks[id] ?? []) }
}

@Suite struct ArtistAlbumsCacheTests {
    static let start = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15

    struct Rig {
        let service: DiscoveryService
        let spotify: FakeDiscoverySpotify
        let cache: ArtistAlbumsCache
        let clock: LockedBox<Date>
        let blocked: LockedBox<Bool>
        func advance(days: Double) { clock.mutate { $0 = $0.addingTimeInterval(days * 86_400) } }
    }

    func rig(artists: Int, cache: ArtistAlbumsCache? = nil, clock: LockedBox<Date>? = nil,
             outThisWeek: @escaping @Sendable () async throws -> [Album] = { [] }) -> Rig {
        let clock = clock ?? LockedBox(Self.start)
        let blocked = LockedBox(false)
        let cache = cache ?? ArtistAlbumsCache(now: { clock.value })
        let spotify = FakeDiscoverySpotify()
        let library = LibrarySnapshot(followedArtists: (0..<artists).map { Make.artist("a\($0)", "A\($0)") })
        let service = DiscoveryService(spotify: spotify, listenBrainz: FakeListenBrainz(), genres: FakeGenres(),
                                       resolver: FakeResolver(known: [:]), library: { library }, playLog: nil,
                                       outThisWeek: outThisWeek, limiter: RequestLimiter(permits: 4),
                                       now: { clock.value }, quotaBlockedUntil: { nil },
                                       artistAlbums: cache, artistAlbumsBlocked: { blocked.value })
        return Rig(service: service, spotify: spotify, cache: cache, clock: clock, blocked: blocked)
    }

    static func newAlbum(_ id: String, artistID: String) -> Album {
        DMake.album(id, artist: artistID.uppercased(), artistID: artistID, released: "2027-01-10")
    }

    // MARK: New Releases

    @Test func secondRefreshWithinAWeekCostsNothingAndStillShowsTheAlbums() async throws {
        let r = rig(artists: 3)
        for n in 0..<3 { await r.spotify.set(albums: [Self.newAlbum("n\(n)", artistID: "a\(n)")], for: "a\(n)") }
        let first = try await r.service.newFromYourArtists(since: .distantPast)
        #expect(await r.spotify.artistAlbumCalls.count == 3)
        r.advance(days: 6.9)
        let second = try await r.service.newFromYourArtists(since: .distantPast)
        #expect(await r.spotify.artistAlbumCalls.count == 3)
        #expect(Set(second.map(\.id)) == ["n0", "n1", "n2"])
        #expect(Set(first.map(\.id)) == Set(second.map(\.id)))
    }

    @Test func atMostTenCallsPerRefreshWithFortyArtists() async throws {
        let r = rig(artists: 40)
        _ = try await r.service.newFromYourArtists(since: .distantPast)
        #expect(await r.spotify.artistAlbumCalls.count == 10)
        #expect(Set(await r.spotify.artistAlbumCalls) == Set((0..<10).map { "a\($0)" }))
    }

    @Test func rotationReachesEveryArtistThenStartsOverWithTheOldest() async throws {
        let r = rig(artists: 45)
        for _ in 0..<5 {
            _ = try await r.service.newFromYourArtists(since: .distantPast)
            r.advance(days: 1)
        }
        let calls = await r.spotify.artistAlbumCalls
        #expect(calls.count == 45)
        #expect(Set(calls) == Set((0..<45).map { "a\($0)" }))
        // A sixth refresh within the week: everyone is fresh.
        _ = try await r.service.newFromYourArtists(since: .distantPast)
        #expect(await r.spotify.artistAlbumCalls.count == 45)
        // Three days later the first ten (fetched on day one) are a week old and go first.
        r.advance(days: 3)
        _ = try await r.service.newFromYourArtists(since: .distantPast)
        let next = await r.spotify.artistAlbumCalls.dropFirst(45)
        #expect(Set(next) == Set((0..<10).map { "a\($0)" }))
    }

    @Test func quotaBlockedMakesNoCallsAndAnswersFromTheCache() async throws {
        let r = rig(artists: 2)
        await r.spotify.set(albums: [Self.newAlbum("n0", artistID: "a0")], for: "a0")
        _ = try await r.service.newFromYourArtists(since: .distantPast)
        #expect(await r.spotify.artistAlbumCalls.count == 2)
        r.advance(days: 10)   // everything expired
        r.blocked.mutate { $0 = true }
        let albums = try await r.service.newFromYourArtists(since: .distantPast)
        #expect(await r.spotify.artistAlbumCalls.count == 2)
        #expect(albums.map(\.id) == ["n0"])
    }

    @Test func quotaBlockedWithArtistsNeverFetchedIsPartialSoItIsNotCachedAsNothing() async throws {
        let r = rig(artists: 5, outThisWeek: { [DMake.album("w", artist: "W")] })
        r.blocked.mutate { $0 = true }
        await #expect(throws: DiscoveryError.self) { _ = try await r.service.newFromYourArtists(since: .distantPast) }
        let sections = try await r.service.newReleaseSections()
        // Marked failed, so the day cache doesn't keep an empty "New from your artists" (F76).
        #expect(sections.failed == [.fromYourArtists])
        #expect(sections.fromYourArtists.isEmpty)
        #expect(sections.outThisWeek.map(\.id) == ["w"])
        #expect(await r.spotify.artistAlbumCalls.isEmpty)
    }

    @Test func someArtistsFailingIsNotAFailedSection() async throws {
        let r = rig(artists: 3, outThisWeek: { [] })
        await r.spotify.set(albums: [Self.newAlbum("n0", artistID: "a0")], for: "a0")
        await r.spotify.set(failingIDs: ["a1", "a2"])
        let sections = try await r.service.newReleaseSections()
        #expect(sections.failed.isEmpty)
        #expect(sections.fromYourArtists.map(\.id) == ["n0"])
    }

    @Test func everyFetchFailingWithACacheStillAnswers() async throws {
        let r = rig(artists: 2)
        await r.spotify.set(albums: [Self.newAlbum("n0", artistID: "a0")], for: "a0")
        _ = try await r.service.newFromYourArtists(since: .distantPast)
        r.advance(days: 8)
        await r.spotify.setFailingAlbums(true)
        let albums = try await r.service.newFromYourArtists(since: .distantPast)
        #expect(await r.spotify.artistAlbumCalls.count == 4)
        #expect(albums.map(\.id) == ["n0"])
    }

    @Test func aFailingArtistWaitsBehindTheOthers() async throws {
        let r = rig(artists: 12)
        await r.spotify.set(failingIDs: ["a0"])
        _ = try await r.service.newFromYourArtists(since: .distantPast)
        r.advance(days: 1)
        _ = try await r.service.newFromYourArtists(since: .distantPast)
        let second = Array(await r.spotify.artistAlbumCalls.dropFirst(10))
        #expect(Set(second) == ["a10", "a11", "a0"])
    }

    @Test func singlesInTheSharedPageStayOutOfNewReleases() async throws {
        let r = rig(artists: 1)
        let single = Album(id: "s", name: "S", uri: "spotify:album:s", artists: [ArtistRef(id: "a0", name: "A0", uri: "spotify:artist:a0")],
                           images: [], releaseDate: "2027-01-12", albumType: "single")
        await r.spotify.set(albums: [Self.newAlbum("n0", artistID: "a0"), single], for: "a0")
        #expect(try await r.service.newFromYourArtists(since: .distantPast).map(\.id) == ["n0"])
    }

    // MARK: Stations share it

    @Test func stationsReuseTheAlbumsNewReleasesFetched() async throws {
        let r = rig(artists: 1)
        let albums = (1...3).map { Make.album("al\($0)", "Album \($0)", artist: "A0") }
        await r.spotify.set(albums: albums, for: "a0")
        _ = try await r.service.newFromYourArtists(since: .distantPast)
        let fake = CountingStationSpotify(albums: ["a0": albums],
                                          tracks: ["al1": [Make.track("t1", "One", artist: "A0")],
                                                   "al2": [Make.track("t2", "Two", artist: "A0")]])
        let catalog = SpotifyStationCatalog(spotify: fake, artistID: { _ in "a0" }, artistAlbums: r.cache)
        #expect(try await catalog.tracks(byArtist: "A0").map(\.uri) == ["spotify:track:t1", "spotify:track:t2"])
        #expect(fake.artistAlbumCalls.value.isEmpty)
    }

    @Test func stationsFetchOnceAWeek() async throws {
        let clock = LockedBox(Self.start)
        let cache = ArtistAlbumsCache(now: { clock.value })
        let fake = CountingStationSpotify(albums: ["a0": [Make.album("al1", "Album 1", artist: "A0")]],
                                          tracks: ["al1": [Make.track("t1", "One", artist: "A0")]])
        let catalog = SpotifyStationCatalog(spotify: fake, artistID: { _ in "a0" }, artistAlbums: cache)
        _ = try await catalog.tracks(byArtist: "A0")
        _ = try await catalog.tracks(byArtist: "A0")
        #expect(fake.artistAlbumCalls.value.count == 1)
        clock.mutate { $0 = $0.addingTimeInterval(8 * 86_400) }
        _ = try await catalog.tracks(byArtist: "A0")
        #expect(fake.artistAlbumCalls.value.count == 2)
    }

    // MARK: The cache itself

    @Test func keptOnDiskAcrossInstances() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("artist-albums-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = LockedBox(Self.start)
        let one = ArtistAlbumsCache(directory: dir, now: { clock.value })
        await one.record(fetched: ["a0": [Self.newAlbum("n0", artistID: "a0")], "a1": []], failed: [])
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(ArtistAlbumsCache.fileName).path))
        let two = ArtistAlbumsCache(directory: dir, now: { clock.value })
        #expect(await two.albums("a0")?.map(\.id) == ["n0"])
        #expect(await two.albums("a1") == [])
        #expect(await two.due(["a0", "a1", "a2"], limit: 10) == ["a2"])
    }

    @Test func keepsTheFirstTenAndAnythingRecent() async throws {
        let cache = ArtistAlbumsCache(now: { Self.start })
        var page = (0..<15).map { DMake.album("old\($0)", artist: "A", released: "2001-01-01") }
        page.append(DMake.album("recent", artist: "A", released: "2026-12-01"))
        await cache.record(fetched: ["a": page], failed: [])
        #expect(await cache.albums("a")?.map(\.id) == (0..<10).map { "old\($0)" } + ["recent"])
    }

    @Test func quotaReportsOneEndpointByItsTemplate() {
        let quota = SpotifyQuota(now: { Self.start })
        #expect(quota.blockedUntil(path: DiscoveryService.artistAlbumsEndpoint) == nil)
        quota.recordExhausted(path: "/artists/0TnOYISbd1XYRBk9myaseg/albums", retryAfter: 3600)
        #expect(quota.blockedUntil(path: DiscoveryService.artistAlbumsEndpoint) == Self.start.addingTimeInterval(3600))
        #expect(quota.blockedUntil(path: "/me/albums") == nil)
    }
}
