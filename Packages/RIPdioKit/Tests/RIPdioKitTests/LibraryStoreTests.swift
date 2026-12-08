import Foundation
import Testing
@testable import RIPdioKit

// MARK: - Fixtures

private func decode<T: Decodable>(_ json: String) -> T {
    try! SpotifyAPI.decoder.decode(T.self, from: Data(json.utf8))
}

func makeAlbum(_ id: String, _ name: String, artist: String, art: String? = nil) -> Album {
    let images = art.map { #"[{"url": "\#($0)", "width": 640, "height": 640}]"# } ?? "[]"
    return decode("""
    {"id": "\(id)", "name": "\(name)", "uri": "spotify:album:\(id)", "release_date": "2014-09-01",
     "total_tracks": 2, "album_type": "album", "images": \(images),
     "artists": [{"id": "a-\(id)", "name": "\(artist)", "uri": "spotify:artist:a-\(id)"}]}
    """)
}

func makeTrack(_ id: String, _ name: String, artist: String = "Artist", album: String = "Album",
               art: String? = nil) -> Track {
    let images = art.map { #"[{"url": "\#($0)", "width": 640, "height": 640}]"# } ?? "[]"
    return decode("""
    {"id": "\(id)", "name": "\(name)", "uri": "spotify:track:\(id)", "duration_ms": 200000,
     "track_number": 1, "explicit": false,
     "artists": [{"id": "ar", "name": "\(artist)", "uri": "spotify:artist:ar"}],
     "album": {"id": "al", "name": "\(album)", "uri": "spotify:album:al", "images": \(images)}}
    """)
}

func makePlaylist(_ id: String, _ name: String, owner: String = "me", art: String? = nil) -> Playlist {
    let images = art.map { #"[{"url": "\#($0)", "width": 300, "height": 300}]"# } ?? "null"
    return decode("""
    {"id": "\(id)", "name": "\(name)", "uri": "spotify:playlist:\(id)", "collaborative": false,
     "images": \(images), "snapshot_id": "s1", "owner": {"id": "\(owner)", "display_name": "\(owner)"},
     "items": {"total": 2}}
    """)
}

private func playlistItem(_ track: Track?) -> PlaylistItem {
    guard let track else { return decode(#"{"added_at": "2014-01-01T00:00:00Z", "item": null}"#) }
    let data = try! JSONEncoder().encode(track)
    return decode(#"{"added_at": "2014-01-01T00:00:00Z", "track": \#(String(data: data, encoding: .utf8)!)}"#)
}

private func saved(_ album: Album, _ addedAt: String) -> SavedAlbum {
    let data = try! JSONEncoder().encode(album)
    return decode(#"{"added_at": "\#(addedAt)", "album": \#(String(data: data, encoding: .utf8)!)}"#)
}

/// In-memory stand-in for the Spotify library calls.
actor FakeLibraryAPI: LibraryAPI {
    var albums: [SavedAlbum] = []
    var failSave = false
    private(set) var saveCalls: [([String], Bool)] = []
    private(set) var savedAlbumsCalls = 0
    private var hold: AsyncStream<Void>?
    private var release: AsyncStream<Void>.Continuation?
    private var pageHold: AsyncStream<Void>?
    private var pageRelease: AsyncStream<Void>.Continuation?
    private var pageHeld: AsyncStream<Void>.Continuation?

    init(albums: [SavedAlbum] = []) { self.albums = albums }
    func setFailSave(_ v: Bool) { failSave = v }
    /// The next `setSaved` waits until `releaseSave()`.
    func holdNextSave() { let (s, c) = AsyncStream<Void>.makeStream(); hold = s; release = c }
    func releaseSave() { release?.yield(); release?.finish() }
    /// The next saved-albums page after the first waits until `releasePage()`. Returns a stream
    /// that yields once the page request is being held.
    func holdNextLaterPage() -> AsyncStream<Void> {
        let (s, c) = AsyncStream<Void>.makeStream(); pageHold = s; pageRelease = c
        let (held, hc) = AsyncStream<Void>.makeStream(); pageHeld = hc
        return held
    }
    func releasePage() { pageRelease?.yield(); pageRelease?.finish() }

    func savedAlbums(offset: Int) async throws -> Page<SavedAlbum> {
        if offset == 0 { savedAlbumsCalls += 1 }
        if offset > 0, let h = pageHold {
            pageHold = nil
            pageHeld?.yield(); pageHeld?.finish()
            for await _ in h { break }
        }
        let slice = Array(albums.dropFirst(offset).prefix(2))
        let more = offset + slice.count < albums.count
        return Page(items: slice, next: more ? URL(string: "https://x/next") : nil, total: albums.count)
    }
    func savedTracks(offset: Int) async throws -> Page<SavedTrack> { Page(items: [], next: nil, total: 0) }
    func followedArtists(after: String?) async throws -> Page<Artist> { Page(items: [], next: nil, total: 0) }
    func myPlaylists(offset: Int) async throws -> Page<Playlist> { Page(items: [], next: nil, total: 0) }
    func setSaved(_ uris: [String], saved: Bool) async throws {
        saveCalls.append((uris, saved))
        if let h = hold { hold = nil; for await _ in h { break } }
        if failSave { throw SpotifyError.server(500) }
    }
    private(set) var isSavedCalls = 0
    private var checkHold: AsyncStream<Void>?
    private var checkRelease: AsyncStream<Void>.Continuation?
    /// The next `isSaved` waits until `releaseCheck()`.
    func holdNextCheck() { let (s, c) = AsyncStream<Void>.makeStream(); checkHold = s; checkRelease = c }
    func releaseCheck() { checkRelease?.yield(); checkRelease?.finish() }
    func isSaved(_ uris: [String]) async throws -> [Bool] {
        isSavedCalls += 1
        if let h = checkHold { checkHold = nil; for await _ in h { break } }
        return uris.map { _ in false }
    }
}

// MARK: - LibraryStore

@MainActor @Suite struct LibraryStoreTests {
    private func store() async -> (LibraryStore, FakeLibraryAPI) {
        let api = FakeLibraryAPI(albums: [
            saved(makeAlbum("1", "Random Access Memories", artist: "Daft Punk"), "2014-09-03T00:00:00Z"),
            saved(makeAlbum("2", "Hunky Dory", artist: "The Beatles"), "2014-09-01T00:00:00Z"),
            saved(makeAlbum("3", "Björk Greatest", artist: "Björk"), "2014-09-04T00:00:00Z"),
            saved(makeAlbum("4", "Abbey Road", artist: "Beck"), "2014-09-02T00:00:00Z"),
            saved(makeAlbum("5", "Codes and Keys", artist: "Death Cab for Cutie"), "2014-09-05T00:00:00Z"),
        ])
        let s = LibraryStore(api: api)
        await s.refresh()
        return (s, api)
    }

    @Test func resetForgetsTheLibrary() async {
        let (s, _) = await store()
        #expect(!s.albums.isEmpty)
        s.reset()
        #expect(s.albums.isEmpty && s.tracks.isEmpty && s.artists.isEmpty && s.playlists.isEmpty)
        #expect(!s.isSaved("spotify:album:3"))
        #expect(s.filter("", sort: .album).isEmpty)
        #expect(!s.isLoading)
    }

    @Test func resetDuringALoadKeepsTheLoadFromWriting() async {
        let api = FakeLibraryAPI(albums: (1...5).map {
            saved(makeAlbum("\($0)", "Album \($0)", artist: "Artist"), "2014-09-0\($0)T00:00:00Z")
        })
        let s = LibraryStore(api: api)
        let held = await api.holdNextLaterPage()
        let load = Task { await s.refresh() }
        for await _ in held { break }
        // The first page (two albums) has landed; the previous account signs out.
        s.reset()
        await api.releasePage()
        await load.value
        #expect(s.albums.isEmpty)
        #expect(!s.isSaved("spotify:album:5"))
        #expect(!s.isLoading)
        // A refresh after the reset loads normally.
        await s.refresh()
        #expect(s.albums.count == 5)
    }

    /// The player bar and the mini player strip both ask about the playing song: while one
    /// check is out, the other doesn't send a second request.
    @Test func checkSavedSkipsASongAlreadyBeingChecked() async {
        // Never synced: a synced Liked Songs list would answer for the song without asking.
        let api = FakeLibraryAPI()
        let s = LibraryStore(api: api)
        await api.holdNextCheck()
        let first = Task { await s.checkSaved(["spotify:track:1"]) }
        while await api.isSavedCalls == 0 { await Task.yield() }
        await s.checkSaved(["spotify:track:1"])
        await api.releaseCheck()
        await first.value
        #expect(await api.isSavedCalls == 1)
        // Once answered, it isn't asked again until the next sync (which forgets the answer, so a
        // song saved elsewhere heals then: LibraryHeartsTests.incompleteListAsksAboutASongOncePerSync).
        await s.checkSaved(["spotify:track:1"])
        #expect(await api.isSavedCalls == 1)
    }

    /// Signing out while a check is out: the next library asks about the song again.
    @Test func resetForgetsChecksInFlight() async {
        // Never synced: a synced Liked Songs list would answer for the song without asking.
        let api = FakeLibraryAPI()
        let s = LibraryStore(api: api)
        await api.holdNextCheck()
        let first = Task { await s.checkSaved(["spotify:track:1"]) }
        while await api.isSavedCalls == 0 { await Task.yield() }
        s.reset()
        await s.checkSaved(["spotify:track:1"])
        #expect(await api.isSavedCalls == 2)
        await api.releaseCheck()
        await first.value
    }

    /// The mini player skips its check when the heart's state is already known.
    @Test func savedStateIsKnownOnceCheckedLoadedOrToggled() async {
        // Never synced, so nothing is known by absence (a synced library answers for itself).
        let s = LibraryStore(api: FakeLibraryAPI(albums: [saved(makeAlbum("1", "R", artist: "D"), "2014-09-03T00:00:00Z")]))
        #expect(!s.isSavedKnown("spotify:track:x"))
        await s.checkSaved(["spotify:track:x"])
        #expect(s.isSavedKnown("spotify:track:x"))
        await s.refresh()
        #expect(s.isSavedKnown("spotify:album:1"))
        await s.toggleSaved(uri: "spotify:track:y")
        #expect(s.isSavedKnown("spotify:track:y"))
        s.reset()
        #expect(!s.isSavedKnown("spotify:track:x"))
        #expect(!s.isSavedKnown("spotify:track:y"))
    }

    @Test func aHeartAnsweredAfterAResetChangesNothing() async {
        let (s, api) = await store()
        await api.holdNextSave()
        let album = makeAlbum("9", "New one", artist: "Someone")
        let heart = Task { await s.toggleSaved(album) }
        while await api.saveCalls.isEmpty { await Task.yield() }
        s.reset()
        await api.releaseSave()
        await heart.value
        #expect(s.albums.isEmpty)
    }

    @Test func refreshLoadsEveryPage() async {
        let (s, _) = await store()
        #expect(s.albums.count == 5)
        #expect(s.isSaved("spotify:album:3"))
    }

    @Test func filterIsCaseInsensitive() async {
        let (s, _) = await store()
        #expect(s.filter("DAFT", sort: .album).map(\.id) == ["1"])
        #expect(s.filter("hunky", sort: .album).map(\.id) == ["2"])
    }

    @Test func filterIsDiacriticInsensitive() async {
        let (s, _) = await store()
        #expect(s.filter("bjork", sort: .album).map(\.id) == ["3"])
    }

    @Test func filterMatchesAlbumOrArtist() async {
        let (s, _) = await store()
        // "be" hits The Beatles and Beck (artists); "keys" hits an album title.
        #expect(Set(s.filter("be", sort: .album).map(\.id)) == ["2", "4"])
        #expect(s.filter("keys", sort: .album).map(\.id) == ["5"])
    }

    @Test func emptyFilterReturnsEverything() async {
        let (s, _) = await store()
        #expect(s.filter("  ", sort: .album).count == 5)
    }

    @Test func sortByArtistIgnoresLeadingThe() async {
        let (s, _) = await store()
        // "The Beatles" files under B (just before Beck), not under T after Death Cab.
        #expect(s.filter("", sort: .artist).map(\.id) == ["2", "4", "3", "1", "5"])
    }

    @Test func sortByAlbumTitle() async {
        let (s, _) = await store()
        #expect(s.filter("", sort: .album).map(\.id) == ["4", "3", "5", "2", "1"])
    }

    @Test func sortByDateAddedIsNewestFirst() async {
        let (s, _) = await store()
        #expect(s.filter("", sort: .dateAdded).map(\.id) == ["5", "3", "1", "4", "2"])
    }

    @Test func twoThousandAlbumsPageInAndFilterQuickly() async {
        let many = (0..<2_000).map { n in
            saved(makeAlbum("m\(n)", "Album \(n)", artist: n % 2 == 0 ? "The Band \(n % 50)" : "Ånother \(n % 50)"),
                  "2014-09-01T00:00:00Z")
        }
        let s = LibraryStore(api: FakeLibraryAPI(albums: many))
        await s.refresh()
        #expect(s.albums.count == 2_000)
        let start = ContinuousClock.now
        for sort in LibrarySort.allCases {
            #expect(s.filter("anoth", sort: sort).count == 1_000)
            #expect(s.filter("", sort: sort).count == 2_000)
        }
        // Six filter+sort passes; generous bound so it only trips on a real regression.
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func toggleSavedIsOptimistic() async {
        let (s, api) = await store()
        await api.holdNextSave()
        let task = Task { await s.toggleSaved(uri: "spotify:album:1") }
        while await api.saveCalls.isEmpty { await Task.yield() }
        // Flipped while the request is still in flight.
        #expect(!s.isSaved("spotify:album:1"))
        await api.releaseSave()
        await task.value
        #expect(!s.isSaved("spotify:album:1"))
        let calls = await api.saveCalls
        #expect(calls.count == 1)
        #expect(calls.first?.0 == ["spotify:album:1"])
        #expect(calls.first?.1 == false)
        #expect(s.lastError == nil)
    }

    @Test func toggleSavedSavesAnUnsavedItem() async {
        let (s, api) = await store()
        await s.toggleSaved(uri: "spotify:track:new")
        #expect(s.isSaved("spotify:track:new"))
        #expect(await api.saveCalls.first?.1 == true)
    }

    @Test func savingAnAlbumPutsItAtTheTopOfRecentlyAdded() async {
        let (s, _) = await store()
        let new = makeAlbum("9", "Brand New", artist: "Zed")
        await s.toggleSaved(new)
        #expect(s.isSaved(new.uri))
        #expect(s.albums.map(\.id).contains("9"))
        #expect(s.filter("", sort: .dateAdded).first?.id == "9")
        #expect(s.filter("brand", sort: .album).map(\.id) == ["9"])
    }

    @Test func unsavingAnAlbumRemovesIt() async {
        let (s, _) = await store()
        let existing = s.albums.first { $0.id == "2" }!
        await s.toggleSaved(existing)
        #expect(!s.isSaved(existing.uri))
        #expect(!s.albums.map(\.id).contains("2"))
        #expect(s.filter("hunky", sort: .album).isEmpty)
    }

    @Test func savingATrackAddsItToSongsAndUnsavingRemovesIt() async {
        let (s, _) = await store()
        let t = makeTrack("t9", "New Song")
        await s.toggleSaved(t)
        #expect(s.tracks.first?.id == "t9")
        await s.toggleSaved(t)
        #expect(!s.tracks.contains { $0.id == "t9" })
    }

    @Test func failedSaveLeavesTheListsAlone() async {
        let (s, api) = await store()
        await api.setFailSave(true)
        await s.toggleSaved(makeAlbum("9", "Brand New", artist: "Zed"))
        let existing = s.albums.first { $0.id == "2" }!
        await s.toggleSaved(existing)
        #expect(s.albums.count == 5)
        #expect(!s.albums.map(\.id).contains("9"))
        #expect(s.lastError != nil)
    }

    @Test func refreshIfStaleSkipsARecentRefresh() async {
        let (s, api) = await store()
        await s.refreshIfStale(olderThan: .seconds(60))
        #expect(await api.savedAlbumsCalls == 1)
        await s.refreshIfStale(olderThan: .zero)
        #expect(await api.savedAlbumsCalls == 2)
    }

    @Test func refreshKeepsTheOldListUntilTheNewOneIsComplete() async {
        let (s, _) = await store()
        await s.refresh()
        #expect(s.albums.count == 5)
    }

    @Test func toggleSavedRevertsOnErrorAndReports() async {
        let (s, api) = await store()
        await api.setFailSave(true)
        await s.toggleSaved(uri: "spotify:album:1")
        #expect(s.isSaved("spotify:album:1"))
        #expect(s.lastError != nil)
    }
}

// MARK: - QueueItem factories

@Suite struct QueueItemFactoryTests {
    @Test func fromAlbum() {
        let album = makeAlbum("x", "Discovery", artist: "Daft Punk", art: "https://i/x.jpg")
        let tracks = [makeTrack("t1", "One"), makeTrack("t2", "Two")]
        let item = QueueItem.from(album: album, tracks: tracks)
        #expect(item.kind == .album(id: "x"))
        #expect(item.title == "Discovery")
        #expect(item.subtitle == "Daft Punk")
        #expect(item.artURL == URL(string: "https://i/x.jpg"))
        #expect(item.trackURIs == ["spotify:track:t1", "spotify:track:t2"])
    }

    @Test func fromPlaylistSkipsMissingAndLocalTracks() {
        let pl = makePlaylist("p", "Road trip", owner: "fede", art: "https://i/p.jpg")
        let local: Track = try! SpotifyAPI.decoder.decode(Track.self, from: Data("""
        {"id": null, "name": "Home demo", "uri": "spotify:local:a:b:c:1", "duration_ms": 1}
        """.utf8))
        let items = [playlistItem(makeTrack("t1", "One")), playlistItem(nil), playlistItem(local),
                     playlistItem(makeTrack("t2", "Two"))]
        let item = QueueItem.from(playlist: pl, items: items)
        #expect(item.kind == .playlist(id: "p"))
        #expect(item.title == "Road trip")
        #expect(item.subtitle == "by fede")
        #expect(item.artURL == URL(string: "https://i/p.jpg"))
        #expect(item.trackURIs == ["spotify:track:t1", "spotify:track:t2"])
    }

    @Test func fromAlbumStartingAtASong() {
        let album = makeAlbum("x", "Discovery", artist: "Daft Punk")
        let tracks = (1...5).map { makeTrack("t\($0)", "Song \($0)") }
        let item = QueueItem.from(album: album, tracks: tracks, startingAt: "spotify:track:t3")
        #expect(item.startIndex == 2)
        #expect(QueueItem.from(album: album, tracks: tracks).startIndex == nil)
        #expect(QueueItem.from(album: album, tracks: tracks, startingAt: "spotify:track:nope").startIndex == nil)
    }

    @Test func fromPlaylistStartingAtASongCountsOnlyPlayableRows() {
        let pl = makePlaylist("p", "Road trip")
        let local: Track = try! SpotifyAPI.decoder.decode(Track.self, from: Data("""
        {"id": null, "name": "Home demo", "uri": "spotify:local:a:b:c:1", "duration_ms": 1}
        """.utf8))
        let items = [playlistItem(local), playlistItem(nil), playlistItem(makeTrack("t1", "One")),
                     playlistItem(makeTrack("t2", "Two"))]
        #expect(QueueItem.from(playlist: pl, items: items, startingAt: "spotify:track:t2").startIndex == 1)
    }

    @Test func fromTrack() {
        let t = makeTrack("t1", "Get Lucky", artist: "Daft Punk", album: "RAM", art: "https://i/t.jpg")
        let item = QueueItem.from(track: t)
        #expect(item.kind == .track(id: "t1"))
        #expect(item.title == "Get Lucky")
        #expect(item.subtitle == "Daft Punk \u{2013} RAM")
        #expect(item.artURL == URL(string: "https://i/t.jpg"))
        #expect(item.trackURIs == ["spotify:track:t1"])
    }
}
