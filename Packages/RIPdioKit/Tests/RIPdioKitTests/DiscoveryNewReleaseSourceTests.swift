import Foundation
import Testing
@testable import RIPdioKit

/// Spotify search scripted by offset; records every call.
actor PagedSearch: SpotifySearching {
    var pages: [Int: [Album]] = [:]
    /// When true every page says there is a next page.
    var alwaysNext = false
    var failAt: Set<Int> = []
    var error: Error = URLError(.notConnectedToInternet)
    private(set) var calls: [(q: String, types: [SearchType], offset: Int)] = []

    func set(pages: [Int: [Album]], alwaysNext: Bool = false) { self.pages = pages; self.alwaysNext = alwaysNext }
    func fail(at offsets: Set<Int>, with error: Error = URLError(.notConnectedToInternet)) {
        failAt = offsets; self.error = error
    }

    var offsets: [Int] { calls.map(\.offset) }

    func search(_ q: String, types: [SearchType], offset: Int) async throws -> SearchResults {
        calls.append((q, types, offset))
        if failAt.contains(offset) { throw error }
        let items = pages[offset] ?? []
        let hasNext = alwaysNext || pages[offset + 10] != nil
        let page = Page(items: items, next: hasNext ? URL(string: "https://api.spotify.com/next") : nil, total: 1_000)
        return SearchResults(albums: page, artists: nil, tracks: nil, playlists: nil)
    }
}

/// Scripted sitewide artist ranks.
actor FakeRanks: ArtistRanking {
    let ranks: [String: Int]
    private(set) var calls = 0
    private var failing = false
    init(_ ranks: [String: Int]) { self.ranks = ranks }
    func fail() { failing = true }
    func artistRanks() async throws -> [String: Int] {
        calls += 1
        if failing { throw DiscoveryError.network }
        return ranks
    }
}

@Suite struct SpotifyNewReleasesTests {
    struct Rig {
        let source: SpotifyNewReleases
        let search: PagedSearch
        let ranks: FakeRanks
        let clock: Clock
        let dir: URL
    }

    func rig(ranked: [String: Int]? = nil, dir: URL? = nil, clock: Clock = Clock(), search: PagedSearch = PagedSearch()) -> Rig {
        let ranks = FakeRanks(ranked ?? [:])
        let dir = dir ?? FileManager.default.temporaryDirectory.appendingPathComponent("snr-\(UUID().uuidString)")
        let source = SpotifyNewReleases(search: search, limiter: RequestLimiter(permits: 4),
                                        ranks: { ranked == nil ? nil : ranks }, cacheDirectory: dir, now: { clock.now })
        return Rig(source: source, search: search, ranks: ranks, clock: clock, dir: dir)
    }

    /// Ten albums per page: page at offset o holds albums o..<o+10 by "Artist n".
    static func page(_ offset: Int) -> [Album] {
        (offset..<offset + 10).map { DMake.album("\($0)", artist: "Artist \($0)") }
    }

    @Test func searchesTagNewForAlbums() async throws {
        let r = rig()
        await r.search.set(pages: [0: Self.page(0)])
        _ = try await r.source.albums()
        let call = try #require(await r.search.calls.first)
        #expect(call.q == "tag:new")
        #expect(call.types == [.album])
        #expect(call.offset == 0)
    }

    @Test func pagesAtMostTenTimesAndKeepsSixty() async throws {
        let r = rig()
        await r.search.set(pages: Dictionary(uniqueKeysWithValues: stride(from: 0, to: 200, by: 10).map { ($0, Self.page($0)) }),
                           alwaysNext: true)
        let out = try await r.source.albums()
        #expect(await r.search.offsets == Array(stride(from: 0, to: 100, by: 10)))
        #expect(out.count == 60)
        #expect(out.first?.id == "0")
    }

    @Test func stopsWhenThereIsNoNextPage() async throws {
        let r = rig()
        await r.search.set(pages: [0: Self.page(0), 10: Self.page(10)])
        let out = try await r.source.albums()
        #expect(await r.search.offsets == [0, 10])
        #expect(out.count == 20)
    }

    @Test func newReleasesRankedBySitewideArtists() async throws {
        let r = rig(ranked: [TitleNormalizer.normalize("Artist 3"): 3, TitleNormalizer.normalize("Artist 1"): 40])
        await r.search.set(pages: [0: Array(Self.page(0).prefix(5))])
        // 3 (rank 3) before 1 (rank 40) before the unranked 0, 2, 4 in Spotify order.
        #expect(try await r.source.albums().map(\.id) == ["3", "1", "0", "2", "4"])
    }

    @Test func noRanksKeepsSpotifyOrder() async throws {
        let r = rig(ranked: nil)
        await r.search.set(pages: [0: Array(Self.page(0).prefix(3))])
        #expect(try await r.source.albums().map(\.id) == ["0", "1", "2"])
        #expect(await r.ranks.calls == 0)
    }

