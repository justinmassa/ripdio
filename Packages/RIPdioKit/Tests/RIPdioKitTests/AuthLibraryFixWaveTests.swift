import Foundation
import Testing
@testable import RIPdioKit

// MARK: - I2 and T3: SpotifyAuth

@Suite(.serialized) struct SpotifyAuthFixWaveTests {
    private func makeAuth() -> (SpotifyAuth, KeychainStore, Stub) {
        let stub = Stub()
        let kc = KeychainStore(service: "app.ripdio.tests.\(UUID().uuidString)")
        return (SpotifyAuth(clientID: "cid123", keychain: kc, session: stub.session), kc, stub)
    }

    private static func response(_ url: URL?, _ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: url ?? URL(string: "https://accounts.spotify.com/api/token")!,
                        statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    /// A revoked refresh token is tried once; later calls fail at once instead of asking
    /// accounts.spotify.com again every poll.
    @Test(arguments: [400, 401])
    func rejectedRefreshIsNotRetriedUntilANewSignIn(status: Int) async throws {
        let (auth, kc, stub) = makeAuth()
        try kc.set("dead", for: .spotifyRefreshToken)
        defer { kc.deleteItem() }
        stub.handler = { req in (Self.response(req.url, status), Data(#"{"error":"invalid_grant"}"#.utf8)) }
        for _ in 0..<3 {
            await #expect(throws: SpotifyAuthError.refreshFailed(status: status)) { _ = try await auth.accessToken() }
        }
        #expect(stub.requests.count == 1)
        // A sign-in stores a different refresh token: that one is tried.
        try kc.set("fresh", for: .spotifyRefreshToken)
        stub.handler = { req in
            (Self.response(req.url, 200), Data(#"{"access_token":"a2","expires_in":3600}"#.utf8))
        }
        #expect(try await auth.accessToken() == "a2")
        #expect(stub.requests.count == 2)
    }

    @Test func serverTroubleAtTheTokenEndpointIsRetriedLater() async throws {
        let (auth, kc, stub) = makeAuth()
        try kc.set("r1", for: .spotifyRefreshToken)
        defer { kc.deleteItem() }
        stub.handler = { req in (Self.response(req.url, 503), Data()) }
        await #expect(throws: SpotifyAuthError.refreshFailed(status: 503)) { _ = try await auth.accessToken() }
        await #expect(throws: SpotifyAuthError.refreshFailed(status: 503)) { _ = try await auth.accessToken() }
        #expect(stub.requests.count == 2)
    }

    /// T3: a refresh that lands after sign-out never writes its rotated token back.
    @Test func signOutDuringARefreshKeepsTheUserSignedOut() async throws {
        let (auth, kc, stub) = makeAuth()
        try kc.set("r1", for: .spotifyRefreshToken)
        defer { kc.deleteItem() }
        let gate = DispatchSemaphore(value: 0)
        stub.handler = { req in
            gate.wait()
            return (Self.response(req.url, 200),
                    Data(#"{"access_token":"a","expires_in":3600,"refresh_token":"r2"}"#.utf8))
        }
        let pending = Task { try await auth.accessToken() }
        for _ in 0..<500 where stub.requests.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        #expect(stub.requests.count == 1)
        await auth.signOut()
        gate.signal()
        await #expect(throws: (any Error).self) { _ = try await pending.value }
        #expect(kc.get(.spotifyRefreshToken) == nil)
        await #expect(throws: SpotifyAuthError.notSignedIn) { _ = try await auth.accessToken() }
    }
}

// MARK: - I6: SpotifyAPI's no-wait switch

@Suite struct SpotifyAPIFailFastTests {
    @Test func failFastThrowsRateLimitedWithoutSleeping() async throws {
        let stub = Stub()
        let sleeps = SleepLog()
        let api = SpotifyAPI(tokens: FakeTokens(), session: stub.session, sleep: { sleeps.record($0) })
        stub.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "5"])!, Data())
        }
        await #expect(throws: SpotifyError.rateLimited(retryAfter: 5, quotaExceeded: false)) {
            try await SpotifyAPI.$failFastOnRateLimit.withValue(true) { try await api.pause(deviceID: "d") }
        }
        #expect(sleeps.waits.isEmpty)
        #expect(stub.requests.count == 1)
        // Without the switch (library loads, discovery) the one automatic wait still happens.
        await #expect(throws: SpotifyError.rateLimited(retryAfter: 5, quotaExceeded: false)) {
            try await api.pause(deviceID: "d")
        }
        #expect(sleeps.waits == [5])
    }

    @Test func transportCallsCarryTheDeviceID() async throws {
        let stub = Stub()
        let api = SpotifyAPI(tokens: FakeTokens(), session: stub.session, sleep: { _ in })
        stub.handler = { req in (HTTPURLResponse(url: req.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!, Data()) }
        try await api.pause(deviceID: "dev1")
        try await api.resume(deviceID: "dev1")
        try await api.seek(ms: 5, deviceID: "dev1")
        try await api.volume(percent: 30, deviceID: "dev1")
        try await api.pause(deviceID: nil)
        let ids = stub.requests.map { req in
            URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "device_id" }?.value
        }
        #expect(ids == ["dev1", "dev1", "dev1", "dev1", nil])
    }
}

// MARK: - I3: library loads report failures

private actor FailingLibraryAPI: LibraryAPI {
    var albumError: Error?
    var tracksError: Error?
    var albumPagesBeforeError = 0
    func set(albums: Error?, tracks: Error?, afterPages: Int = 0) {
        albumError = albums; tracksError = tracks; albumPagesBeforeError = afterPages
    }

    func savedAlbums(offset: Int) async throws -> Page<SavedAlbum> {
        if let albumError, offset / 2 >= albumPagesBeforeError { throw albumError }
        let a = try SpotifyAPI.decoder.decode(SavedAlbum.self, from: Data("""
        {"added_at":"2014-01-01T00:00:00Z","album":{"id":"a\(offset)","name":"A\(offset)","uri":"spotify:album:a\(offset)",
         "release_date":"2014","total_tracks":1,"album_type":"album","images":[],"artists":[]}}
        """.utf8))
        let b = try SpotifyAPI.decoder.decode(SavedAlbum.self, from: Data("""
        {"added_at":"2014-01-01T00:00:00Z","album":{"id":"b\(offset)","name":"B\(offset)","uri":"spotify:album:b\(offset)",
         "release_date":"2014","total_tracks":1,"album_type":"album","images":[],"artists":[]}}
        """.utf8))
        return Page(items: [a, b], next: offset < 6 ? URL(string: "https://x/next") : nil, total: 8)
    }
    func savedTracks(offset: Int) async throws -> Page<SavedTrack> {
        if let tracksError { throw tracksError }
        return Page(items: [], next: nil, total: 0)
    }
    func followedArtists(after: String?) async throws -> Page<Artist> { Page(items: [], next: nil, total: 0) }
    func myPlaylists(offset: Int) async throws -> Page<Playlist> { Page(items: [], next: nil, total: 0) }
    func setSaved(_ uris: [String], saved: Bool) async throws {}
    func isSaved(_ uris: [String]) async throws -> [Bool] { uris.map { _ in false } }
}

@MainActor @Suite struct LibraryLoadErrorTests {
    @Test func forbiddenSaysUserManagement() async {
        let api = FailingLibraryAPI()
        await api.set(albums: SpotifyError.forbidden(reason: nil), tracks: nil)
        let s = LibraryStore(api: api)
        await s.refresh()
        #expect(s.loadError == UserFacingError(SpotifyError.forbidden(reason: nil)))
        #expect(s.loadError?.action == .spotifySetup)
    }

    @Test func rateLimitMidLoadKeepsWhatLoadedAndSaysSo() async {
        let api = FailingLibraryAPI()
        await api.set(albums: SpotifyError.rateLimited(retryAfter: 40, quotaExceeded: false), tracks: nil, afterPages: 2)
        let s = LibraryStore(api: api)
        await s.refresh()
        #expect(s.albums.count == 4)
        #expect(s.loadError?.message == "Spotify is busy. Trying again in a moment.")
    }

    @Test func unknownFailureUsesLibraryCopy() async {
        let api = FailingLibraryAPI()
        await api.set(albums: nil, tracks: SpotifyError.server(500))
        let s = LibraryStore(api: api)
        await s.refresh()
        // Not a connection problem, so it never says "Check your connection" (owner polish).
        #expect(s.loadError?.message == "Spotify had a problem on its side loading your library. RIPdio tries again at the next sync.")
    }

    @Test func revokedSignInSaysSignInAgain() async {
        let api = FailingLibraryAPI()
        await api.set(albums: SpotifyAuthError.refreshFailed(status: 400), tracks: SpotifyAuthError.refreshFailed(status: 400))
        let s = LibraryStore(api: api)
        await s.refresh()
        #expect(s.loadError?.message == "Sign in to Spotify again.")
    }

    @Test func aCleanRefreshClearsTheError() async {
        let api = FailingLibraryAPI()
        await api.set(albums: SpotifyError.server(500), tracks: nil)
        let s = LibraryStore(api: api)
        await s.refresh()
        #expect(s.loadError != nil)
        await api.set(albums: nil, tracks: nil)
        await s.refresh()
        #expect(s.loadError == nil)
        #expect(s.albums.count == 8)
    }

    @Test func cancellationIsNotReported() async {
        let api = FailingLibraryAPI()
        await api.set(albums: CancellationError(), tracks: URLError(.cancelled))
        let s = LibraryStore(api: api)
        await s.refresh()
        #expect(s.loadError == nil)
    }

    @Test func resetClearsTheError() async {
        let api = FailingLibraryAPI()
        await api.set(albums: SpotifyError.server(500), tracks: nil)
        let s = LibraryStore(api: api)
        await s.refresh()
        s.reset()
        #expect(s.loadError == nil)
    }
}
