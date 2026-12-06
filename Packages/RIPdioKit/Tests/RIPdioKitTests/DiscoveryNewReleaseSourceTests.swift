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

@Suite struct SpotifyNewReleasesTests {
    struct Rig {
        let source: SpotifyNewReleases
        let search: PagedSearch
        let lastFM: FakeLastFM
        let clock: Clock
        let dir: URL
    }

    func rig(lastFM hasKey: Bool = false, dir: URL? = nil, clock: Clock = Clock(), search: PagedSearch = PagedSearch()) -> Rig {
        let lfm = FakeLastFM()
        let dir = dir ?? FileManager.default.temporaryDirectory.appendingPathComponent("snr-\(UUID().uuidString)")
        let source = SpotifyNewReleases(search: search, limiter: RequestLimiter(permits: 4),
                                        listeners: { hasKey ? lfm : nil }, cacheDirectory: dir, now: { clock.now })
        return Rig(source: source, search: search, lastFM: lfm, clock: clock, dir: dir)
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

    @Test func ranksByListenersWithALastFMKey() async throws {
        let r = rig(lastFM: true)
        await r.search.set(pages: [0: Array(Self.page(0).prefix(3))])
        await r.lastFM.set(listeners: ["Artist 0": 10, "Artist 2": 9_000])
        #expect(try await r.source.albums().map(\.id) == ["2", "0", "1"])
    }

    @Test func keepsSpotifyOrderWithoutAKey() async throws {
        let r = rig(lastFM: false)
        await r.search.set(pages: [0: Array(Self.page(0).prefix(3))])
        #expect(try await r.source.albums().map(\.id) == ["0", "1", "2"])
        #expect(await r.lastFM.listenerLookups.isEmpty)
    }

    @Test func listenerLookupsAreCappedAndCachedForAWeek() async throws {
        let clock = Clock()
        let r = rig(lastFM: true, clock: clock)
        await r.search.set(pages: Dictionary(uniqueKeysWithValues: stride(from: 0, to: 100, by: 10).map { ($0, Self.page($0)) }),
                           alwaysNext: true)
        _ = try await r.source.albums()
        #expect(await r.lastFM.listenerLookups.count == 100)
        clock.advance(days: 1.1)
        _ = try await r.source.albums()
        #expect(await r.lastFM.listenerLookups.count == 100)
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
