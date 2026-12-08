import Foundation
import Testing
@testable import RIPdioKit

/// Spotify's library for one user that records every heart check it is asked.
private actor HeartsAPI: LibraryAPI {
    var tracks: [SavedTrack]
    var albums: [SavedAlbum]
    private(set) var checks: [[String]] = []
    var answer = false
    var reportedTotal: Int?
    /// Null rows Spotify counts after the last song (dropped by `Page`).
    var nullRows = 0
    private(set) var trackCalls = 0
    private var hold: AsyncStream<Void>?
    private var release: AsyncStream<Void>.Continuation?
    private var heldSignal: AsyncStream<Void>.Continuation?

    init(tracks: [SavedTrack] = [], albums: [SavedAlbum] = []) { self.tracks = tracks; self.albums = albums }

    func setAnswer(_ v: Bool) { answer = v }
    func set(tracks: [SavedTrack]) { self.tracks = tracks }
    func set(reportedTotal: Int?) { self.reportedTotal = reportedTotal }
    func set(nullRows: Int) { self.nullRows = nullRows }
    /// The next savedTracks call waits until `releaseTracks()`; the stream yields once it waits.
    func holdNextTracks() -> AsyncStream<Void> {
        let (h, c) = AsyncStream<Void>.makeStream(); hold = h; release = c
        let (sig, sc) = AsyncStream<Void>.makeStream(); heldSignal = sc
        return sig
    }
    func releaseTracks() { release?.yield(); release?.finish() }

    private func page<T>(_ all: [T], _ offset: Int) -> Page<T> {
        let slice = Array(all.dropFirst(offset).prefix(50))
        return Page(items: slice, next: offset + slice.count < all.count ? URL(string: "https://x/next") : nil,
                    total: all.count)
    }
    func savedAlbums(offset: Int) async throws -> Page<SavedAlbum> { page(albums, offset) }
    func savedTracks(offset: Int) async throws -> Page<SavedTrack> {
        if let h = hold {
            hold = nil
            heldSignal?.yield(); heldSignal?.finish()
            for await _ in h { break }
        }
        trackCalls += 1
        let p = page(tracks, offset)
        if nullRows > 0 {
            let last = p.next == nil
            return Page(items: p.items, next: p.next, total: tracks.count + nullRows,
                        rows: p.items.count + (last ? nullRows : 0))
        }
        return reportedTotal.map { Page(items: p.items, next: p.next, total: $0) } ?? p
    }
    func followedArtists(after: String?) async throws -> Page<Artist> { Page(items: [], next: nil, total: 0) }
    func myPlaylists(offset: Int) async throws -> Page<Playlist> { Page(items: [], next: nil, total: 0) }
    func setSaved(_ uris: [String], saved: Bool) async throws {}
    func isSaved(_ uris: [String]) async throws -> [Bool] { checks.append(uris); return uris.map { _ in answer } }
}

private func liked(_ id: String) -> SavedTrack {
    SavedTrack(addedAt: "2026-01-01T00:00:00Z", track: makeTrack(id, "Song \(id)"))
}

private func uris(_ n: Int, prefix: String = "u") -> [String] { (0..<n).map { "spotify:track:\(prefix)\($0)" } }

@MainActor @Suite struct LibraryHeartsTests {
    /// A store whose Liked Songs and albums synced fully (or, with `synced: false`, never did).
    private func store(synced: Bool, liked likedIDs: [String] = ["a"]) async -> (LibraryStore, HeartsAPI) {
        let api = HeartsAPI(tracks: likedIDs.map(liked),
                            albums: [SavedAlbum(addedAt: "2026-01-01T00:00:00Z", album: makeAlbum("al1", "A", artist: "X"))])
        let s = LibraryStore(api: api)
        if synced { await s.refresh() }
        return (s, api)
    }

