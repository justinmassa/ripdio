import Foundation
import Testing
@testable import RIPdioKit

/// Spotify's library for one user, 50 a page, counting calls per method.
private actor CountingLibraryAPI: LibraryAPI {
    var tracks: [SavedTrack]
    var albums: [SavedAlbum]
    var artists: [Artist]
    var playlists: [Playlist]
    private(set) var calls: [String: Int] = [:]

    init(tracks: [SavedTrack] = [], albums: [SavedAlbum] = [], artists: [Artist] = [], playlists: [Playlist] = []) {
        self.tracks = tracks; self.albums = albums; self.artists = artists; self.playlists = playlists
    }

    func set(tracks: [SavedTrack]) { self.tracks = tracks }
    func resetCalls() { calls = [:] }
    func count(_ m: String) -> Int { calls[m] ?? 0 }

    private func page<T>(_ all: [T], _ offset: Int) -> Page<T> {
        let slice = Array(all.dropFirst(offset).prefix(50))
        return Page(items: slice, next: offset + slice.count < all.count ? URL(string: "https://x/next") : nil,
                    total: all.count)
    }

    func savedAlbums(offset: Int) async throws -> Page<SavedAlbum> {
        calls["albums", default: 0] += 1
        if calls["albums"] == failAlbumsOnCall { throw SpotifyError.server(500) }
        return page(albums, offset)
    }
    /// The Nth savedAlbums call throws.
    var failAlbumsOnCall: Int?
    func set(failAlbumsOnCall: Int?) { self.failAlbumsOnCall = failAlbumsOnCall }
    func set(albums: [SavedAlbum]) { self.albums = albums }
    func savedTracks(offset: Int) async throws -> Page<SavedTrack> {
        calls["tracks", default: 0] += 1
        if let tracksError { throw tracksError }
        if calls["tracks"] == failTracksOnCall { throw SpotifyError.server(500) }
        if offset >= 50, let deepError { throw deepError }
        if let h = tracksHold {
            tracksHold = nil
            tracksHeld?.yield(); tracksHeld?.finish()
            for await _ in h { break }
        }
        return page(tracks, offset)
    }

    var tracksError: Error?
    /// The Nth savedTracks call throws.
    var failTracksOnCall: Int?
    private var tracksHold: AsyncStream<Void>?
    private var tracksRelease: AsyncStream<Void>.Continuation?
    private var tracksHeld: AsyncStream<Void>.Continuation?
    func set(tracksError: Error?) { self.tracksError = tracksError }
    func set(failTracksOnCall: Int?) { self.failTracksOnCall = failTracksOnCall }
    /// Every savedTracks page after the first throws this.
    var deepError: Error?
    func set(deepError: Error?) { self.deepError = deepError }
    /// The next savedTracks call waits until `releaseTracks()`; the stream yields once it is waiting.
    func holdNextTracks() -> AsyncStream<Void> {
        let (s, c) = AsyncStream<Void>.makeStream(); tracksHold = s; tracksRelease = c
        let (held, hc) = AsyncStream<Void>.makeStream(); tracksHeld = hc
        return held
    }
    func releaseTracks() { tracksRelease?.yield(); tracksRelease?.finish() }
    func followedArtists(after: String?) async throws -> Page<Artist> {
        calls["artists", default: 0] += 1
        return Page(items: artists, next: nil, total: artists.count)
    }
    func myPlaylists(offset: Int) async throws -> Page<Playlist> { calls["playlists", default: 0] += 1; return page(playlists, offset) }
    func setSaved(_ uris: [String], saved: Bool) async throws { calls["setSaved", default: 0] += 1 }
    func isSaved(_ uris: [String]) async throws -> [Bool] { calls["isSaved", default: 0] += 1; return uris.map { _ in false } }

    var total: Int { calls.values.reduce(0, +) }
}

