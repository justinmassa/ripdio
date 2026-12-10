import Foundation
import Testing
@testable import RIPdioKit

/// Second review, discovery I2: an artist page read in full is kept for the session (an hour).
@MainActor @Suite struct ArtistPageCacheTests {
    private static let artist = try! SpotifyAPI.decoder.decode(Artist.self, from: Data(
        #"{"id":"ar","name":"Pelican","uri":"spotify:artist:ar","images":[],"genres":[]}"#.utf8))

    private static func full() -> ArtistDiscography {
        var d = ArtistDiscography()
        d.sections = [.init(title: "Albums", albums: [Make.album("a1", "A1", artist: "Pelican")])]
        return d
    }

    @Test func aFullPageIsKeptForAnHour() {
        let clock = LockedBox(Date(timeIntervalSince1970: 1_800_000_000))
        let cache = ArtistPageCache(now: { clock.value })
        cache.store(id: "ar", artist: Self.artist, discography: Self.full())
        #expect(cache.entry(id: "ar")?.discography.sections.count == 1)
        clock.mutate { $0 += 3_599 }
        #expect(cache.entry(id: "ar") != nil)
        clock.mutate { $0 += 2 }
        #expect(cache.entry(id: "ar") == nil)
    }

    @Test func aPageWithAProblemIsNotKept() {
        let cache = ArtistPageCache()
        var d = Self.full()
        d.problem = UserFacingError(message: "Couldn\u{2019}t load this artist\u{2019}s albums. Try again in a moment.")
        cache.store(id: "ar", artist: Self.artist, discography: d)
        #expect(cache.entry(id: "ar") == nil)
    }

    @Test func signOutForgetsEverything() {
        let cache = ArtistPageCache()
        cache.store(id: "ar", artist: Self.artist, discography: Self.full())
        cache.removeAll()
        #expect(cache.entry(id: "ar") == nil)
    }
}