    @Test func completeLikedSongsAnswersWithoutSpotify() async {
        let (s, api) = await store(synced: true)
        #expect(s.tracksComplete)
        #expect(s.isSavedKnown("spotify:track:absent"))
        #expect(!s.isSaved("spotify:track:absent"))
        #expect(s.isSaved("spotify:track:a"))
        await s.checkSaved(["spotify:track:absent", "spotify:track:a"])
        #expect(await api.checks.isEmpty)
    }

    @Test func incompleteListStillAsks() async {
        let (s, api) = await store(synced: false)
        #expect(!s.tracksComplete)
        #expect(!s.isSavedKnown("spotify:track:x"))
        await s.checkSaved(["spotify:track:x"])
        #expect(await api.checks.count == 1)
    }

    @Test func albumPageChecksOnlyUnknowns() async {
        let ids = uris(12)
        let (done, doneAPI) = await store(synced: true)
        await done.checkSaved(ids)
        #expect(await doneAPI.checks.isEmpty)

        // Incomplete: five of the twelve are known (checked earlier); only the other seven are asked.
        let (s, api) = await store(synced: false)
        for i in 0..<5 { await s.toggleSaved(makeTrack("u\(i)", "S")) }  // hearted: now in the list
        await s.checkSaved(ids)
        let checks = await api.checks
        #expect(checks.count == 1)
        #expect(checks.first == Array(ids.dropFirst(5)))
    }

    @Test func batchesOf40() async {
        let (s, api) = await store(synced: false)
        await s.checkSaved(uris(90))
        let checks = await api.checks
        #expect(checks.map(\.count) == [40, 40, 10])
    }

    @Test func albumsFollowTheirOwnCompleteness() async {
        let (s, api) = await store(synced: true)
        #expect(s.albumsComplete && s.isSavedKnown("spotify:album:zzz") && !s.isSaved("spotify:album:zzz"))
        #expect(s.isSaved("spotify:album:al1"))
        await s.checkSaved(["spotify:album:zzz"])
        #expect(await api.checks.isEmpty)
        // Other kinds of URI are never covered by the rule.
        #expect(!s.isSavedKnown("spotify:artist:q"))
    }

    private final class Clock: @unchecked Sendable { var date = Date(timeIntervalSince1970: 1_800_000_000) }

    @Test func absentFromACompleteListIsNotLikedEvenAfterAnExplicitSaved() async {
        let (s, api) = await store(synced: false)
        await api.setAnswer(true)
        // Incomplete list: Spotify said saved for a song the list will not hold.
        await s.checkSaved(["spotify:track:phone"])
        #expect(s.isSaved("spotify:track:phone"))
        await s.refresh()
        #expect(s.tracksComplete)
        // The song was unliked on the phone since: a complete list is the truth.
        #expect(!s.isSaved("spotify:track:phone") && s.isSavedKnown("spotify:track:phone"))
        #expect(!s.isSaved("spotify:track:other"))
    }

    @Test func aHeartMadeDuringASyncSurvivesItsCompletion() async {
        let (s, api) = await store(synced: false)
        let held = await api.holdNextTracks()
        let sync = Task { await s.refresh() }
        for await _ in held { break }
        await s.toggleSaved(uri: "spotify:track:mid")  // after the sync started
        await api.releaseTracks()
        await sync.value
        #expect(s.tracksComplete)
        #expect(s.isSaved("spotify:track:mid"))
    }

    @Test func aSyncDroppingAListedSongClearsItsHeartWithoutACheck() async {
        let clock = Clock()
        let api = HeartsAPI(tracks: ["a", "b"].map(liked))
        let s = LibraryStore(api: api, now: { clock.date })
        await s.refresh()
        #expect(s.isSaved("spotify:track:b"))
        await api.set(tracks: [liked("a")])
        clock.date += 25 * 3600  // a full reload is allowed again
        await s.refresh()
        #expect(s.tracksComplete)
        #expect(!s.isSaved("spotify:track:b") && s.isSavedKnown("spotify:track:b"))
        await s.checkSaved(["spotify:track:b"])
        #expect(await api.checks.isEmpty)
    }

