import Foundation
import Testing
@testable import RIPdioKit

actor FakeTokens: SpotifyTokenProviding {
    private(set) var invalidations = 0
    private var generation = 1
    func accessToken() async throws -> String { "tok\(generation)" }
    func invalidateAccessToken() async { invalidations += 1; generation += 1 }
}

/// Records the waits the API asked for instead of sleeping.
final class SleepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _waits: [Int] = []
    var waits: [Int] { lock.withLock { _waits } }
    func record(_ s: Int) { lock.withLock { _waits.append(s) } }
}

@Suite struct SpotifyAPITests {
    struct Rig {
        let api: SpotifyAPI
        let stub: Stub
        let tokens: FakeTokens
        let sleeps: SleepLog
    }

    func rig() -> Rig {
        let stub = Stub()
        let tokens = FakeTokens()
        let sleeps = SleepLog()
        let api = SpotifyAPI(tokens: tokens, session: stub.session,
                             sleep: { sleeps.record($0) })
        return Rig(api: api, stub: stub, tokens: tokens, sleeps: sleeps)
    }

    static func ok(_ req: URLRequest, _ status: Int = 200, headers: [String: String]? = nil) -> HTTPURLResponse {
        HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
    }

    static func errorBody(_ status: Int, _ reason: String?, _ message: String = "m") -> Data {
        let r = reason.map { #","reason":"\#($0)""# } ?? ""
        return Data(#"{"error":{"status":\#(status),"message":"\#(message)"\#(r)}}"#.utf8)
    }

    static func query(_ req: URLRequest) -> [String: String] {
        let items = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    static func fixture(_ name: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name)")
        return try Data(contentsOf: url)
    }

    static let emptyPage = Data(#"{"items":[],"next":null,"total":0}"#.utf8)

    // MARK: search / request shape

    @Test func searchSendsLimit10AndBearer() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req), Data(#"{"albums":{"items":[],"next":null,"total":0}}"#.utf8)) }
        let res = try await r.api.search("daft punk", types: [.album, .artist], offset: 20)
        let req = r.stub.requests[0]
        let q = Self.query(req)
        #expect(req.url?.path == "/v1/search")
        #expect(q["limit"] == "10")
        #expect(q["offset"] == "20")
        #expect(q["q"] == "daft punk")
        #expect(q["type"] == "album,artist")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer tok1")
        #expect(res.albums?.items.isEmpty == true)
        #expect(res.artists == nil)
    }

    @Test func searchToleratesNullPlaylistEntries() async throws {
        let r = rig()
        r.stub.handler = { req in
            (Self.ok(req), Data(#"{"playlists":{"items":[null,{"id":"p1","name":"Mix","uri":"spotify:playlist:p1","owner":{"id":"u","display_name":"U"},"collaborative":false,"images":null,"snapshot_id":"s","items":{"total":3}}],"next":null,"total":2}}"#.utf8))
        }
        let res = try await r.api.search("mix", types: [.playlist], offset: 0)
        #expect(res.playlists?.items.count == 1)
        #expect(res.playlists?.items[0].trackCount == 3)
        #expect(res.playlists?.items[0].images.isEmpty == true)
    }

    // MARK: errors and retries

    @Test func rateLimitedRetriesOnceThenThrows() async throws {
        let r = rig()
        r.stub.handler = { req in
            (Self.ok(req, 429, headers: ["Retry-After": "2"]), Self.errorBody(429, "RATE_LIMITED"))
        }
        await #expect(throws: SpotifyError.rateLimited(retryAfter: 2, quotaExceeded: false)) {
            _ = try await r.api.search("x", types: [.track], offset: 0)
        }
        #expect(r.stub.requests.count == 2)
        #expect(r.sleeps.waits == [2])
    }

    /// The daily allowance is spent: no retry, and nothing more is sent until the reset time.
    @Test func quotaExceededThrowsAtOnceAndHoldsLaterRequests() async throws {
        let r = rig()
        r.stub.handler = { req in
            (Self.ok(req, 429, headers: ["Retry-After": "84490"]), Self.errorBody(429, "QUOTA_EXCEEDED"))
        }
        await #expect(throws: SpotifyError.rateLimited(retryAfter: 84490, quotaExceeded: true)) {
            _ = try await r.api.search("x", types: [.track], offset: 0)
        }
        #expect(r.stub.requests.count == 1)
        #expect(r.sleeps.waits.isEmpty)
        await #expect(throws: SpotifyError.self) {
            _ = try await r.api.search("y", types: [.track], offset: 0)
        }
        #expect(r.stub.requests.count == 1)   // held on the Mac, never sent
        #expect(r.api.quota.exhaustedUntil != nil)
        #expect(r.api.quota.requestsToday == 1)
        // Other endpoints keep going: Spotify's cap is per endpoint.
        r.stub.handler = { req in (Self.ok(req, 200), Data(#"{"id":"u","display_name":"U"}"#.utf8)) }
        _ = try await r.api.me()
        #expect(r.stub.requests.count == 2)
    }

    @Test func endpointKeysFoldSpotifyIDs() {
        #expect(SpotifyQuota.endpoint("/albums/1OjG4rVJguph3dmrpLZ5M3/tracks") == "/albums/{id}/tracks")
        #expect(SpotifyQuota.endpoint("/me/player") == "/me/player")
    }

    @Test func rateLimitedWithoutQuotaReason() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req, 429, headers: ["Retry-After": "1"]), Data()) }
        await #expect(throws: SpotifyError.rateLimited(retryAfter: 1, quotaExceeded: false)) {
            _ = try await r.api.me()
        }
    }

    @Test func rateLimitedThenSucceeds() async throws {
        let r = rig()
        let n = Counter()
        r.stub.handler = { req in
            if n.next() == 1 { return (Self.ok(req, 429, headers: ["Retry-After": "3"]), Data()) }
            return (Self.ok(req), Data(#"{"id":"me1","display_name":"Me"}"#.utf8))
        }
        let me = try await r.api.me()
        #expect(me.id == "me1")
        #expect(r.sleeps.waits == [3])
    }

    @Test func hugeRetryAfterIsNotSlept() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req, 429, headers: ["Retry-After": "3600"]), Data()) }
        await #expect(throws: SpotifyError.rateLimited(retryAfter: 3600, quotaExceeded: false)) {
            _ = try await r.api.me()
        }
        #expect(r.stub.requests.count == 1)
        #expect(r.sleeps.waits.isEmpty)
    }

    @Test func unauthorizedRefreshesOnceAndRetries() async throws {
        let r = rig()
        let n = Counter()
        r.stub.handler = { req in
            if n.next() == 1 { return (Self.ok(req, 401), Self.errorBody(401, nil)) }
            return (Self.ok(req), Data(#"{"id":"me1"}"#.utf8))
        }
        _ = try await r.api.me()
        #expect(await r.tokens.invalidations == 1)
        #expect(r.stub.requests.count == 2)
        #expect(r.stub.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer tok1")
        #expect(r.stub.requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer tok2")
    }

    @Test func unauthorizedTwiceThrows() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req, 401), Self.errorBody(401, nil)) }
        await #expect(throws: SpotifyError.unauthorized) { _ = try await r.api.me() }
        #expect(await r.tokens.invalidations == 1)
        #expect(r.stub.requests.count == 2)
    }

    @Test func premiumRequired() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req, 403), Self.errorBody(403, "PREMIUM_REQUIRED")) }
        await #expect(throws: SpotifyError.premiumRequired) { try await r.api.pause() }
    }

    /// A developer app whose owner has no Premium is refused with wording that never says
    /// "premium required" (review: spotify-library 2): it names the owner's account, not User
    /// Management. Any other 403 that mentions Premium is the user's own account.
    @Test func ownerWithoutPremiumIsItsOwnError() async throws {
        let r = rig()
        r.stub.handler = { req in
            (Self.ok(req, 403), Self.errorBody(403, nil, "Active premium subscription required for the owner of the app."))
        }
        await #expect(throws: SpotifyError.appOwnerPremiumRequired) { _ = try await r.api.me() }
        r.stub.handler = { req in (Self.ok(req, 403), Self.errorBody(403, nil, "This feature needs a Premium account")) }
        await #expect(throws: SpotifyError.premiumRequired) { try await r.api.pause() }
    }

    @Test func forbiddenKeepsReason() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req, 403), Self.errorBody(403, "SOMETHING_ELSE")) }
        await #expect(throws: SpotifyError.forbidden(reason: "SOMETHING_ELSE")) { _ = try await r.api.me() }
    }

    @Test func noActiveDevice() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req, 404), Self.errorBody(404, "NO_ACTIVE_DEVICE")) }
        await #expect(throws: SpotifyError.noActiveDevice) {
            try await r.api.play(deviceID: nil, contextURI: "spotify:album:a", offsetURI: nil, uris: nil, positionMs: nil)
        }
        #expect(r.stub.requests[0].url?.path == "/v1/me/player/play")
    }

    @Test func plainNotFound() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req, 404), Self.errorBody(404, nil)) }
        await #expect(throws: SpotifyError.notFound) { _ = try await r.api.album(id: "nope") }
    }

    @Test func serverError() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req, 503), Data()) }
        await #expect(throws: SpotifyError.server(503)) { _ = try await r.api.me() }
    }

    @Test func badJSONIsDecodingError() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req), Data(#"{"nope":1}"#.utf8)) }
        do { _ = try await r.api.me(); Issue.record("expected throw") }
        catch SpotifyError.decoding { } catch { Issue.record("wrong error \(error)") }
    }

    // MARK: player

    @Test func playbackState204IsNil() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req, 204), Data()) }
        #expect(try await r.api.playbackState() == nil)
    }

    @Test func playbackStateDecodes() async throws {
        let r = rig()
        r.stub.handler = { req in
            (Self.ok(req), Data(#"{"device":{"id":"d1","name":"Mac","type":"Computer","is_active":true},"is_playing":true,"progress_ms":1234,"shuffle_state":true,"repeat_state":"context","context":{"uri":"spotify:album:a","type":"album"},"item":{"id":"t1","name":"Song","uri":"spotify:track:t1","duration_ms":1000,"track_number":2,"explicit":false,"artists":[{"id":"a","name":"A","uri":"spotify:artist:a"}]}}"#.utf8))
        }
        let s = try #require(try await r.api.playbackState())
        #expect(s.isPlaying && s.shuffle && s.repeatMode == .context)
        #expect(s.progressMs == 1234)
        #expect(s.device?.name == "Mac" && s.device?.isActive == true)
        #expect(s.item?.name == "Song" && s.context?.uri == "spotify:album:a")
    }

    @Test func playBodyAndQuery() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req, 204), Data()) }
        try await r.api.play(deviceID: "d1", contextURI: "spotify:album:a", offsetURI: "spotify:track:t", uris: nil, positionMs: 500)
        let req = r.stub.requests[0]
        #expect(req.httpMethod == "PUT")
        #expect(Self.query(req)["device_id"] == "d1")
        let body = try JSONSerialization.jsonObject(with: StubURLProtocol.body(of: req)) as? [String: Any]
        #expect(body?["context_uri"] as? String == "spotify:album:a")
        #expect((body?["offset"] as? [String: Any])?["uri"] as? String == "spotify:track:t")
        #expect(body?["position_ms"] as? Int == 500)
    }

    @Test func playerControlRoutes() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req, 204), Data()) }
        try await r.api.resume()
        try await r.api.next()
        try await r.api.previous()
        try await r.api.seek(ms: 4200)
        try await r.api.volume(percent: 30)
        try await r.api.setShuffle(true)
        try await r.api.setRepeat(.track)
        try await r.api.transfer(to: "dev9", play: true)
        let reqs = r.stub.requests
        let sig = reqs.map { "\($0.httpMethod ?? "") \($0.url!.path)" }
        #expect(sig == ["PUT /v1/me/player/play", "POST /v1/me/player/next", "POST /v1/me/player/previous",
                        "PUT /v1/me/player/seek", "PUT /v1/me/player/volume", "PUT /v1/me/player/shuffle",
                        "PUT /v1/me/player/repeat", "PUT /v1/me/player"])
        #expect(Self.query(reqs[3])["position_ms"] == "4200")
        #expect(Self.query(reqs[4])["volume_percent"] == "30")
        #expect(Self.query(reqs[5])["state"] == "true")
        #expect(Self.query(reqs[6])["state"] == "track")
        let body = try JSONSerialization.jsonObject(with: StubURLProtocol.body(of: reqs[7])) as? [String: Any]
        #expect(body?["device_ids"] as? [String] == ["dev9"])
        #expect(body?["play"] as? Bool == true)
    }

    // MARK: library

    @Test func savedAlbumsDecodesFixture() async throws {
        let r = rig()
        let data = try Self.fixture("saved_albums.json")
        r.stub.handler = { req in (Self.ok(req), data) }
        let page = try await r.api.savedAlbums(offset: 0)
        #expect(page.total == 2 && page.items.count == 2 && page.next == nil)
        let a = page.items[0].album
        #expect(a.name == "Hand Written One" && a.upc == "00602547000001")
        #expect(a.artists.first?.name == "Artist One")
        #expect(a.totalTracks == 11 && a.albumType == "album" && a.releaseDate == "2014-05-27")
        #expect(a.images.count == 2 && a.images[0].width == 640)
        #expect(page.items[1].album.upc == nil)
        #expect(page.items[1].album.artists.count == 2)
        let q = Self.query(r.stub.requests[0])
        #expect(r.stub.requests[0].url?.path == "/v1/me/albums")
        #expect(q["offset"] == "0" && q["limit"] == "50")
    }

    @Test func setSavedUsesLibraryEndpointWithQuery() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req), Data()) }
        try await r.api.setSaved(["spotify:album:a", "spotify:track:t"], saved: true)
        try await r.api.setSaved(["spotify:album:a"], saved: false)
        let put = r.stub.requests[0], del = r.stub.requests[1]
        #expect(put.httpMethod == "PUT" && del.httpMethod == "DELETE")
        #expect(put.url?.path == "/v1/me/library")
        #expect(Self.query(put)["uris"] == "spotify:album:a,spotify:track:t")
        #expect(Self.query(del)["uris"] == "spotify:album:a")
        #expect(StubURLProtocol.body(of: put).isEmpty && StubURLProtocol.body(of: del).isEmpty)
    }

    @Test func setSavedChunksAt40() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req), Data()) }
        try await r.api.setSaved((0..<85).map { "spotify:track:\($0)" }, saved: true)
        #expect(r.stub.requests.count == 3)
    }

    @Test func isSavedDecodesBools() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req), Data("[true,false]".utf8)) }
        let out = try await r.api.isSaved(["spotify:album:a", "spotify:album:b"])
        #expect(out == [true, false])
        let req = r.stub.requests[0]
        #expect(req.url?.path == "/v1/me/library/contains")
        #expect(Self.query(req)["uris"] == "spotify:album:a,spotify:album:b")
    }

    @Test func followedArtistsDecodesCursor() async throws {
        let r = rig()
        r.stub.handler = { req in
            (Self.ok(req), Data(#"{"artists":{"items":[{"id":"a1","name":"A","uri":"spotify:artist:a1","images":[]}],"next":"https://api.spotify.com/v1/me/following?type=artist&after=a1","total":9,"cursors":{"after":"a1"}}}"#.utf8))
        }
        let page = try await r.api.followedArtists(after: nil)
        #expect(page.items.map(\.id) == ["a1"])
        #expect(page.total == 9 && page.cursorAfter == "a1" && page.next != nil)
        #expect(Self.query(r.stub.requests[0])["type"] == "artist")
    }

    // MARK: playlists

    @Test func createPlaylistPosts() async throws {
        let r = rig()
        r.stub.handler = { req in
            (Self.ok(req, 201), Data(#"{"id":"p9","name":"New","uri":"spotify:playlist:p9","owner":{"id":"u1","display_name":"Me"},"collaborative":false,"images":[],"snapshot_id":"s1","items":{"total":0}}"#.utf8))
        }
        let p = try await r.api.createPlaylist(name: "New", description: "d", isPublic: false)
        let req = r.stub.requests[0]
        #expect(req.httpMethod == "POST" && req.url?.path == "/v1/me/playlists")
        let body = try JSONSerialization.jsonObject(with: StubURLProtocol.body(of: req)) as? [String: Any]
        #expect(body?["name"] as? String == "New" && body?["public"] as? Bool == false)
        #expect(p.id == "p9" && p.ownerID == "u1" && p.ownerName == "Me" && p.snapshotID == "s1" && p.trackCount == 0)
    }

    @Test func playlistItemsPathAndDecode() async throws {
        let r = rig()
        r.stub.handler = { req in
            (Self.ok(req), Data(#"{"items":[{"added_at":"2026-01-01T00:00:00Z","item":{"id":"t1","name":"S","uri":"spotify:track:t1","duration_ms":1,"track_number":1,"explicit":true,"artists":[]}},{"added_at":null,"item":null}],"next":null,"total":2}"#.utf8))
        }
        let page = try await r.api.playlistItems(id: "p1", offset: 100)
        #expect(r.stub.requests[0].url?.path == "/v1/playlists/p1/items")
        #expect(Self.query(r.stub.requests[0])["offset"] == "100")
        #expect(page.items[0].track?.explicit == true)
        #expect(page.items[1].track == nil)
    }

    @Test func playlistMutations() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req, 201), Data(#"{"snapshot_id":"snap2"}"#.utf8)) }
        let s1 = try await r.api.addItems(playlistID: "p1", uris: ["spotify:track:t"], position: 0)
        let s2 = try await r.api.removeItems(playlistID: "p1", uris: ["spotify:track:t"], snapshotID: "snap2")
        let s3 = try await r.api.reorder(playlistID: "p1", rangeStart: 2, insertBefore: 0, snapshotID: "snap2")
        #expect([s1, s2, s3] == ["snap2", "snap2", "snap2"])
        let reqs = r.stub.requests
        #expect(reqs.map { $0.httpMethod ?? "" } == ["POST", "DELETE", "PUT"])
        #expect(reqs.allSatisfy { $0.url?.path == "/v1/playlists/p1/items" })
        let add = try JSONSerialization.jsonObject(with: StubURLProtocol.body(of: reqs[0])) as? [String: Any]
        #expect(add?["position"] as? Int == 0 && add?["uris"] as? [String] == ["spotify:track:t"])
        let rem = try JSONSerialization.jsonObject(with: StubURLProtocol.body(of: reqs[1])) as? [String: Any]
        #expect((rem?["items"] as? [[String: String]])?.first?["uri"] == "spotify:track:t")
        #expect(rem?["snapshot_id"] as? String == "snap2")
        let re = try JSONSerialization.jsonObject(with: StubURLProtocol.body(of: reqs[2])) as? [String: Any]
        #expect(re?["range_start"] as? Int == 2 && re?["insert_before"] as? Int == 0)
    }

    // MARK: catalog / user

    @Test func artistAlbumsGroupsAndTop() async throws {
        let r = rig()
        r.stub.handler = { req in (Self.ok(req), Self.emptyPage) }
        _ = try await r.api.artistAlbums(id: "ar1", groups: [.album, .single], offset: 0)
        _ = try await r.api.topTracks(range: .shortTerm)
        _ = try await r.api.topArtists(range: .longTerm)
        let reqs = r.stub.requests
        #expect(Self.query(reqs[0])["include_groups"] == "album,single")
        // Development Mode caps this endpoint at 10 a page; a larger limit is refused (F73).
        #expect(Self.query(reqs[0])["limit"] == "10")
        #expect(reqs[0].url?.path == "/v1/artists/ar1/albums")
        #expect(reqs[1].url?.path == "/v1/me/top/tracks" && Self.query(reqs[1])["time_range"] == "short_term")
        #expect(reqs[2].url?.path == "/v1/me/top/artists" && Self.query(reqs[2])["time_range"] == "long_term")
    }

    @Test func recentlyPlayedDecodes() async throws {
        let r = rig()
        r.stub.handler = { req in
            (Self.ok(req), Data(#"{"items":[{"played_at":"2026-12-01T10:00:00Z","track":{"id":"t1","name":"S","uri":"spotify:track:t1","duration_ms":1,"track_number":1,"explicit":false,"artists":[]},"context":null}]}"#.utf8))
        }
        let h = try await r.api.recentlyPlayed(limit: 50)
        #expect(h.count == 1 && h[0].track.id == "t1")
        #expect(Self.query(r.stub.requests[0])["limit"] == "50")
    }

    @Test func albumUPCAndAlbumRefDecode() throws {
        let json = Data(#"{"id":"t1","name":"S","uri":"spotify:track:t1","duration_ms":1,"track_number":1,"explicit":false,"is_playable":true,"artists":[],"album":{"id":"a","name":"Al","uri":"spotify:album:a","images":[]}}"#.utf8)
        let t = try SpotifyAPI.decoder.decode(Track.self, from: json)
        #expect(t.album?.name == "Al" && t.isPlayable == true)
    }

    @Test func modelsRoundTrip() throws {
        let data = try Self.fixture("saved_albums.json")
        let page = try SpotifyAPI.decoder.decode(Page<SavedAlbum>.self, from: data)
        let enc = JSONEncoder(); enc.keyEncodingStrategy = .convertToSnakeCase
        let again = try SpotifyAPI.decoder.decode(Page<SavedAlbum>.self, from: try enc.encode(page))
        #expect(again.items[0].album.upc == "00602547000001")
        #expect(again.items.count == 2)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.withLock { n += 1; return n } }
}

@Suite struct PaginationTests {
    @Test func allPagesWalksUntilNoNext() async throws {
        let calls = Counter()
        let all: [Int] = try await allPages { offset in
            _ = calls.next()
            let more = offset < 4
            return Page(items: [offset, offset + 1], next: more ? URL(string: "https://x/next") : nil, total: 6)
        }
        #expect(all == [0, 1, 2, 3, 4, 5])
        #expect(calls.next() == 4)  // 3 fetches + this call
    }

    @Test func fanOutKeepsOrderAndCapsConcurrency() async throws {
        let gate = ConcurrencyGauge()
        let out = try await FanOut.map(Array(0..<12), limit: 4) { i in
            await gate.enter()
            try await Task.sleep(for: .milliseconds(5))
            await gate.leave()
            return i * 2
        }
        #expect(out == (0..<12).map { $0 * 2 })
        #expect(await gate.peak <= 4)
        #expect(await gate.peak >= 2)
    }
}

actor ConcurrencyGauge {
    private var current = 0
    private(set) var peak = 0
    func enter() { current += 1; peak = max(peak, current) }
    func leave() { current -= 1 }
}