private func artist(_ id: String) -> Artist {
    try! SpotifyAPI.decoder.decode(Artist.self, from: Data(
        #"{"id":"\#(id)","name":"Artist \#(id)","uri":"spotify:artist:\#(id)","images":[],"genres":[]}"#.utf8))
}

private func savedAlbum(_ id: String) -> SavedAlbum {
    SavedAlbum(addedAt: "2026-01-01T00:00:00Z", album: makeAlbum(id, "Album \(id)", artist: "Someone"))
}

/// A clock the tests move.
private final class TestClock: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(hours: Double) { date += hours * 3600 }
}

@MainActor @Suite struct LibraryPersistenceTests {
    private let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ripdio-library-\(UUID().uuidString)")
    private var disk: LibraryDiskStore { LibraryDiskStore(directory: dir) }
    private let clock = TestClock()

    private func snapshot(user: String = "me", tracks: Int = 120, albums: Int = 30,
                          artistsFetchedAt: Date? = nil) -> LibraryDiskSnapshot {
        LibraryDiskSnapshot(userID: user,
                            albums: (0..<albums).map { savedAlbum("al\($0)") },
                            tracks: (0..<tracks).map { savedTrack("t\($0)") },
                            artists: [artist("ar1")],
                            playlists: [makePlaylist("p1", "Mix")],
                            albumsComplete: true, tracksComplete: true,
                            artistsFetchedAt: artistsFetchedAt ?? clock.date.addingTimeInterval(-3600))
    }

    /// Spotify holding exactly what the snapshot has.
    private func api(matching s: LibraryDiskSnapshot) -> CountingLibraryAPI {
        CountingLibraryAPI(tracks: s.tracks, albums: s.albums, artists: s.artists, playlists: s.playlists)
    }

    private func store(_ api: CountingLibraryAPI) -> LibraryStore {
        let clock = clock
        return LibraryStore(api: api, disk: disk, now: { clock.date })
    }

    @Test func restoreShowsLibraryWithoutNetwork() async throws {
        let s = snapshot()
        try disk.save(s)
        let api = api(matching: s)
        let lib = store(api)
        lib.restore(userID: "me")
        #expect(lib.albums.count == 30)
        #expect(lib.tracks.count == 120)
        #expect(lib.artists.count == 1 && lib.playlists.count == 1)
        #expect(lib.isSaved("spotify:track:t5") && lib.isSaved("spotify:album:al3"))
        #expect(lib.tracksComplete && lib.albumsComplete)
        #expect(lib.filter("album al3", sort: .album).map(\.id) == ["al3"])
        #expect(await api.total == 0)
    }

    @Test func loadIgnoresSnapshotOfOtherUser() throws {
        try disk.save(snapshot(user: "a"))
        #expect(disk.load(userID: "b") == nil)
        let lib = store(CountingLibraryAPI())
        lib.restore(userID: "b")
        #expect(lib.albums.isEmpty && lib.tracks.isEmpty && lib.artists.isEmpty && lib.playlists.isEmpty)
    }

    /// Restore plus a refresh with nothing new: three requests in all.
    @Test func refreshAfterRestoreIsIncremental() async throws {
        let s = snapshot()
        try disk.save(s)
        let api = api(matching: s)
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()
        #expect(await api.count("tracks") == 1)
        #expect(await api.count("albums") == 1)
        #expect(await api.count("playlists") == 1)
        #expect(await api.count("artists") == 0)
        #expect(await api.total == 3)
        #expect(lib.tracks.count == 120 && lib.tracksComplete)
    }

    @Test func artistsRefreshAfterADay() async throws {
        let s = snapshot(artistsFetchedAt: clock.date.addingTimeInterval(-25 * 3600))
        try disk.save(s)
        let api = api(matching: s)
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()
        #expect(await api.count("artists") == 1)
        // Fetched now: the next refresh the same day leaves them alone.
        clock.advance(hours: 4)
        await lib.refresh()
        #expect(await api.count("artists") == 1)
    }

    @Test func fullReloadAtMostOncePerDay() async throws {
        let s = snapshot()
        try disk.save(s)
        let api = api(matching: s)
        let lib = store(api)
        lib.restore(userID: "me")
        // Unliked on the phone, deep in the list: the count gives it away.
        await api.set(tracks: s.tracks.filter { $0.track.id != "t60" })
        await lib.refresh()
        #expect(await api.count("tracks") == 1 + 3)  // the check, then 119 songs in three pages
        #expect(lib.tracks.count == 119 && lib.tracksComplete)

        await api.resetCalls()
        clock.advance(hours: 4)
        await api.set(tracks: s.tracks.filter { $0.track.id != "t60" && $0.track.id != "t70" })
        await lib.refresh()
        #expect(await api.count("tracks") == 1)
        // Only a removal: the list still holds every liked song (t70's heart stays until
        // tomorrow's reload), so a song not in it is still not liked and needs no check.
        #expect(lib.tracksComplete)
        #expect(lib.isSaved("spotify:track:t70"))
        await lib.checkSaved(["spotify:track:elsewhere"])
        #expect(await api.count("isSaved") == 0)

        await api.resetCalls()
        clock.advance(hours: 21)
        await lib.refresh()
        #expect(await api.count("tracks") == 1 + 3)
        #expect(lib.tracks.count == 118 && lib.tracksComplete)
    }

    @Test func unlikedElsewhereClearsHeart() async throws {
        let s = snapshot()
        try disk.save(s)
        let api = api(matching: s)
        let lib = store(api)
        lib.restore(userID: "me")
        #expect(lib.isSaved("spotify:track:t60"))
        await api.set(tracks: s.tracks.filter { $0.track.id != "t60" })
        await lib.refresh()
        #expect(!lib.isSaved("spotify:track:t60"))
        #expect(lib.isSavedKnown("spotify:track:t60"))
        #expect(lib.isSaved("spotify:track:t61"))
    }

    @Test func resetDeletesDiskSnapshot() async throws {
        try disk.save(snapshot())
        disk.storePlaylistItems([], id: "p1", snapshotID: "s1")
        disk.storeMosaicCovers([URL(string: "https://i/1")!], id: "p1", snapshotID: "s1")
        // Files the library doesn't own stay.
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let queue = dir.appendingPathComponent("queue.json")
        try Data("{}".utf8).write(to: queue)
        let lib = store(CountingLibraryAPI())
        lib.restore(userID: "me")
        lib.reset()
        #expect(disk.load(userID: "me") == nil)
        #expect(disk.playlistItems(id: "p1", snapshotID: "s1") == nil)
        #expect(disk.mosaicCovers(id: "p1", snapshotID: "s1") == nil)
        #expect(FileManager.default.fileExists(atPath: queue.path))
    }

    @Test func playlistItemsCachedBySnapshot() throws {
        let track = makeTrack("x", "Song x")
        let rows: [PlaylistItem] = try SpotifyAPI.decoder.decode([PlaylistItem].self, from: Data("""
        [{"added_at": "2026-01-01T00:00:00Z", "track": \(String(data: JSONEncoder().encode(track), encoding: .utf8)!)},
         {"added_at": "2026-01-02T00:00:00Z", "item": null}]
        """.utf8))
        disk.storePlaylistItems(rows, id: "p", snapshotID: "s1")
        #expect(disk.playlistItems(id: "p", snapshotID: "s1") == rows)
        #expect(disk.playlistItems(id: "p", snapshotID: "s2") == nil)
        // A newer version replaces the older one.
        disk.storePlaylistItems([], id: "p", snapshotID: "s2")
        #expect(disk.playlistItems(id: "p", snapshotID: "s1") == nil)
        #expect(disk.playlistItems(id: "p", snapshotID: "s2") == [])
    }

    @Test func savesAfterRefresh() async throws {
        let s = snapshot()
        try disk.save(s)
        let api = api(matching: s)
        let lib = store(api)
        lib.restore(userID: "me")
        await api.set(tracks: [savedTrack("new", "2026-03-01T00:00:00Z")] + s.tracks)
        await lib.refresh()
        let reread = LibraryDiskStore(directory: dir).load(userID: "me")
        #expect(reread?.tracks.first?.track.id == "new")
        #expect(reread?.tracks.count == 121)
        #expect(reread?.playlists == s.playlists)
        #expect(reread?.fullReloadAt.isEmpty == true)
    }

    // MARK: Beyond the brief

    /// A first load with nothing on disk reads everything and saves it for next time.
    @Test func firstLoadReadsEverythingAndSaves() async {
        let api = CountingLibraryAPI(tracks: (0..<120).map { savedTrack("t\($0)") }, albums: [savedAlbum("a")],
                                     artists: [artist("ar")], playlists: [makePlaylist("p1", "Mix")])
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()
        #expect(await api.count("tracks") == 3)
        #expect(lib.tracksComplete && lib.albumsComplete)
        #expect(disk.load(userID: "me")?.tracks.count == 120)
    }

    /// Nothing is written until the library knows whose it is.
    @Test func noUserNoFile() async {
        let lib = store(CountingLibraryAPI(tracks: [savedTrack("t")]))
        await lib.refresh()
        #expect(disk.load(userID: "me") == nil)
    }

    /// A song hearted in the app and then seen on Spotify costs no reload.
    @Test func heartInAppThenSyncStaysIncremental() async throws {
        let s = snapshot()
        try disk.save(s)
        let api = api(matching: s)
        let lib = store(api)
        lib.restore(userID: "me")
        let t = makeTrack("h", "Hearted")
        await lib.toggleSaved(t)
        #expect(disk.load(userID: "me")?.tracks.first?.track.id == "h")
        await api.set(tracks: [savedTrack("h", "2026-05-01T00:00:00Z")] + s.tracks)
        await api.resetCalls()
        await lib.refresh()
        #expect(await api.count("tracks") == 1)
        #expect(lib.tracks.count == 121 && lib.tracksComplete)
    }

    /// An unheart in the app leaves the list and the file, so the next sync agrees with Spotify.
    @Test func unheartInAppLeavesTheFile() async throws {
        let s = snapshot()
        try disk.save(s)
        let api = api(matching: s)
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.toggleSaved(uri: "spotify:track:t3")
        #expect(!lib.tracks.contains { $0.id == "t3" })
        #expect(disk.load(userID: "me")?.tracks.count == 119)
        await api.set(tracks: s.tracks.filter { $0.track.id != "t3" })
        await api.resetCalls()
        await lib.refresh()
        #expect(await api.count("tracks") == 1)
        #expect(lib.tracksComplete)
    }

    /// Restore after a refresh already ran keeps the newer library on screen.
    @Test func restoreAfterARefreshKeepsTheNewerLibrary() async throws {
        try disk.save(snapshot(tracks: 5))
        let lib = store(CountingLibraryAPI(tracks: [savedTrack("only")]))
        await lib.refresh()
        lib.restore(userID: "me")
        #expect(lib.tracks.map(\.id) == ["only"])
    }

    @Test func noteSnapshotUpdatesThePlaylist() async throws {
        let s = snapshot()
        try disk.save(s)
        let lib = store(api(matching: s))
        lib.restore(userID: "me")
        lib.noteSnapshot("s9", playlistID: "p1")
        #expect(lib.playlists.first?.snapshotID == "s9")
        #expect(disk.load(userID: "me")?.playlists.first?.snapshotID == "s9")
    }

    // MARK: Fix round 1

    /// A heart confirmed while a sync is out survives the sync's answer, on screen and on disk.
    @Test func heartDuringASyncSurvivesIt() async throws {
        let s = snapshot()
        try disk.save(s)
        let api = api(matching: s)
        let lib = store(api)
        lib.restore(userID: "me")
        let held = await api.holdNextTracks()
        let sync = Task { await lib.refresh() }
        for await _ in held { break }
        // Spotify takes the like, but the sync's page was read before it.
        await lib.toggleSaved(makeTrack("h", "Hearted"))
        await api.releaseTracks()
        await sync.value
        #expect(lib.isSaved("spotify:track:h"))
        #expect(lib.tracks.first?.id == "h")
        #expect(disk.load(userID: "me")?.tracks.first?.track.id == "h")
        // The next sync, which sees Spotify's row, costs one request and agrees.
        await api.set(tracks: [savedTrack("h", "2026-05-01T00:00:00Z")] + s.tracks)
        await api.resetCalls()
        await lib.refresh()
        #expect(await api.count("tracks") == 1)
        #expect(lib.tracks.count == 121 && lib.tracksComplete)
    }

    /// The mirror: an unheart during a sync stays unhearted and costs no full reload.
    @Test func unheartDuringASyncSurvivesIt() async throws {
        let s = snapshot()
        try disk.save(s)
        let api = api(matching: s)
        let lib = store(api)
        lib.restore(userID: "me")
        let held = await api.holdNextTracks()
        let sync = Task { await lib.refresh() }
        for await _ in held { break }
        await lib.toggleSaved(uri: "spotify:track:t3")
        await api.releaseTracks()
        await sync.value
        #expect(!lib.isSaved("spotify:track:t3"))
        #expect(!lib.tracks.contains { $0.id == "t3" })
        #expect(disk.load(userID: "me")?.tracks.contains { $0.track.id == "t3" } == false)
        await api.set(tracks: s.tracks.filter { $0.track.id != "t3" })
        await api.resetCalls()
        await lib.refresh()
        #expect(await api.count("tracks") == 1)
        #expect(lib.tracksComplete && lib.tracks.count == 119)
    }

    /// A failed or blocked sync never wipes or downgrades what is on screen and on disk.
    @Test(arguments: [SpotifyError.server(500), SpotifyError.rateLimited(retryAfter: 3600, quotaExceeded: true)])
    func failedSyncKeepsTheLibrary(error: SpotifyError) async throws {
        let s = snapshot()
        try disk.save(s)
        let api = api(matching: s)
        await api.set(tracksError: error)
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()
        #expect(lib.tracks.count == 120)
        #expect(lib.isSaved("spotify:track:t5"))
        #expect(lib.tracksComplete)
        // The daily limit says so; a server error on a list that stays intact says nothing.
        #expect((lib.loadError != nil) == (error != SpotifyError.server(500)))
        #expect(disk.load(userID: "me") == s)
    }

    /// A count mismatch whose whole reload fails on page 2: the old rows stay, marked incomplete.
    @Test func failedFullReloadKeepsOldRowsIncomplete() async throws {
        let s = snapshot()
        try disk.save(s)
        let api = api(matching: s)
        await api.set(tracks: s.tracks.filter { $0.track.id != "t60" })
        // Call 1 is the incremental check, call 2 the reload's page one, call 3 its page two.
        await api.set(failTracksOnCall: 3)
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()
        #expect(lib.tracks.count == 120)
        #expect(!lib.tracksComplete)
        #expect(lib.loadError != nil)
        #expect(disk.load(userID: "me")?.tracks.count == 120)
        #expect(disk.load(userID: "me")?.tracksComplete == false)
    }

    /// A first load that ran before the account was known is saved by the next sync once it is.
    @Test func userNamedAfterFirstLoadEnablesSaving() async {
        let api = CountingLibraryAPI(tracks: [savedTrack("t")])
        let lib = store(api)
        await lib.refresh()
        #expect(disk.load(userID: "me") == nil)
        lib.restore(userID: "me")
        #expect(lib.tracks.map(\.id) == ["t"])
        await lib.refresh()
        #expect(disk.load(userID: "me")?.tracks.count == 1)
    }

    @Test func corruptFileLoadsAsNil() throws {
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("library"), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("library/snapshot.json"))
        #expect(disk.load(userID: "me") == nil)
    }
    // MARK: Request budget fix wave (I2)

    /// A first load that fails on page 2 isn't stamped as the day's whole reload: the next sync
    /// (the same day) reads the whole list again and ends complete. The error stays on screen
    /// while that retry runs, and a clean sync clears it.
    @Test func interruptedFirstLoadRetriesWholeTheSameDay() async throws {
        let api = CountingLibraryAPI(tracks: (0..<120).map { savedTrack("t\($0)") })
        await api.set(failTracksOnCall: 2)
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()
        #expect(lib.tracks.count == 50)
        #expect(!lib.tracksComplete)
        #expect(lib.loadError != nil)
        let saved = disk.load(userID: "me")
        #expect(saved?.tracksComplete == false)
        #expect(saved?.fullReloadAt["tracks"] == nil)

        let held = await api.holdNextTracks()
        let retry = Task { await lib.refresh() }
        for await _ in held { break }
        #expect(lib.loadError != nil)
        await api.releaseTracks()
        await retry.value
        #expect(lib.tracks.count == 120)
        #expect(lib.tracksComplete)
        #expect(lib.loadError == nil)
        #expect(disk.load(userID: "me")?.tracksComplete == true)
    }

    /// The same after a relaunch: the partial copy on disk is marked incomplete and unstamped.
    @Test func interruptedFirstLoadRetriesWholeAfterRelaunch() async throws {
        let api = CountingLibraryAPI(tracks: (0..<120).map { savedTrack("t\($0)") })
        await api.set(failTracksOnCall: 2)
        let first = store(api)
        first.restore(userID: "me")
        await first.refresh()
        #expect(!first.tracksComplete)
        disk.flush()

        let lib = store(api)
        lib.restore(userID: "me")
        #expect(lib.tracks.count == 50 && !lib.tracksComplete)
        await lib.refresh()
        #expect(lib.tracks.count == 120)
        #expect(lib.tracksComplete)
        #expect(lib.loadError == nil)
    }
    // MARK: Batch C (F32/F46/F66): an empty library and Spotify's daily limit

    /// An empty list whose whole read failed twice waits for tomorrow, as the log says, instead of
    /// a page-one retry at every launch.
    @Test func anEmptyListThatKeepsFailingWaitsForTomorrow() async throws {
        let api = CountingLibraryAPI(tracks: (0..<120).map { savedTrack("t\($0)") })
        await api.set(tracksError: SpotifyError.server(500))
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()   // flagged
        await lib.refresh()   // the one retry; stamped
        #expect(disk.load(userID: "me")?.fullReloadAt["tracks"] != nil)
        await api.resetCalls()
        await lib.refresh()
        #expect(await api.count("tracks") == 0)
        disk.flush()
        let relaunched = store(api)
        relaunched.restore(userID: "me")
        await relaunched.refresh()
        #expect(await api.count("tracks") == 0)
        // Tomorrow it reads again.
        await api.set(tracksError: nil)
        clock.advance(hours: 25)
        await relaunched.refresh()
        #expect(relaunched.tracks.count == 120 && relaunched.tracksComplete)
    }

    /// The test Mac's snapshot (F32): empty, both lists stamped and flagged by the older build while
    /// Spotify's limit was spent. Those stamps never hold an empty library back: the first sync
    /// after the limit lifts reads it whole.
    @Test func oldStampsOnAnEmptyLibraryDoNotHoldItBack() async throws {
        let stampedAt = clock.date.addingTimeInterval(-2 * 3600)
        try disk.save(LibraryDiskSnapshot(userID: "me", fullReloadAt: ["albums": stampedAt, "tracks": stampedAt],
                                          wholeReadFailed: ["albums": true, "tracks": true]))
        disk.flush()
        let api = CountingLibraryAPI(tracks: (0..<120).map { savedTrack("t\($0)") },
                                     albums: (0..<30).map { savedAlbum("al\($0)") })
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()
        #expect(lib.tracks.count == 120 && lib.tracksComplete)
        #expect(lib.albums.count == 30 && lib.albumsComplete)
    }

    /// An empty list waiting for tomorrow says so; it never reads as an empty library.
    @Test func anEmptyListWaitingForTomorrowSaysSo() async throws {
        let api = CountingLibraryAPI(tracks: (0..<120).map { savedTrack("t\($0)") })
        await api.set(tracksError: SpotifyError.server(500))
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()
        await lib.refresh()
        lib.loadError = nil
        await lib.refresh()   // gated
        #expect(lib.loadError?.message.contains("tries again") == true)
    }

    /// Spotify's daily limit is not a failed read: nothing is stamped or flagged, so the first sync
    /// after the limit lifts reads the empty library whole.
    @Test func theDailyLimitNeverPostponesTheFirstReadPastItsEnd() async throws {
        let api = CountingLibraryAPI(tracks: (0..<120).map { savedTrack("t\($0)") })
        await api.set(tracksError: SpotifyError.rateLimited(retryAfter: 3600, quotaExceeded: true))
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()
        await lib.refresh()
        await lib.refresh()
        let saved = disk.load(userID: "me")
        #expect(saved?.fullReloadAt["tracks"] == nil)
        #expect(saved?.wholeReadFailed?["tracks"] == nil)
        await api.set(tracksError: nil)
        clock.advance(hours: 1)
        await lib.refresh()
        #expect(lib.tracks.count == 120 && lib.tracksComplete)
    }

    // MARK: N1: a whole read that keeps failing

    /// One unstamped retry, then the failure is stamped: a page that always fails costs one
    /// request a sync for the rest of the day, not a whole read each time.
    @Test func aWholeReadThatKeepsFailingIsRetriedOnce() async throws {
        let api = CountingLibraryAPI(tracks: (0..<120).map { savedTrack("t\($0)") })
        await api.set(deepError: SpotifyError.server(500))
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()  // first load: page 2 fails, flagged, not stamped
        #expect(disk.load(userID: "me")?.fullReloadAt["tracks"] == nil)
        #expect(disk.load(userID: "me")?.wholeReadFailed?["tracks"] == true)
        await api.resetCalls()
        await lib.refresh()  // the one retry: the check, then page 2 (resumed) fails again; now stamped
        #expect(await api.count("tracks") == 2)
        #expect(disk.load(userID: "me")?.fullReloadAt["tracks"] != nil)
        await api.resetCalls()
        await lib.refresh()
        #expect(await api.count("tracks") == 1)
        #expect(!lib.tracksComplete)
        #expect(lib.loadError == nil)  // that sync itself failed nothing

        // Tomorrow it tries again, and a read that gets through clears the flag.
        await api.set(deepError: nil)
        clock.advance(hours: 25)
        await lib.refresh()
        #expect(lib.tracks.count == 120 && lib.tracksComplete)
        #expect(disk.load(userID: "me")?.wholeReadFailed?["tracks"] == nil)
    }

    /// The flag is on disk, so a relaunch doesn't buy another unstamped retry.
    @Test func theFailedReadFlagSurvivesARelaunch() async throws {
        let api = CountingLibraryAPI(tracks: (0..<120).map { savedTrack("t\($0)") })
        await api.set(deepError: SpotifyError.server(500))
        let first = store(api)
        first.restore(userID: "me")
        await first.refresh()
        disk.flush()

        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()  // the one retry, stamped
        await api.resetCalls()
        await lib.refresh()
        #expect(await api.count("tracks") == 1)
    }

    /// A page that can't be decoded will fail the same way every time: stamped at once.
    @Test func aDecodingFailureIsStampedAtOnce() async throws {
        let api = CountingLibraryAPI(tracks: (0..<120).map { savedTrack("t\($0)") })
        await api.set(deepError: SpotifyError.decoding("track is null"))
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()
        #expect(disk.load(userID: "me")?.fullReloadAt["tracks"] != nil)
        await api.resetCalls()
        await lib.refresh()
        #expect(await api.count("tracks") == 1)
    }

    /// Snapshot files written before `wholeReadFailed` (or `skippedRows`) existed still load.
    @Test func snapshotWithoutTheNewFieldsLoads() throws {
        let data = try JSONEncoder().encode(snapshot())
        var obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        obj.removeValue(forKey: "wholeReadFailed"); obj.removeValue(forKey: "skippedRows")
        let old = try JSONSerialization.data(withJSONObject: obj)
        let decoded = try JSONDecoder().decode(LibraryDiskSnapshot.self, from: old)
        #expect(decoded.wholeReadFailed == nil && decoded.skippedRows == nil)
        #expect(decoded.tracks.count == 120)
    }

    // MARK: Review fix 6: a whole read that stopped partway resumes where it stopped

    /// 200 liked songs; the first load's third page fails. The next sync keeps the 100 it has,
    /// checks the top, and reads only pages 3 and 4: 3 requests, not 5.
    @Test func interruptedFirstLoadResumesWhereItStopped() async throws {
        let api = CountingLibraryAPI(tracks: (0..<200).map { savedTrack("t\($0)") })
        await api.set(failTracksOnCall: 3)
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()
        #expect(lib.tracks.count == 100 && !lib.tracksComplete)
        #expect(disk.load(userID: "me")?.wholeReadResume?["tracks"]?.offset == 100)

        await api.set(failTracksOnCall: nil)
        await api.resetCalls()
        await lib.refresh()
        #expect(await api.count("tracks") == 3)
        #expect(lib.tracks.map(\.id) == (0..<200).map { "t\($0)" })
        #expect(lib.tracksComplete)
        #expect(disk.load(userID: "me")?.wholeReadResume == nil)
    }

    /// The place it stopped is on disk: a relaunch resumes too.
    @Test func resumeSurvivesARelaunch() async throws {
        let api = CountingLibraryAPI(tracks: (0..<200).map { savedTrack("t\($0)") })
        await api.set(failTracksOnCall: 3)
        let first = store(api)
        first.restore(userID: "me")
        await first.refresh()
        disk.flush()

        await api.set(failTracksOnCall: nil)
        await api.resetCalls()
        let lib = store(api)
        lib.restore(userID: "me")
        #expect(lib.tracks.count == 100)
        await lib.refresh()
        #expect(await api.count("tracks") == 3)
        #expect(lib.tracks.count == 200 && lib.tracksComplete)
    }

    /// Songs liked meanwhile push the rest down: the resume starts that much further on, and
    /// nothing is listed twice.
    @Test func resumeAfterNewSongsAtTheTop() async throws {
        let old = (0..<200).map { savedTrack("t\($0)") }
        let api = CountingLibraryAPI(tracks: old)
        await api.set(failTracksOnCall: 3)
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()
        #expect(lib.tracks.count == 100)

        await api.set(failTracksOnCall: nil)
        await api.set(tracks: [savedTrack("new1", "2026-02-01T00:00:00Z"), savedTrack("new2", "2026-02-01T00:00:00Z")] + old)
        await api.resetCalls()
        await lib.refresh()
        #expect(await api.count("tracks") == 3)
        #expect(lib.tracks.map(\.id) == ["new1", "new2"] + (0..<200).map { "t\($0)" })
        #expect(lib.tracksComplete)
    }

    /// A song un-liked elsewhere while the read was stopped: the rows held no longer line up
    /// with Spotify's offsets (and a stale row would hide the gap), so the read starts over from
    /// the top and ends with exactly Spotify's list.
    @Test func aRemovalMeanwhileReadsFromTheTop() async throws {
        let old = (0..<200).map { savedTrack("t\($0)") }
        let api = CountingLibraryAPI(tracks: old)
        await api.set(failTracksOnCall: 3)
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()
        #expect(lib.tracks.count == 100)

        await api.set(failTracksOnCall: nil)
        await api.set(tracks: old.filter { $0.track.id != "t5" })
        await lib.refresh()
        #expect(lib.tracks.map(\.id) == (0..<200).filter { $0 != 5 }.map { "t\($0)" })
        #expect(lib.tracksComplete)
    }

    /// A resume that fails again keeps everything it read and moves the mark on.
    @Test func aResumeThatFailsAgainKeepsItsPages() async throws {
        let api = CountingLibraryAPI(tracks: (0..<300).map { savedTrack("t\($0)") })
        await api.set(failTracksOnCall: 3)   // first load: pages 1, 2, then page 3 fails
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()
        await api.resetCalls()
        await api.set(failTracksOnCall: 4)   // the check, pages 3 and 4, then page 5 fails
        await lib.refresh()
        #expect(lib.tracks.count == 200 && !lib.tracksComplete)
        #expect(disk.load(userID: "me")?.wholeReadResume?["tracks"]?.offset == 200)
    }

    // MARK: Second review I2: a resume mark moved by new songs keeps the count it was moved for

    /// A resume that fails on its first page right after songs were liked: the next sync still
    /// resumes (only the missing pages), never a whole read from the top.
    @Test func aResumeThatFailsAtOnceAfterNewSongsStillResumes() async throws {
        let old = (0..<200).map { savedTrack("t\($0)") }
        let api = CountingLibraryAPI(tracks: old)
        await api.set(failTracksOnCall: 3)
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()
        #expect(lib.tracks.count == 100)

        await api.set(tracks: [savedTrack("new1", "2026-02-01T00:00:00Z")] + old)
        await api.resetCalls()
        await api.set(failTracksOnCall: 2)   // the check passes, the resumed page fails
        await lib.refresh()                   // a second failure in a row: stamped, waits a day
        await api.set(failTracksOnCall: nil)
        clock.advance(hours: 25)
        await api.resetCalls()
        await lib.refresh()
        #expect(await api.count("tracks") <= 3)
        #expect(lib.tracks.map(\.id) == ["new1"] + (0..<200).map { "t\($0)" })
        #expect(lib.tracksComplete)
    }

    /// The whole read waits for tomorrow (stamped) when songs were liked: the moved mark keeps
    /// Spotify's new count, so tomorrow's read resumes instead of starting over.
    @Test func aMarkMovedWhileTheReadWaitsResumesTomorrow() async throws {
        let old = (0..<300).map { savedTrack("t\($0)") }
        let api = CountingLibraryAPI(tracks: old)
        await api.set(failTracksOnCall: 3)
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()                   // pages 1, 2; page 3 fails (flagged)
        await api.resetCalls()
        await api.set(failTracksOnCall: 4)
        await lib.refresh()                   // the check, pages 3, 4; page 5 fails (stamped)
        #expect(disk.load(userID: "me")?.fullReloadAt["tracks"] != nil)
        await api.set(failTracksOnCall: nil)
        await api.set(tracks: [savedTrack("new1", "2026-02-01T00:00:00Z")] + old)
        await lib.refresh()                   // only the check: the whole read waits
        clock.advance(hours: 25)
        await api.resetCalls()
        await lib.refresh()
        #expect(await api.count("tracks") <= 4)
        #expect(lib.tracks.map(\.id) == ["new1"] + (0..<300).map { "t\($0)" })
        #expect(lib.tracksComplete)
    }

    // MARK: Second review M1: albums saved meanwhile are indexed when a resumed read shows them

    @Test func newAlbumsAtTheTopOfAResumedReadAreHearted() async throws {
        let old = (0..<120).map { savedAlbum("al\($0)") }
        let api = CountingLibraryAPI(albums: old)
        await api.set(failAlbumsOnCall: 3)
        let lib = store(api)
        lib.restore(userID: "me")
        await lib.refresh()
        #expect(lib.albums.count == 100)
        let fresh = SavedAlbum(addedAt: "2026-02-01T00:00:00Z", album: makeAlbum("new1", "New One", artist: "Someone"))
        await api.set(albums: [fresh] + old)
        await api.resetCalls()
        await api.set(failAlbumsOnCall: 2)   // the check passes, the resumed page fails
        await lib.refresh()
        #expect(lib.albums.first?.id == "new1")
        #expect(lib.isSaved("spotify:album:new1"))
    }
}