    @Test func aSpuriousEmptyPageNeverMarksALibraryComplete() async {
        let api = HeartsAPI(tracks: [])
        await api.set(reportedTotal: 5)
        let s = LibraryStore(api: api)
        await s.refresh()
        #expect(!s.tracksComplete && !s.isSavedKnown("spotify:track:x"))
        // A genuinely empty library (total 0) is complete.
        let (empty, _) = await store(synced: true, liked: [])
        #expect(empty.tracksComplete)
    }

    @Test func toggleKeepsKnownState() async {
        let (s, api) = await store(synced: true)
        let t = makeTrack("new", "New")
        await s.toggleSaved(t)
        #expect(s.tracks.contains { $0.uri == t.uri })
        #expect(s.isSaved(t.uri) && s.isSavedKnown(t.uri))
        await s.toggleSaved(t)
        #expect(!s.tracks.contains { $0.uri == t.uri })
        #expect(!s.isSaved(t.uri) && s.isSavedKnown(t.uri))
        await s.checkSaved([t.uri])
        #expect(await api.checks.isEmpty)
    }
    // MARK: Request budget fix wave (I1)

    /// While Liked Songs is incomplete, a song is asked about once per sync, not once per play.
    @Test func incompleteListAsksAboutASongOncePerSync() async {
        let api = HeartsAPI(tracks: [liked("a")])
        await api.set(reportedTotal: 5)  // Spotify counts more than it returns: stays incomplete
        let s = LibraryStore(api: api)
        await s.refresh()
        #expect(!s.tracksComplete)
        await s.checkSaved(["spotify:track:x"])
        await s.checkSaved(["spotify:track:x"])
        #expect(await api.checks.count == 1)
        #expect(s.isSavedKnown("spotify:track:x"))
        // The next sync forgets the answer, so a song liked on the phone meanwhile heals.
        await s.refresh()
        #expect(!s.tracksComplete)
        await s.checkSaved(["spotify:track:x"])
        #expect(await api.checks.count == 2)
    }

    /// A heart toggled here is an answer too: the player bar doesn't ask about it again.
    @Test func aToggleCountsAsChecked() async {
        let (s, api) = await store(synced: false)
        await s.toggleSaved(uri: "spotify:track:mine")
        await s.checkSaved(["spotify:track:mine"])
        #expect(await api.checks.isEmpty)
    }

    /// A whole read that finished but doesn't cover Spotify's count is still stamped: the next
    /// sync the same day costs one request, not another whole read.
    @Test func aFinishedReadThatFallsShortIsNotRepeatedTheSameDay() async {
        let api = HeartsAPI(tracks: (0..<120).map { liked("t\($0)") })
        await api.set(reportedTotal: 125)
        let s = LibraryStore(api: api)
        await s.refresh()
        #expect(await api.trackCalls == 3)
        #expect(!s.tracksComplete)
        await s.refresh()
        #expect(await api.trackCalls == 4)
    }

    /// Spotify's total counts null rows that `Page` drops: the list is still complete, on later
    /// incremental syncs and after a relaunch.
    @Test func nullRowsDontLeaveLikedSongsIncomplete() async {
        let clock = Clock()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ripdio-nulls-\(UUID().uuidString)")
        let disk = LibraryDiskStore(directory: dir)
        let api = HeartsAPI(tracks: ["a", "b"].map(liked))
        await api.set(nullRows: 1)
        let s = LibraryStore(api: api, disk: disk, now: { clock.date })
        s.restore(userID: "me")
        await s.refresh()
        #expect(s.tracksComplete)
        clock.date += 4 * 3600
        await s.refresh()
        #expect(await api.trackCalls == 2)  // incremental: one page
        #expect(s.tracksComplete)
        disk.flush()
        let again = LibraryStore(api: api, disk: disk, now: { clock.date })
        again.restore(userID: "me")
        await again.refresh()
        #expect(await api.trackCalls == 3)
        #expect(again.tracksComplete)
        await again.checkSaved(["spotify:track:x"])
        #expect(await api.checks.isEmpty)
    }
}
