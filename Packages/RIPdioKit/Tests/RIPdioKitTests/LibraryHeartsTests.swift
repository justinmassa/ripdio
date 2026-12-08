import Foundation
import Testing
@testable import RIPdioKit

/// Spotify's library for one user that records every heart check it is asked.
private actor HeartsAPI: LibraryAPI {
    var tracks: [SavedTrack]
    var albums: [SavedAlbum]
    private(set) var checks: [[String]] = []
    var answer = false

    init(tracks: [SavedTrack] = [], albums: [SavedAlbum] = []) { self.tracks = tracks; self.albums = albums }

    func setAnswer(_ v: Bool) { answer = v }

    private func page<T>(_ all: [T], _ offset: Int) -> Page<T> {
        let slice = Array(all.dropFirst(offset).prefix(50))
        return Page(items: slice, next: offset + slice.count < all.count ? URL(string: "https://x/next") : nil,
                    total: all.count)
    }
    func savedAlbums(offset: Int) async throws -> Page<SavedAlbum> { page(albums, offset) }
    func savedTracks(offset: Int) async throws -> Page<SavedTrack> { page(tracks, offset) }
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

    @Test func anExplicitAnswerWinsOverAbsence() async {
        let (s, api) = await store(synced: false)
        await api.setAnswer(true)
        // Spotify said saved for a song the list will not hold (liked on the phone since).
        await s.checkSaved(["spotify:track:phone"])
        await s.refresh()
        #expect(s.tracksComplete)
        #expect(s.isSaved("spotify:track:phone") && s.isSavedKnown("spotify:track:phone"))
        // Songs never asked about still follow the absence rule.
        #expect(!s.isSaved("spotify:track:other"))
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
}
