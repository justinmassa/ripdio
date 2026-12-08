import Foundation
import Testing
@testable import RIPdioKit

/// A library whose every call fails with Spotify's daily-limit answer.
private actor QuotaLibraryAPI: LibraryAPI {
    private(set) var setSavedCalls = 0
    private let quota = SpotifyError.rateLimited(retryAfter: 3600, quotaExceeded: true)
    func savedAlbums(offset: Int) async throws -> Page<SavedAlbum> { throw quota }
    func savedTracks(offset: Int) async throws -> Page<SavedTrack> { throw quota }
    func followedArtists(after: String?) async throws -> Page<Artist> { throw quota }
    func myPlaylists(offset: Int) async throws -> Page<Playlist> { throw quota }
    func setSaved(_ uris: [String], saved: Bool) async throws { setSavedCalls += 1; throw quota }
    func isSaved(_ uris: [String]) async throws -> [Bool] { throw quota }
}

@MainActor @Suite struct LibraryQuotaTests {
    @Test func checkSavedQuotaErrorIsNotSilent() async {
        let s = LibraryStore(api: QuotaLibraryAPI())
        await s.checkSaved(["spotify:track:x"])
        #expect(s.heartsBlockedUntil != nil)
        #expect(s.lastError?.message.contains("daily limit") == true)
    }

    @Test func toggleWhileBlockedSaysWhy() async {
        let api = QuotaLibraryAPI()
        let s = LibraryStore(api: api, quotaBlockedUntil: { Date().addingTimeInterval(3600) })
        await s.toggleSaved(uri: "spotify:track:x")
        #expect(await api.setSavedCalls == 0)
        #expect(!s.isSaved("spotify:track:x"))
        #expect(s.lastError?.message.contains("daily limit for Liked Songs") == true)
        #expect(s.heartsBlockedUntil != nil)
    }

    @Test func toggleQuotaErrorSaysWhy() async {
        let s = LibraryStore(api: QuotaLibraryAPI())
        await s.toggleSaved(uri: "spotify:track:x")
        #expect(!s.isSaved("spotify:track:x"))
        let message = s.lastError?.message ?? ""
        #expect(message.contains("daily limit"))
        #expect(!message.contains("Try again"))
    }

    @Test func notBlockedByDefault() {
        let s = LibraryStore(api: QuotaLibraryAPI())
        #expect(s.heartsBlockedUntil == nil)
    }
}