    @Test func rankingFailureKeepsSpotifyOrder() async throws {
        let r = rig(ranked: [:])
        await r.ranks.fail()
        await r.search.set(pages: [0: Array(Self.page(0).prefix(3))])
        #expect(try await r.source.albums().map(\.id) == ["0", "1", "2"])
    }

    @Test func cancelledSearchThrowsCancellation() async {
        let r = rig()
        await r.search.set(pages: [0: Self.page(0)])
        await r.search.fail(at: [0], with: URLError(.cancelled))
        await #expect(throws: CancellationError.self) { try await r.source.albums() }
    }

    @Test func laterPageFailingIsPartialAndNotCached() async throws {
        let r = rig()
        await r.search.set(pages: [0: Self.page(0), 10: Self.page(10)])
        await r.search.fail(at: [10])
        await #expect(throws: DiscoveryError.partial(Self.page(0))) { try await r.source.albums() }
        _ = try? await r.source.albums()
        #expect(await r.search.offsets == [0, 10, 0, 10])
    }

    @Test func firstPageFailingIsANetworkError() async {
        let r = rig()
        await r.search.fail(at: [0])
        await #expect(throws: DiscoveryError.network) { try await r.source.albums() }
    }

    @Test func refreshesAtMostOnceADayAndSurvivesRelaunch() async throws {
        let clock = Clock()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("snrc-\(UUID().uuidString)")
        let r = rig(dir: dir, clock: clock)
        await r.search.set(pages: [0: Self.page(0)])
        let first = try await r.source.albums()
        clock.advance(days: 0.9)
        #expect(try await r.source.albums() == first)
        #expect(await r.search.calls.count == 1)

        let relaunched = rig(dir: dir, clock: clock)
        #expect(try await relaunched.source.albums() == first)
        #expect(await relaunched.search.calls.isEmpty)

        clock.advance(days: 0.2)
        _ = try await r.source.albums()
        #expect(await r.search.calls.count == 2)
    }

    static func typed(_ id: String, _ type: String) -> Album {
        Album(id: id, name: "Album \(id)", uri: "spotify:album:\(id)",
              artists: [ArtistRef(id: "ar\(id)", name: "Artist \(id)", uri: "spotify:artist:ar\(id)")],
              images: [], albumType: type)
    }

    @Test func keepsOnlyAlbumsNotSinglesOrCompilations() async throws {
        let r = rig()
        await r.search.set(pages: [0: [Self.typed("a", "album"), Self.typed("s", "single"),
                                       Self.typed("c", "compilation"), Self.typed("b", "ALBUM")]])
        #expect(try await r.source.albums().map(\.id) == ["a", "b"])
    }

    @Test func cachedListFromBeforeTheFilterDropsSingles() async throws {
        let clock = Clock()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("snr-\(UUID().uuidString)")
        // A list cached by an older build that kept singles.
        struct Cached: Codable { let storedAt: Date; let albums: [Album] }
        let old = Cached(storedAt: clock.now, albums: [Self.typed("a", "album"), Self.typed("s", "single")])
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(old).write(to: dir.appendingPathComponent("spotify-new-releases.json"))
        let r = rig(dir: dir, clock: clock)
        #expect(try await r.source.albums().map(\.id) == ["a"])
        #expect(await r.search.calls.isEmpty)
    }

    @Test func emptyResultIsNotCached() async throws {
        let r = rig()
        #expect(try await r.source.albums().isEmpty)
        _ = try await r.source.albums()
        #expect(await r.search.calls.count == 2)
    }
}

@Suite struct SitewideArtistRanksTests {
    func rig(dir: URL? = nil, clock: Clock = Clock(), status: Int = 200) throws -> (SitewideArtistRanks, Stub, Clock, URL) {
        let stub = Stub()
        let body = #"{"payload":{"artists":[{"artist_name":"Top Act","artist_mbid":"m1","listen_count":99},{"artist_name":"The Second","listen_count":50},{"artist_name":"top act","listen_count":1}]}}"#
        stub.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let lb = ListenBrainz(session: stub.session, throttle: PoliteThrottle(sleep: { _ in }), sleep: { _ in })
        let dir = dir ?? FileManager.default.temporaryDirectory.appendingPathComponent("sar-\(UUID().uuidString)")
        return (SitewideArtistRanks(listenBrainz: lb, cacheDirectory: dir, now: { clock.now }), stub, clock, dir)
    }

    @Test func rankedByNormalizedNameFirstWins() async throws {
        let (r, stub, _, _) = try rig()
        let ranks = try await r.artistRanks()
        #expect(ranks[TitleNormalizer.normalize("Top Act")] == 1)
        #expect(ranks[TitleNormalizer.normalize("The Second")] == 2)
        #expect(ranks.count == 2)
        let url = try #require(stub.requests.first?.url)
        #expect(url.path == "/1/stats/sitewide/artists")
        #expect(url.query?.contains("range=this_month") == true)
        #expect(url.query?.contains("count=1000") == true)
    }

