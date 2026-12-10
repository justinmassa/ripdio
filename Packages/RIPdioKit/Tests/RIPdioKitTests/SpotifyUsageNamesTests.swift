import Foundation
import Testing
@testable import RIPdioKit

/// F07/F60/F75: Settings showed "Blocked: /artists/{id}/albums", "/me" and "/search: 57" in code
/// font. F59: the quota Check said "It comes back at 8:33 AM. Try again in a minute".
@Suite struct SpotifyUsageNamesTests {
    typealias N = SpotifyUsageNames

    @Test func blockKeysReadAsPlainNames() {
        #expect(N.plain("/artists/{id}/albums") == "artist pages")
        #expect(N.plain("/me") == "your profile")
        #expect(N.plain("library") == "your library")
        // Songs still start while it is spent (over AppleScript, Spotify's window flashing), so
        // the block names what is actually lost (second review library M4).
        #expect(N.plain("player") == "starting songs without Spotify\u{2019}s window")
        #expect(N.plain("search") == "search")
        #expect(N.plain("/me/player/recently-played") == "recently played")
        // Old keys from before groups existed, as still found on the test Mac.
        #expect(N.plain("artists/{id}/albums") == "artist pages")
        #expect(N.plain("me") == "your profile")
    }

    @Test func everyEndpointRIPdioCallsHasAPlainName() {
        let endpoints = ["/albums/{id}", "/albums/{id}/tracks", "/artists/{id}", "/artists/{id}/albums", "/me",
                         "/me/albums", "/me/following", "/me/library", "/me/library/contains", "/me/player",
                         "/me/player/devices", "/me/player/next", "/me/player/pause", "/me/player/play",
                         "/me/player/previous", "/me/player/recently-played", "/me/player/repeat", "/me/player/seek",
                         "/me/player/shuffle", "/me/player/volume", "/me/playlists", "/me/top/artists",
                         "/me/top/tracks", "/me/tracks", "/playlists/{id}/items", "/search"]
        for e in endpoints {
            let name = N.plain(e)
            #expect(!name.contains("/") && !name.contains("{") && !name.isEmpty, "\(e) -> \(name)")
        }
    }

    @Test func unknownEndpointsNeverShowARawPath() {
        let name = N.plain("/browse/new-releases/{id}")
        #expect(!name.contains("/") && !name.contains("{"))
        #expect(name == "browse new releases")
    }

    @Test func countsMergeUnderOneNameAndSortBiggestFirst() {
        let rows = N.counts(["/search": 57, "/albums/{id}/tracks": 6, "/albums/{id}": 2, "/artists/{id}": 1,
                             "/artists/{id}/albums": 3])
        #expect(rows.map(\.name) == ["search", "album songs", "artist pages", "albums"])
        #expect(rows.map(\.count) == [57, 6, 4, 2])
    }

    @Test func blocksAreSortedByName() {
        let t = Date(timeIntervalSince1970: 1_000)
        let rows = N.blocks(["search": t, "/me": t, "/artists/{id}/albums": t.addingTimeInterval(60), "library": t])
        #expect(rows.map(\.name) == ["artist pages", "search", "your library", "your profile"])
        #expect(rows.first?.until == t.addingTimeInterval(60))
    }

    @Test func theQuotaCheckNeverSaysTryAgainInAMinute() {
        let r = SetupChecks.spotifyProblem(SpotifyError.rateLimited(retryAfter: 3_600, quotaExceeded: true))
        guard case .problem(let message, let fix) = r else { Issue.record("expected a problem"); return }
        #expect(message.contains("comes back"))
        #expect(!fix.lowercased().contains("try again in a minute"))
        #expect(fix == SetupChecks.Fix.quotaWait)
    }
}
