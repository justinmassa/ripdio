import Foundation
import Testing
@testable import RIPdioKit

@Suite struct MusicBrainzLookupTests {
    static func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json",
                                                 subdirectory: "Fixtures/musicbrainz"))
        return try Data(contentsOf: url)
    }

    static let noWait = PoliteThrottle(sleep: { _ in })

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_800_000_000)
        func now() -> Date { lock.withLock { date } }
        func advance(_ s: TimeInterval) { lock.withLock { date = date.addingTimeInterval(s) } }
    }

    static func tmpDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("mb-test-\(UUID().uuidString)", isDirectory: true)
    }

    func rig(fixture name: String? = nil, body: String = "{\"artists\":[]}", status: Int = 200,
             dir: URL = MusicBrainzLookupTests.tmpDir(), clock: Clock = Clock()) throws
        -> (MusicBrainzLookup, Stub, Clock, URL) {
        let stub = Stub()
        let data = try name.map(Self.fixture) ?? Data(body.utf8)
        stub.handler = { req in (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, data) }
        let mb = MusicBrainzLookup(session: stub.session, throttle: Self.noWait, cacheDirectory: dir, now: { clock.now() })
        return (mb, stub, clock, dir)
    }

    @Test func artistQueryShape() async throws {
        let (mb, stub, _, _) = try rig(fixture: "artist-search-boards-of-canada")
        _ = try await mb.artistMBID("Boards of Canada")
        let req = try #require(stub.requests.first)
        #expect(req.httpMethod == "GET")
        #expect(req.url?.host == "musicbrainz.org")
        #expect(req.url?.path == "/ws/2/artist")
        let q = SpotifyAPITests.query(req)
        #expect(q["query"] == #"artist:"Boards of Canada""#)
        #expect(q["limit"] == "5")
        #expect(q["fmt"] == "json")
        let raw = req.url!.absoluteString
        #expect(raw.contains("%22Boards%20of%20Canada%22"))
        #expect(!raw.contains("\""))
        #expect(req.value(forHTTPHeaderField: "User-Agent") == RIPdioKit.userAgent)
    }

    @Test func queryEscapesAmpersandAndQuote() async throws {
        let (mb, stub, _, _) = try rig()
        _ = try await mb.artistMBID(#"Simon & "Garfunkel""#)
        let q = SpotifyAPITests.query(try #require(stub.requests.first))
        #expect(q["query"] == #"artist:"Simon & \"Garfunkel\"""#)
        #expect(q["limit"] == "5")
    }

    @Test func picksExactNormalizedName() async throws {
        let (mb, _, _, _) = try rig(fixture: "artist-search-boards-of-canada")
        let id = try await mb.artistMBID("boards of canada")
        #expect(id == "69158f97-4c07-4c4e-baf8-4e4ab1ed666e")
        let (mb2, _, _, _) = try rig(fixture: "artist-search-boards-of-canada")
        #expect(try await mb2.artistMBID("Boards of") == nil)
        let (mb3, _, _, _) = try rig(body: "{\"artists\":[]}")
        #expect(try await mb3.artistMBID("Nobody") == nil)
    }

    @Test func cachesHitsThirtyDays() async throws {
        let (mb, stub, clock, _) = try rig(fixture: "artist-search-boards-of-canada")
        #expect(try await mb.artistMBID("Boards of Canada") != nil)
        clock.advance(30 * 86400)
        #expect(try await mb.artistMBID("Boards of Canada") != nil)
        #expect(stub.requests.count == 1)
        clock.advance(1)
        #expect(try await mb.artistMBID("Boards of Canada") != nil)
        #expect(stub.requests.count == 2)
    }

    @Test func cachesMissesSevenDays() async throws {
        let (mb, stub, clock, _) = try rig(body: "{\"artists\":[]}")
        #expect(try await mb.artistMBID("Nobody") == nil)
        clock.advance(7 * 86400)
        #expect(try await mb.artistMBID("Nobody") == nil)
        #expect(stub.requests.count == 1)
        clock.advance(1)
        #expect(try await mb.artistMBID("Nobody") == nil)
        #expect(stub.requests.count == 2)
    }

    @Test func cachePersistsAcrossInstances() async throws {
        let dir = Self.tmpDir()
        let (mb, stub, clock, _) = try rig(fixture: "artist-search-boards-of-canada", dir: dir)
        _ = try await mb.artistMBID("Boards of Canada")
        #expect(stub.requests.count == 1)
        let stub2 = Stub()
        stub2.handler = { req in (HTTPURLResponse(url: req.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data()) }
        let mb2 = MusicBrainzLookup(session: stub2.session, throttle: Self.noWait, cacheDirectory: dir, now: { clock.now() })
        #expect(try await mb2.artistMBID("The Boards of Canada") == "69158f97-4c07-4c4e-baf8-4e4ab1ed666e")
        #expect(stub2.requests.isEmpty)
    }

    @Test func rememberedMBIDsNeedNoLookupAndPersist() async throws {
        let dir = Self.tmpDir()
        let (mb, stub, clock, _) = try rig(dir: dir)
        await mb.remember([("Nirvana", "5b11f4ce-a62d-471e-81fc-a69a8278c7da"), ("", "x"), ("Muse", "")])
        #expect(try await mb.artistMBID("nirvana") == "5b11f4ce-a62d-471e-81fc-a69a8278c7da")
        #expect(try await mb.artistMBID("Muse") == nil)   // blank MBIDs are ignored, so this does a real lookup
        #expect(stub.requests.count == 1)
        let mb2 = MusicBrainzLookup(session: stub.session, throttle: Self.noWait, cacheDirectory: dir, now: { clock.now() })
        #expect(try await mb2.artistMBID("Nirvana") == "5b11f4ce-a62d-471e-81fc-a69a8278c7da")
        #expect(stub.requests.count == 1)
    }

    @Test func failureNotCached() async throws {
        let (mb, stub, _, _) = try rig(body: "busy", status: 503)
        await #expect(throws: DiscoveryError.network) { try await mb.artistMBID("Boards of Canada") }
        stub.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
             try Self.fixture("artist-search-boards-of-canada"))
        }
        #expect(try await mb.artistMBID("Boards of Canada") != nil)
        #expect(stub.requests.count == 2)
    }

    @Test func genreQueryShape() async throws {
        let (mb, stub, _, _) = try rig(fixture: "release-group-search-tag-shoegaze")
        let out = try await mb.releaseGroups(tag: "shoegaze", limit: 100)
        let req = try #require(stub.requests.first)
        #expect(req.url?.path == "/ws/2/release-group")
        let q = SpotifyAPITests.query(req)
        #expect(q["query"] == #"tag:"shoegaze" AND primarytype:album AND status:official"#)
        #expect(q["limit"] == "100")
        #expect(q["fmt"] == "json")
        #expect(!out.isEmpty)
        #expect(out[0] == LBReleaseGroup(artist: "The Veldt", title: "Afrodisiac",
                                         mbid: "9af6e1c8-3dda-3c7b-8854-74c0f903978e"))
    }

    @Test func genreSearchFailureThrowsNetwork() async throws {
        let (mb, _, _, _) = try rig(body: "x", status: 503)
        await #expect(throws: DiscoveryError.network) { try await mb.releaseGroups(tag: "jazz", limit: 10) }
    }

    @Test func genresAreThirtyUnique() {
        let all = BrowseGenres.all
        #expect(all.count == 30)
        #expect(Set(all).count == 30)
        #expect(all.allSatisfy { !$0.isEmpty && $0 == $0.lowercased() })
    }
}
