import Foundation
import Testing
@testable import RIPdioKit

@Suite struct ListenBrainzTests {
    static func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json",
                                                 subdirectory: "Fixtures/listenbrainz"))
        return try Data(contentsOf: url)
    }

    static let noWait = PoliteThrottle(sleep: { _ in })

    func rig(token: String? = nil, status: Int = 200, headers: [String: String]? = nil,
             fixture name: String? = nil, body: String = "{}") throws -> (ListenBrainz, Stub) {
        let stub = Stub()
        let data = try name.map(Self.fixture) ?? Data(body.utf8)
        stub.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: headers)!, data)
        }
        return (ListenBrainz(token: token, session: stub.session, throttle: Self.noWait, sleep: { _ in }), stub)
    }

    @Test func userAgentIsSent() async throws {
        let (lb, stub) = try rig(fixture: "listen-count")
        _ = try await lb.listenCount(user: "rob")
        let (lb2, stub2) = try rig(fixture: "recording-metadata")
        _ = try await lb2.recordingAlbums(["x"])
        for req in stub.requests + stub2.requests {
            let ua = try #require(req.value(forHTTPHeaderField: "User-Agent"))
            #expect(ua == RIPdioKit.userAgent)
            #expect(ua.range(of: #"^RIPdio/\d+\.\d+\.\d+ \( https://github.com/justinmassa/ripdio \)$"#, options: .regularExpression) != nil)
        }
        #expect(stub.requests.count + stub2.requests.count == 2)
    }

    @Test func tokenGoesInHeaderOnly() async throws {
        let (lb, stub) = try rig(token: "T0K", fixture: "listen-count")
        _ = try await lb.listenCount(user: "rob")
        let req = try #require(stub.requests.first)
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Token T0K")
        #expect(!req.url!.absoluteString.contains("T0K"))
        let (anon, stub2) = try rig(fixture: "listen-count")
        _ = try await anon.listenCount(user: "rob")
        #expect(stub2.requests.first?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func tokenIsNotSentToLabs() async throws {
        let (lb, stub) = try rig(token: "T0K", fixture: "similar-artists-labs")
        _ = try await lb.similarArtists(artistMBID: "a74b1b7f-71a5-4011-9441-d0b5e4122711", limit: 5)
        #expect(stub.requests.first?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func userTopArtistsParses() async throws {
        let (lb, stub) = try rig(fixture: "user-artists")
        let out = try await lb.userTopArtists(user: "rob", range: .thisMonth, count: 25)
        #expect(out.count == 3)
        #expect(out[0] == LBArtist(name: "Wax Tailor", mbid: "c24b47a1-2f52-44f3-a3c6-374dca844731", listenCount: 4298))
        let req = try #require(stub.requests.first)
        #expect(req.url?.path == "/1/stats/user/rob/artists")
        let q = SpotifyAPITests.query(req)
        #expect(q["range"] == "this_month")
        #expect(q["count"] == "25")
    }

    @Test func userTopReleaseGroupsParses() async throws {
        let (lb, _) = try rig(fixture: "user-release-groups")
        let out = try await lb.userTopReleaseGroups(user: "rob", range: .allTime, count: 3)
        #expect(out.first == LBReleaseGroup(artist: "Pretty Lights", title: "Filling Up the City Skies",
                                            mbid: "9470253b-7102-398b-bda0-f010e92c9955", listenCount: 1699))
    }

    @Test func sitewideParses() async throws {
        let (lb, stub) = try rig(fixture: "sitewide-artists")
        let a = try await lb.sitewideTopArtists(range: .thisWeek, count: 3)
        #expect(a.first?.name == "BTS")
        #expect(stub.requests[0].url?.path == "/1/stats/sitewide/artists")
        let (lb2, stub2) = try rig(fixture: "sitewide-release-groups")
        let g = try await lb2.sitewideTopReleaseGroups(range: .thisWeek, count: 3, offset: 6)
        #expect(g.first?.title == "ARIRANG")
        #expect(SpotifyAPITests.query(stub2.requests[0])["offset"] == "6")
    }

    @Test func recentListensParses() async throws {
        let (lb, stub) = try rig(fixture: "recent-listens")
        let out = try await lb.recentListens(user: "rob", count: 3)
        #expect(out.count == 3)
        #expect(out[0].artist == "Röyksopp")
        #expect(out[0].listenedAt == Date(timeIntervalSince1970: 1771414109))
        #expect(SpotifyAPITests.query(stub.requests[0])["count"] == "3")
    }

    @Test func noContentIsNotReady() async throws {
        let (lb, _) = try rig(status: 204)
        await #expect(throws: DiscoveryError.listenBrainzNotReady) {
            _ = try await lb.userTopArtists(user: "rob", range: .thisMonth, count: 5)
        }
    }

    @Test func unknownUser() async throws {
        let (lb, _) = try rig(status: 404, body: #"{"code":404,"error":"Cannot find user"}"#)
        await #expect(throws: DiscoveryError.listenBrainzUnknownUser) { _ = try await lb.listenCount(user: "nobody") }
    }

    @Test func usernameIsPathEscaped() async throws {
        let (lb, stub) = try rig(fixture: "listen-count")
        _ = try await lb.listenCount(user: "a b/c")
        let url = try #require(stub.requests.first?.url)
        #expect(url.absoluteString.contains("/1/user/a%20b%2Fc/listen-count"))
    }

    @Test func cfRecommendationsPage() async throws {
        let (lb, stub) = try rig(fixture: "cf-recommendations")
        let page = try await lb.cfRecommendations(user: "rob", count: 3, offset: 0)
        #expect(page.mbids.first == "5b44c236-cbb0-4e54-a8b1-c344b76e1b8f")
        #expect(page.mbids.count == 3)
        #expect(page.total == 1000)
        #expect(stub.requests[0].url?.path == "/1/cf/recommendation/user/rob/recording")
    }

    @Test func recordingAlbumsPostsBatch() async throws {
        let (lb, stub) = try rig(fixture: "recording-metadata")
        let ids = ["5b44c236-cbb0-4e54-a8b1-c344b76e1b8f", "72d364a2-3cfc-432d-8430-1b45efb99bca"]
        let out = try await lb.recordingAlbums(ids)
        let req = try #require(stub.requests.first)
        #expect(req.httpMethod == "POST")
        let body = try #require(JSONSerialization.jsonObject(with: StubURLProtocol.body(of: req)) as? [String: Any])
        #expect(body["recording_mbids"] as? [String] == ids)
        #expect(body["inc"] as? String == "artist release")
        #expect(out[ids[0]] == LBAlbumRef(artist: "Tycho", title: "Awake",
                                          releaseGroupMBID: "b4eab0c5-3d27-411f-b2b7-a03a30ced66b"))
    }

    /// An MBID ListenBrainz doesn't know comes back as null; the rest of the batch still counts.
    @Test func recordingAlbumsToleratesNullEntries() async throws {
        let body = #"{"known": {"artist": {"name": "Tycho"}, "release": {"name": "Awake", "release_group_mbid": "g1"}}, "unknown": null, "bare": {}}"#
        let (lb, _) = try rig(body: body)
        let out = try await lb.recordingAlbums(["known", "unknown", "bare"])
        #expect(out == ["known": LBAlbumRef(artist: "Tycho", title: "Awake", releaseGroupMBID: "g1")])
    }

    @Test func similarArtistsUsesLabsJSON() async throws {
        let (lb, stub) = try rig(fixture: "similar-artists-labs")
        let out = try await lb.similarArtists(artistMBID: "a74b1b7f-71a5-4011-9441-d0b5e4122711", limit: 2)
        let req = try #require(stub.requests.first)
        #expect(req.url?.host == "labs.api.listenbrainz.org")
        #expect(req.url?.path == "/similar-artists/json")
        let q = SpotifyAPITests.query(req)
        #expect(q["artist_mbids"] == "a74b1b7f-71a5-4011-9441-d0b5e4122711")
        #expect(q["algorithm"] == ListenBrainz.similarArtistsAlgorithm)
        #expect(out.count == 2)
        #expect(out[0].name == "Nirvana")
        #expect(out[0].mbid == "5b11f4ce-a62d-471e-81fc-a69a8278c7da")
    }

    @Test func topRecordingsMapsNames() async throws {
        let (lb, stub) = try rig(token: "T0K", fixture: "top-recordings-for-artist")
        let out = try await lb.topRecordings(artistMBID: "a74b1b7f-71a5-4011-9441-d0b5e4122711")
        #expect(out[0].title == "Creep")
        #expect(out[0].artist == "Radiohead")
        #expect(out[0].release == "Pablo Honey")
        #expect(stub.requests[0].url?.path == "/1/popularity/top-recordings-for-artist/a74b1b7f-71a5-4011-9441-d0b5e4122711")
    }

    @Test func topRecordingsWithoutTokenIsMissing() async throws {
        let (lb, _) = try rig(status: 401, body: #"{"code":401,"error":"need token"}"#)
        await #expect(throws: DiscoveryError.listenBrainzMissing) {
            _ = try await lb.topRecordings(artistMBID: "a74b1b7f-71a5-4011-9441-d0b5e4122711")
        }
    }

    @Test func releaseGroupPopularity() async throws {
        let (lb, stub) = try rig(fixture: "popularity-release-group")
        let ids = ["9470253b-7102-398b-bda0-f010e92c9955", "00000000-0000-4000-8000-000000000000"]
        let out = try await lb.releaseGroupPopularity(ids)
        #expect(stub.requests[0].httpMethod == "POST")
        let body = try #require(JSONSerialization.jsonObject(with: StubURLProtocol.body(of: stub.requests[0])) as? [String: Any])
        #expect(body["release_group_mbids"] as? [String] == ids)
        #expect(out == ["9470253b-7102-398b-bda0-f010e92c9955": 42497])  // the null count is dropped
    }

    @Test func rateLimitedRetriesOnce() async throws {
        let stub = Stub()
        let ok = try Self.fixture("listen-count")
        stub.handler = { req in
            let n = stub.requests.count
            if n == 1 {
                return (HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil,
                                        headerFields: ["X-RateLimit-Reset-In": "1"])!, Data())
            }
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, ok)
        }
        let slept = LBSleepLog()
        let lb = ListenBrainz(session: stub.session, throttle: Self.noWait, sleep: { slept.add($0) })
        #expect(try await lb.listenCount(user: "rob") == 220287)
        #expect(stub.requests.count == 2)
        #expect(slept.values == [1])

        let stub2 = Stub()
        stub2.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil,
                             headerFields: ["X-RateLimit-Reset-In": "1"])!, Data())
        }
        let lb2 = ListenBrainz(session: stub2.session, throttle: Self.noWait, sleep: { _ in })
        await #expect(throws: DiscoveryError.serviceBusy(.listenBrainz)) { _ = try await lb2.listenCount(user: "rob") }
        #expect(stub2.requests.count == 2)
    }

    @Test func otherErrorsAreNetwork() async throws {
        let (lb, _) = try rig(status: 500)
        await #expect(throws: DiscoveryError.serviceBusy(.listenBrainz)) { _ = try await lb.sitewideTopArtists(range: .thisWeek, count: 1) }
        let (lb2, _) = try rig(status: 404)  // not user-scoped
        await #expect(throws: DiscoveryError.network) { _ = try await lb2.sitewideTopArtists(range: .thisWeek, count: 1) }
    }

    @Test func throttleSpacesCalls() async throws {
        let slept = LBSleepLog()
        let throttle = PoliteThrottle(sleep: { slept.add($0) })
        let (_, stub) = try rig(fixture: "listen-count")
        let lb = ListenBrainz(session: stub.session, throttle: throttle, sleep: { _ in })
        _ = try await lb.listenCount(user: "rob")
        _ = try await lb.listenCount(user: "rob")
        #expect(slept.values.count == 1)
        let s = try #require(slept.values.first)
        #expect(s > 0.5 && s <= 1.0)
    }

    @Test func validateToken() async throws {
        let (lb, stub) = try rig(fixture: "validate-token-valid")
        #expect(try await lb.validateToken("GOOD") == "example_user")
        #expect(stub.requests[0].value(forHTTPHeaderField: "Authorization") == "Token GOOD")
        #expect(!stub.requests[0].url!.absoluteString.contains("GOOD"))
        let (lb2, _) = try rig(fixture: "validate-token-invalid")
        #expect(try await lb2.validateToken("BAD") == nil)
    }
}

/// Collects the seconds a fake sleep was asked to wait.
final class LBSleepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _v: [Double] = []
    var values: [Double] { lock.withLock { _v } }
    func add(_ x: Double) { lock.withLock { _v.append(x) } }
}
