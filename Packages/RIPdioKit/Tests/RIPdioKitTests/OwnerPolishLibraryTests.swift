import Foundation
import Testing
@testable import RIPdioKit

// Owner polish (2026-12-10): "Couldn't load your library. Check your connection." at launch while
// every request answered 200. The cause was a followed playlist whose owner Spotify sends as
// `"id": null`, which failed the decode of the whole /me/playlists page.

@Suite struct NullPlaylistOwnerTests {
    /// The shape Spotify sent (values replaced): owner id, uri and display name all null.
    static let page = """
    {"href": "https://api.spotify.com/v1/me/playlists?offset=50&limit=50", "limit": 50, "next": null,
     "offset": 50, "previous": null, "total": 52, "items": [
      {"collaborative": false, "id": "p1", "name": "Mine", "uri": "spotify:playlist:p1", "images": null,
       "snapshot_id": "s1", "owner": {"id": "me", "display_name": "Me", "uri": "spotify:user:me"},
       "items": {"total": 3}},
      {"collaborative": false, "id": "p2", "name": "Followed", "uri": "spotify:playlist:p2", "images": [],
       "snapshot_id": "s2", "public": true, "type": "playlist",
       "owner": {"display_name": null, "href": "https://api.spotify.com/v1/users/null", "id": null,
                 "type": "user", "uri": null},
       "items": {"total": 69}}
     ]}
    """

    @Test func aPlaylistWhoseOwnerHasNoIDStillDecodes() throws {
        let page = try SpotifyAPI.decoder.decode(Page<Playlist>.self, from: Data(Self.page.utf8))
        #expect(page.items.map(\.id) == ["p1", "p2"])
        let followed = page.items[1]
        #expect(followed.ownerID == "")
        #expect(followed.ownerName == Playlist.unknownOwnerName)
        #expect(followed.trackCount == 69)
    }

    /// It round-trips through the library file on disk.
    @Test func itSurvivesTheDiskRoundTrip() throws {
        let page = try SpotifyAPI.decoder.decode(Page<Playlist>.self, from: Data(Self.page.utf8))
        let data = try JSONEncoder().encode(page.items[1])
        let back = try JSONDecoder().decode(Playlist.self, from: data)
        #expect(back == page.items[1])
    }

    /// A body that doesn't decode is described by kind, type and JSON path, never by value.
    @Test func aDecodeFailureNamesThePath() {
        let json = #"{"items": [{"id": "x", "name": "Secret Name", "uri": "u", "owner": {"id": 5}}], "total": 1}"#
        struct Owner: Decodable { let id: String }
        struct Row: Decodable { let id: String; let owner: Owner }
        struct Body: Decodable { let items: [Row] }
        do {
            _ = try JSONDecoder().decode(Body.self, from: Data(json.utf8))
            Issue.record("expected a decoding error")
        } catch {
            let s = SpotifyAPI.decodingSummary(error)
            #expect(s == "typeMismatch String at items[0].owner.id")
            #expect(!s.contains("Secret"))
        }
    }
}

/// Library reads where only playlists fail, after a first load that worked.
private actor PlaylistsFailAPI: LibraryAPI {
    var playlistsError: Error?
    private(set) var playlistCalls = 0
    func set(_ e: Error?) { playlistsError = e }

    func savedAlbums(offset: Int) async throws -> Page<SavedAlbum> { Page(items: [], next: nil, total: 0) }
    func savedTracks(offset: Int) async throws -> Page<SavedTrack> { Page(items: [], next: nil, total: 0) }
    func followedArtists(after: String?) async throws -> Page<Artist> { Page(items: [], next: nil, total: 0) }
    func myPlaylists(offset: Int) async throws -> Page<Playlist> {
        playlistCalls += 1
        if offset > 0, let playlistsError { throw playlistsError }
        let items = [makePlaylist(offset == 0 ? "a" : "b", offset == 0 ? "A" : "B")]
        return Page(items: items, next: offset == 0 ? URL(string: "https://x/next") : nil, total: 2)
    }
    func setSaved(_ uris: [String], saved: Bool) async throws {}
    func isSaved(_ uris: [String]) async throws -> [Bool] { uris.map { _ in false } }
}

@MainActor @Suite struct LibraryFailureWordingTests {
    /// The live case: playlists already loaded, page 2 fails to decode. The library on screen is
    /// fine, so no strip, and the playlists stay as they were.
    @Test func anUnreadablePageOfAnIntactListShowsNothing() async {
        let api = PlaylistsFailAPI()
        let s = LibraryStore(api: api)
        await s.refresh()
        #expect(s.playlists.map(\.id) == ["a", "b"])
        await api.set(SpotifyError.decoding("valueNotFound"))
        await s.refresh()
        #expect(s.loadError == nil)
        #expect(s.playlists.map(\.id) == ["a", "b"])
    }

    /// A stale strip clears once nothing shown failed.
    @Test func aSilentFailureLetsAnOldStripClear() async {
        let api = PlaylistsFailAPI()
        let s = LibraryStore(api: api)
        await s.refresh()
        s.loadError = UserFacingError(message: "old")
        await api.set(SpotifyError.server(502))
        await s.refresh()
        #expect(s.loadError == nil)
    }

    /// The same failure on a first load (nothing on screen) says what happened, precisely.
    @Test func anUnreadableFirstLoadSaysSoWithoutBlamingTheConnection() async {
        let api = PlaylistsFailAPI()
        await api.set(SpotifyError.decoding("valueNotFound"))
        let s = LibraryStore(api: api)
        await s.refresh()
        #expect(s.loadError?.message == "Spotify sent part of your library in a form RIPdio can\u{2019}t read. RIPdio tries again at the next sync.")
    }

    /// A real connection failure still says so, intact or not.
    @Test func aConnectionFailureStillSaysCheckYourConnection() async {
        let api = PlaylistsFailAPI()
        let s = LibraryStore(api: api)
        await s.refresh()
        await api.set(URLError(.notConnectedToInternet))
        await s.refresh()
        #expect(s.loadError?.message == "Couldn't reach Spotify. Check your connection.")
    }

    @Test(arguments: [SpotifyError.decoding("x"), SpotifyError.server(500), SpotifyError.notFound])
    func nonNetworkCausesNeverSayCheckYourConnection(error: SpotifyError) {
        #expect(LibraryStore.loadFailureMessage(error, intact: true) == nil)
        let shown = LibraryStore.loadFailureMessage(error, intact: false)
        #expect(shown != nil)
        #expect(shown?.message.contains("connection") == false)
    }

    /// Causes the person can act on show even when the list is intact.
    @Test func actionableCausesStillShowWhenIntact() {
        #expect(LibraryStore.loadFailureMessage(SpotifyError.forbidden(reason: nil), intact: true)?.action == .spotifySetup)
        #expect(LibraryStore.loadFailureMessage(SpotifyAuthError.refreshFailed(status: 400), intact: true)?.message
                == "Sign in to Spotify again.")
    }
}
