import Foundation
import Testing
@testable import RIPdioKit

@Suite struct MusicBrainzNewReleasesTests {
    struct Rig {
        let mb: MusicBrainzNewReleases
        let stub: Stub
        let waits: WaitLog
        let clock: Clock
        let dir: URL
        let lastFM: FakeLastFM
    }

    /// Clock starts 2027-01-15 08:00 UTC, so "this week" is 2027-01-08 onward.
    func rig(lastFM hasKey: Bool = false, resolver: FakeResolver? = nil, dir: URL? = nil,
             clock: Clock = Clock(), pages: @escaping @Sendable (Int) -> String = { _ in Self.page([]) }) -> Rig {
        let stub = Stub()
        stub.handler = { req in
            let offset = Int(SpotifyAPITests.query(req)["offset"] ?? "0") ?? 0
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(pages(offset).utf8))
        }
        let waits = WaitLog()
        let lfm = FakeLastFM()
        let dir = dir ?? FileManager.default.temporaryDirectory.appendingPathComponent("mb-\(UUID().uuidString)")
        let mb = MusicBrainzNewReleases(session: stub.session,
                                        throttle: MusicBrainzThrottle(sleep: { waits.record($0) }),
                                        listeners: { hasKey ? lfm : nil },
                                        resolver: resolver ?? Self.resolveAll,
                                        cacheDirectory: dir, now: { clock.now })
        return Rig(mb: mb, stub: stub, waits: waits, clock: clock, dir: dir, lastFM: lfm)
    }

    /// Resolves every "Artist N|Title N" pair to album "N".
    static let resolveAll = FakeResolver(known: Dictionary(uniqueKeysWithValues: (0..<300).map {
        ("Artist \($0)|Title \($0)", DMake.album("\($0)", artist: "Artist \($0)"))
    }))

    /// A release in release-group `rg<group ?? n>`, credited to "Artist n" (plus a guest when `guest`).
    static func group(_ n: Int, score: Int = 100, date: String = "2027-01-10", group: Int? = nil, guest: Bool = false) -> String {
        let extra = guest ? #",{"name":"Guest","joinphrase":"","artist":{"id":"g","name":"Guest"}}"# : ""
        let join = guest ? " & " : ""
        return #"{"id":"r\#(n)","score":\#(score),"title":"Title \#(n)","status":"Official","date":"\#(date)","artist-credit":[{"name":"Artist \#(n)","joinphrase":"\#(join)","artist":{"id":"a\#(n)","name":"Artist \#(n)"}}\#(extra)],"release-group":{"id":"rg\#(group ?? n)","primary-type":"Album"}}"#
    }

    static func page(_ releases: [String], count: Int? = nil) -> String {
        #"{"created":"2027-01-15T08:00:00.000Z","count":\#(count ?? releases.count),"offset":0,"releases":[\#(releases.joined(separator: ","))]}"#
    }

    // MARK: Query

    @Test func queryStringIsExact() async throws {
        let r = rig()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let since = try #require(cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 23)))
        _ = try await r.mb.albums(since: since)
        let req = try #require(r.stub.requests.first)
        #expect(req.url?.absoluteString ==
            "https://musicbrainz.org/ws/2/release/?query=date%3A%5B2026-11-28%20TO%202027-01-15%5D%20AND%20primarytype%3Aalbum%20AND%20status%3Aofficial&fmt=json&limit=100&offset=0")
        #expect(req.value(forHTTPHeaderField: "User-Agent") == MusicBrainz.userAgent)
        #expect(MusicBrainz.userAgent == "RIPdio/\(RIPdioKit.version) ( https://github.com/ripdio )")
    }

    @Test func pagingStopsAtFivePages() async throws {
        let r = rig { offset in Self.page((offset..<offset + 100).map { Self.group($0) }, count: 10_000) }
        let out = try await r.mb.albums(since: Date(timeIntervalSince1970: 0))
        #expect(r.stub.requests.count == 5)
        #expect(SpotifyAPITests.query(r.stub.requests[4])["offset"] == "400")
        #expect(out.count == 500)
        #expect(out.first == ExternalAlbum(artist: "Artist 0", title: "Title 0",
                                           releaseDate: out.first?.releaseDate, upc: nil))
    }

    @Test func deduplicatesByReleaseGroupAndUsesFirstArtistCredit() async throws {
        let r = rig { _ in Self.page([Self.group(1, guest: true), Self.group(2, group: 1), Self.group(3)]) }
        let out = try await r.mb.albums(since: Date(timeIntervalSince1970: 0))
        #expect(out.map(\.title) == ["Title 1", "Title 3"])
        #expect(out.first?.artist == "Artist 1")
    }

    @Test func pagingStopsWhenResultsRunOut() async throws {
        let r = rig { offset in Self.page(offset == 0 ? (0..<40).map { Self.group($0) } : [], count: 40) }
        let out = try await r.mb.albums(since: Date(timeIntervalSince1970: 0))
        #expect(r.stub.requests.count == 1)
        #expect(out.count == 40)
    }

    @Test func keepsOnlyFullDatesInRange() async throws {
        let r = rig { _ in Self.page([Self.group(1, date: "2027"), Self.group(2, date: "2027-01"),
                                      Self.group(3, date: "2205-09-19"), Self.group(4, date: "2027-01-14"),
                                      Self.group(5, date: "2026-12-01"), Self.group(6, date: "2027-01-08")]) }
        let since = r.clock.now.addingTimeInterval(-7 * 86_400)
        let out = try await r.mb.albums(since: since)
        #expect(out.map(\.title) == ["Title 4", "Title 6"])
    }

    @Test func cancelledRequestThrowsCancellation() async {
        let stub = Stub()
        stub.handler = { _ in throw URLError(.cancelled) }
        let mb = MusicBrainzNewReleases(session: stub.session, throttle: MusicBrainzThrottle(sleep: { _ in }),
                                        resolver: Self.resolveAll,
                                        cacheDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("mbx-\(UUID().uuidString)"))
        await #expect(throws: CancellationError.self) { try await mb.albums(since: .distantPast) }
    }

    @Test func resolutionFailuresAreNotCachedAndReportPartial() async throws {
        let clock = Clock()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mbf-\(UUID().uuidString)")
        let flaky = FakeResolver(known: ["Artist 1|Title 1": DMake.album("1", artist: "Artist 1")],
                                 failing: ["Artist 2|Title 2"])
        let r = rig(resolver: flaky, dir: dir, clock: clock) { _ in Self.page([Self.group(1), Self.group(2)]) }
        await #expect(throws: DiscoveryError.partial([DMake.album("1", artist: "Artist 1")])) { try await r.mb.outThisWeek() }
        _ = try? await r.mb.outThisWeek()
        #expect(r.stub.requests.count == 2)
        #expect(flaky.missTTLs.allSatisfy { $0 == 86_400 })
    }

    // MARK: Throttle

    @Test func throttleIsSharedWithBlurArtSource() async throws {
        let waits = WaitLog()
        let throttle = MusicBrainzThrottle(sleep: { waits.record($0) })
        let stub = Stub()
        stub.handler = { req in
            let body = #"{"releases":[],"results":[],"count":0}"#
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mbt-\(UUID().uuidString)")
        let blur = BlurArtSource(session: stub.session, cache: ArtCache(directory: dir, session: stub.session),
                                 throttle: throttle)
        let mb = MusicBrainzNewReleases(session: stub.session, throttle: throttle, resolver: Self.resolveAll,
                                        cacheDirectory: dir)
        _ = await blur.blurSource(upc: "123", artist: "A", album: "B")
        _ = try await mb.albums(since: Date(timeIntervalSince1970: 0))
        #expect(waits.waits.count == 1)
        #expect(waits.waits.allSatisfy { $0 > 0 && $0 <= 1 })
    }

    // MARK: Ranking

    @Test func rankingPrefersHigherListenerCounts() async throws {
        let r = rig(lastFM: true) { _ in Self.page([Self.group(1), Self.group(2), Self.group(3)]) }
        await r.lastFM.set(listeners: ["Artist 1": 10, "Artist 2": 5_000])
        let out = try await r.mb.outThisWeek()
        #expect(out.map(\.id) == ["2", "1", "3"])
    }

    @Test func withoutLastFMKeyKeepsMusicBrainzScoreOrder() async throws {
        let r = rig(lastFM: false) { _ in
            Self.page([Self.group(1, score: 80), Self.group(2, score: 100), Self.group(3, score: 95)])
        }
        let out = try await r.mb.outThisWeek()
        #expect(out.map(\.id) == ["2", "3", "1"])
        #expect(await r.lastFM.listenerLookups.isEmpty)
    }

    @Test func listenerLookupsAreCappedAndCached() async throws {
        let clock = Clock()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mbl-\(UUID().uuidString)")
        let r = rig(lastFM: true, dir: dir, clock: clock) { offset in
            Self.page((offset..<min(offset + 100, 150)).map { Self.group($0) }, count: 150)
        }
        _ = try await r.mb.outThisWeek()
        #expect(await r.lastFM.listenerLookups.count == 100)
        // A day later the list refreshes; the 100 known counts come from the 7-day cache.
        clock.advance(days: 1.1)
        _ = try await r.mb.outThisWeek()
        let total = await r.lastFM.listenerLookups.count
        #expect(total == 150, "lookups \(total), requests \(r.stub.requests.count)")
    }

    @Test func unresolvedItemsAreDroppedAndTopSixtyKept() async throws {
        let some = FakeResolver(known: ["Artist 2|Title 2": DMake.album("2", artist: "Artist 2")])
        let r = rig(resolver: some) { _ in Self.page([Self.group(1), Self.group(2), Self.group(3)]) }
        #expect(try await r.mb.outThisWeek().map(\.id) == ["2"])

        let many = rig { offset in Self.page((offset..<offset + 100).map { Self.group($0) }, count: 200) }
        #expect(try await many.mb.outThisWeek().count == 60)
    }

    // MARK: Daily cache

    @Test func refreshesAtMostOnceADayAndSurvivesRelaunch() async throws {
        let clock = Clock()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-\(UUID().uuidString)")
        let pages: @Sendable (Int) -> String = { _ in Self.page([Self.group(1), Self.group(2)]) }
        let r = rig(dir: dir, clock: clock, pages: pages)
        let first = try await r.mb.outThisWeek()
        #expect(r.stub.requests.count == 1)
        clock.advance(days: 0.9)
        #expect(try await r.mb.outThisWeek() == first)
        #expect(r.stub.requests.count == 1)

        let relaunched = rig(dir: dir, clock: clock, pages: pages)
        #expect(try await relaunched.mb.outThisWeek() == first)
        #expect(relaunched.stub.requests.isEmpty)

        clock.advance(days: 0.2)
        _ = try await r.mb.outThisWeek()
        #expect(r.stub.requests.count == 2)
    }

    @Test func emptyResultIsNotCached() async throws {
        let clock = Clock()
        let r = rig(clock: clock) { _ in Self.page([]) }
        #expect(try await r.mb.outThisWeek().isEmpty)
        _ = try await r.mb.outThisWeek()
        #expect(r.stub.requests.count == 2)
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
