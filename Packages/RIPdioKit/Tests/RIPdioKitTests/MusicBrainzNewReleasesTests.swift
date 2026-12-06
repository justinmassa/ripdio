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

    static func group(_ n: Int, score: Int = 100, date: String = "2027-01-10") -> String {
        #"{"id":"rg\#(n)","score":\#(score),"title":"Title \#(n)","first-release-date":"\#(date)","primary-type":"Album","artist-credit":[{"name":"Artist \#(n)","joinphrase":"","artist":{"id":"a\#(n)","name":"Artist \#(n)"}}]}"#
    }

    static func page(_ groups: [String], count: Int? = nil) -> String {
        #"{"created":"2027-01-15T08:00:00.000Z","count":\#(count ?? groups.count),"offset":0,"release-groups":[\#(groups.joined(separator: ","))]}"#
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
            "https://musicbrainz.org/ws/2/release-group/?query=firstreleasedate%3A%5B2026-11-28%20TO%20%2A%5D%20AND%20primarytype%3Aalbum%20AND%20status%3Aofficial&fmt=json&limit=100&offset=0")
        #expect(req.value(forHTTPHeaderField: "User-Agent") == MusicBrainz.userAgent)
        #expect(MusicBrainz.userAgent == "RIPdio/\(RIPdioKit.version) ( https://github.com/ripdio )")
    }

    @Test func pagingStopsAtLimit() async throws {
        let r = rig { offset in Self.page((offset..<offset + 100).map { Self.group($0) }, count: 1_000) }
        let out = try await r.mb.albums(since: Date(timeIntervalSince1970: 0), limit: 200)
        #expect(r.stub.requests.count == 2)
        #expect(SpotifyAPITests.query(r.stub.requests[1])["offset"] == "100")
        #expect(out.count == 200)
        #expect(out.first == ExternalAlbum(artist: "Artist 0", title: "Title 0",
                                           releaseDate: out.first?.releaseDate, upc: nil))
    }

    @Test func pagingStopsWhenResultsRunOut() async throws {
        let r = rig { offset in Self.page(offset == 0 ? (0..<40).map { Self.group($0) } : [], count: 40) }
        let out = try await r.mb.albums(since: Date(timeIntervalSince1970: 0))
        #expect(r.stub.requests.count == 1)
        #expect(out.count == 40)
    }

    @Test func dropsPartialAndFutureDatesAndJoinsArtistCredits() async throws {
        let duo = #"{"id":"d","score":100,"title":"Duet","first-release-date":"2027-01-12","artist-credit":[{"name":"One","joinphrase":" & "},{"name":"Two","joinphrase":""}]}"#
        let r = rig { _ in Self.page([Self.group(1, date: "2027"), Self.group(2, date: "2027-01"),
                                      Self.group(3, date: "2205-09-19"), Self.group(4, date: "2027-01-14"), duo]) }
        let since = r.clock.now.addingTimeInterval(-7 * 86_400)
        let out = try await r.mb.albums(since: since)
        #expect(out.map(\.title) == ["Title 4", "Duet"])
        #expect(out.last?.artist == "One & Two")
    }

    // MARK: Throttle

    @Test func throttleIsSharedWithBlurArtSource() async throws {
        let waits = WaitLog()
        let throttle = MusicBrainzThrottle(sleep: { waits.record($0) })
        let stub = Stub()
        stub.handler = { req in
            let body = req.url?.path.contains("release-group") == true ? Self.page([]) : #"{"releases":[],"results":[]}"#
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
