import Foundation
import Testing
@testable import RIPdioKit

@Suite struct ListenBrainzStationSourceTests {
    static let radiohead = "a74b1b7f-71a5-4011-9441-d0b5e4122711"
    static let noWait = PoliteThrottle(sleep: { _ in })

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_800_000_000)
        func now() -> Date { lock.withLock { date } }
        func advance(_ s: TimeInterval) { lock.withLock { date = date.addingTimeInterval(s) } }
    }

    struct Rig {
        let source: ListenBrainzStationSource
        let stub: Stub
        let clock: Clock
        let dir: URL
        func count(host: String) -> Int { stub.requests.filter { $0.url?.host == host }.count }
    }

    /// One stub answering all three hosts. `mbArtists` is the MusicBrainz search answer; the others are fixtures.
    func rig(token: String? = "T", mbArtists: String? = nil, labsStatus: Int = 200, topStatus: Int = 200,
             dir: URL = FileManager.default.temporaryDirectory.appendingPathComponent("lb-src-\(UUID().uuidString)"),
             clock: Clock = Clock()) throws -> Rig {
        let mb = mbArtists ?? "{\"artists\":[{\"id\":\"\(Self.radiohead)\",\"name\":\"Radiohead\"}]}"
        let labs = try ListenBrainzTests.fixture("similar-artists-labs")
        let top = try ListenBrainzTests.fixture("top-recordings-for-artist")
        let stub = Stub()
        stub.handler = { req in
            func ok(_ code: Int, _ d: Data) -> (HTTPURLResponse, Data) {
                (HTTPURLResponse(url: req.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, d)
            }
            switch req.url?.host {
            case "musicbrainz.org": return ok(200, Data(mb.utf8))
            case "labs.api.listenbrainz.org": return ok(labsStatus, labs)
            default: return ok(topStatus, top)
            }
        }
        let lb = ListenBrainz(token: token, session: stub.session, throttle: Self.noWait, sleep: { _ in })
        let lookup = MusicBrainzLookup(session: stub.session, throttle: Self.noWait, cacheDirectory: dir,
                                       now: { clock.now() })
        let source = ListenBrainzStationSource(listenBrainz: lb, artists: lookup, cacheDirectory: dir,
                                               now: { clock.now() })
        return Rig(source: source, stub: stub, clock: clock, dir: dir)
    }

    @Test func seedNameResolvedOnceThenCached() async throws {
        let r = try rig()
        _ = try await r.source.similarArtistNames("Radiohead", limit: 5)
        _ = try await r.source.similarArtistNames("Radiohead", limit: 5)
        _ = try await r.source.topTrackNames("Radiohead", limit: 5)
        #expect(r.count(host: "musicbrainz.org") == 1)
    }

    @Test func similarFromLabsMapsNames() async throws {
        let r = try rig()
        let names = try await r.source.similarArtistNames("Radiohead", limit: 2)
        #expect(names == ["Nirvana", "Red Hot Chili Peppers"])
        #expect(r.count(host: "labs.api.listenbrainz.org") == 1)
    }

    @Test func similarListIsCachedForSevenDays() async throws {
        let r = try rig()
        _ = try await r.source.similarArtistNames("Radiohead", limit: 5)
        r.clock.advance(6 * 86400)
        _ = try await r.source.similarArtistNames("Radiohead", limit: 5)
        #expect(r.count(host: "labs.api.listenbrainz.org") == 1)
        r.clock.advance(2 * 86400)
        _ = try await r.source.similarArtistNames("Radiohead", limit: 5)
        #expect(r.count(host: "labs.api.listenbrainz.org") == 2)
    }

    @Test func cacheSurvivesANewSourceOnTheSameDirectory() async throws {
        let r = try rig()
        _ = try await r.source.similarArtistNames("Radiohead", limit: 5)
        _ = try await r.source.topTrackNames("Radiohead", limit: 5)
        let r2 = try rig(dir: r.dir, clock: r.clock)
        _ = try await r2.source.similarArtistNames("Radiohead", limit: 5)
        _ = try await r2.source.topTrackNames("Radiohead", limit: 5)
        #expect(r2.stub.requests.isEmpty)
    }

    @Test func similarArtistMBIDsSeedTheMBIDCache() async throws {
        let r = try rig()
        _ = try await r.source.similarArtistNames("Radiohead", limit: 5)
        let lookup = MusicBrainzLookup(session: r.stub.session, throttle: Self.noWait, cacheDirectory: r.dir,
                                       now: { r.clock.now() })
        let before = r.count(host: "musicbrainz.org")
        #expect(try await lookup.artistMBID("Nirvana") == "5b11f4ce-a62d-471e-81fc-a69a8278c7da")
        #expect(r.count(host: "musicbrainz.org") == before)
    }

    @Test func topTracksFromPopularity() async throws {
        let r = try rig()
        #expect(try await r.source.topTrackNames("Radiohead", limit: 5) == ["Creep", "Karma Police"])
        #expect(try await r.source.topTrackNames("Radiohead", limit: 1) == ["Creep"])
        #expect(r.count(host: "api.listenbrainz.org") == 1)
    }

    @Test func unknownArtistGivesEmpty() async throws {
        let r = try rig(mbArtists: "{\"artists\":[]}")
        #expect(try await r.source.similarArtistNames("Nobody", limit: 5) == [])
        #expect(try await r.source.topTrackNames("Nobody", limit: 5) == [])
        #expect(r.count(host: "labs.api.listenbrainz.org") == 0)
        #expect(r.count(host: "api.listenbrainz.org") == 0)
    }

    @Test func labsDownGivesEmptyAndIsNotCached() async throws {
        let r = try rig(labsStatus: 503)
        #expect(try await r.source.similarArtistNames("Radiohead", limit: 5) == [])
        #expect(try await r.source.similarArtistNames("Radiohead", limit: 5) == [])
        #expect(r.count(host: "labs.api.listenbrainz.org") == 2)
    }

    @Test func noTokenTopTracksGiveEmptyWithoutThrowing() async throws {
        let r = try rig(token: nil, topStatus: 401)
        #expect(try await r.source.topTrackNames("Radiohead", limit: 5) == [])
        #expect(try await r.source.topTrackNames("Muse", limit: 5) == [])
        #expect(r.count(host: "api.listenbrainz.org") == 0)   // no token: never asked, not even a lookup
        #expect(r.count(host: "musicbrainz.org") == 0)
        // Similar artists are public and still work.
        #expect(try await r.source.similarArtistNames("Radiohead", limit: 2).count == 2)
    }

    @Test func cancellationIsRethrown() async throws {
        let r = try rig()
        let task = Task { () -> [String] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await r.source.similarArtistNames("Radiohead", limit: 5)
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func coldBatchWithNoTokenStaysWithinTheRequestBudget() async throws {
        let r = try rig(token: nil, topStatus: 401)
        let cat = CountingCatalog(Dictionary(uniqueKeysWithValues:
            ["Radiohead", "Nirvana", "Red Hot Chili Peppers", "Muse"].map { a in
                (a, (0..<4).map { StationTrack(uri: "spotify:track:\(a)|c\($0)", artist: a) })
            }))
        let resolver = FakeStationResolver()
        let source = r.source
        let b = StationBuilder(similarity: { source }, resolver: resolver, catalog: cat,
                               library: { StationLibrary(artists: [], tracks: []) }, rng: SeededRNG(2))
        let uris = try await b.nextBatch(for: StationSeed(kind: .artist(name: "Radiohead"), adventurousness: 0.5),
                                         size: 10, exclude: [])
        #expect(!uris.isEmpty)
        #expect(r.count(host: "musicbrainz.org") == 1)
        #expect(r.count(host: "api.listenbrainz.org") == 0)
        #expect(r.count(host: "musicbrainz.org") + r.count(host: "labs.api.listenbrainz.org")
                + r.count(host: "api.listenbrainz.org") <= 5)   // one MusicBrainz call plus three or four ListenBrainz calls
        #expect(Set(cat.asked).count <= StationBuilder.catalogArtistsPerBatch)
        #expect(resolver.calls.isEmpty)
    }
}