    @Test func ranksCachedADay() async throws {
        let (r, stub, clock, dir) = try rig()
        _ = try await r.artistRanks()
        clock.advance(days: 0.9)
        _ = try await r.artistRanks()
        #expect(stub.requests.count == 1)
        // A relaunch reads the file.
        let (again, stub2, _, _) = try rig(dir: dir, clock: clock)
        _ = try await again.artistRanks()
        #expect(stub2.requests.isEmpty)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("lb-cache/sitewide-artists.json").path))
        clock.advance(days: 0.2)
        _ = try await r.artistRanks()
        #expect(stub.requests.count == 2)
    }

    @Test func failureServesStaleCacheOtherwiseThrows() async throws {
        let (r, _, clock, dir) = try rig()
        _ = try await r.artistRanks()
        clock.advance(days: 2)
        let (down, _, _, _) = try rig(dir: dir, clock: clock, status: 500)
        #expect(try await down.artistRanks().count == 2)
        let (empty, _, _, _) = try rig(status: 500)
        await #expect(throws: DiscoveryError.network) { try await empty.artistRanks() }
    }
}

@Suite struct LastFMKeyTrackerTests {
    @Test func defaultScopeFollowsKeyPresence() {
        var t = LastFMKeyTracker(hasKey: false)
        #expect(t.defaultScope == .you)
        #expect(t.update(hasKey: false) == nil)
        #expect(t.update(hasKey: true) == .everyone)
        #expect(t.update(hasKey: true) == nil)
        #expect(t.update(hasKey: false) == .you)
    }
}

@Suite struct CancellationTests {
    func cancelledSession() -> Stub {
        let stub = Stub()
        stub.handler = { _ in throw URLError(.cancelled) }
        return stub
    }

    @Test func cancelledLastFMCallThrowsCancellation() async {
        let lfm = LastFM(apiKey: "K", session: cancelledSession().session)
        await #expect(throws: CancellationError.self) { try await lfm.topTags(limit: 1) }
    }

    @Test func cancelledAppleCallThrowsCancellation() async {
        let apple = AppleNewReleases(session: cancelledSession().session)
        await #expect(throws: CancellationError.self) { try await apple.albums(country: "us") }
    }
}

@Suite struct ResolverOutcomeTests {
    func tmp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("rout-\(UUID().uuidString)") }
    static let q = #"album:"OK Computer" artist:"Radiohead""#
    static let item = ExternalAlbum(artist: "Radiohead", title: "OK Computer", releaseDate: nil, upc: nil)
    static let ghost = ExternalAlbum(artist: "Nobody", title: "Nothing", releaseDate: nil, upc: nil)

    @Test func resolveReportsFoundMissAndFailedDistinctly() async {
        let fake = FakeSearch()
        await fake.set(Self.q, Make.albums([Make.album("1", "OK Computer", artist: "Radiohead")]))
        let r = SpotifyResolver(search: fake, cacheDirectory: tmp())
        let out = await r.resolve([Self.item, Self.ghost], missTTL: nil)
        #expect(out.map(\.album?.id) == ["1", nil])
        #expect(out[1] == .miss)
        let failing = FakeSearch()
        await failing.setFailing(true)
        let r2 = SpotifyResolver(search: failing, cacheDirectory: tmp())
        #expect(await r2.resolve([Self.item], missTTL: nil) == [.failed])
    }

    @Test func shortMissTTLRetriesMissesAfterADay() async {
        let fake = FakeSearch()
        let clock = Clock()
        let r = SpotifyResolver(search: fake, cacheDirectory: tmp(), now: { clock.now })
        _ = await r.resolve([Self.ghost], missTTL: 86_400)
        clock.advance(days: 0.9)
        _ = await r.resolve([Self.ghost], missTTL: 86_400)
        #expect(await fake.queries.count == 1)
        clock.advance(days: 0.2)
        _ = await r.resolve([Self.ghost], missTTL: 86_400)
        #expect(await fake.queries.count == 2)
        // Elsewhere misses still last 7 days.
        clock.advance(days: 2)
        _ = await r.resolve([Self.ghost], missTTL: nil)
        #expect(await fake.queries.count == 2)
    }
}

@Suite struct LastFMListenerTests {
    @Test func artistInfoListenersAcceptStringOrNumber() async throws {
        let stub = Stub()
        stub.handler = { req in
            let artist = SpotifyAPITests.query(req)["artist"] ?? ""
            let listeners = artist == "Str" ? #""12345""# : "678"
            let body = #"{"artist":{"name":"\#(artist)","stats":{"listeners":\#(listeners),"playcount":"1"}}}"#
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let lfm = LastFM(apiKey: "K", session: stub.session)
        #expect(try await lfm.artistListeners("Str") == 12_345)
        #expect(try await lfm.artistListeners("Num") == 678)
        #expect(SpotifyAPITests.query(stub.requests[0])["method"] == "artist.getinfo")
    }
}
