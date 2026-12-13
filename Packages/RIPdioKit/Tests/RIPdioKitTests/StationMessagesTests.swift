import Foundation
import Testing
@testable import RIPdioKit

@Suite struct StationMessagesTests {
    private static let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 7))!

    @Test func youFMWithALibraryHasNoBlocker() {
        #expect(StationMessages.youFMBlocker(libraryIsEmpty: false, isLoading: true,
                                             libraryBlockedUntil: Self.now.addingTimeInterval(3600),
                                             loadError: nil, now: Self.now) == nil)
    }

    @Test func youFMWithAnEmptyBlockedLibrarySaysTheLimitAndWhen() {
        let until = Self.now.addingTimeInterval(5400)
        let e = StationMessages.youFMBlocker(libraryIsEmpty: true, isLoading: false, libraryBlockedUntil: until,
                                             loadError: nil, now: Self.now)
        #expect(e?.message.hasPrefix("You FM is made from your library. Spotify\u{2019}s daily limit for your library is used up until ") == true)
        #expect(e?.message.contains(until.formatted(date: .omitted, time: .shortened)) == true)
    }

    @Test func youFMWhileTheLibraryLoadsSaysSo() {
        let e = StationMessages.youFMBlocker(libraryIsEmpty: true, isLoading: true, libraryBlockedUntil: nil,
                                             loadError: nil, now: Self.now)
        #expect(e?.message.contains("still loading") == true)
    }

    @Test func youFMAfterAFailedLoadCarriesTheLoadError() {
        let load = UserFacingError(message: "Sign in to Spotify again.", actionTitle: "Open Spotify setup", action: .spotifySetup)
        let e = StationMessages.youFMBlocker(libraryIsEmpty: true, isLoading: false, libraryBlockedUntil: nil,
                                             loadError: load, now: Self.now)
        #expect(e?.message.hasSuffix("Sign in to Spotify again.") == true)
        #expect(e?.action == .spotifySetup)
    }

    @Test func youFMWithATrulyEmptyLibraryAsksForHearts() {
        let e = StationMessages.youFMBlocker(libraryIsEmpty: true, isLoading: false,
                                             libraryBlockedUntil: Self.now.addingTimeInterval(-60),   // expired
                                             loadError: nil, now: Self.now)
        #expect(e?.message.contains("it\u{2019}s empty") == true)
    }

    @Test func labelStationTitleAndNoSeedArtist() {
        let kind = StationKind.label(id: "L", name: "Sub Pop Records")
        #expect(kind.displayTitle == "Sub Pop Records station")
        #expect(kind.seedArtist == nil)
    }

    @Test func failuresArePrecise() {
        let quota = StationMessages.failure(SpotifyError.rateLimited(retryAfter: 600, quotaExceeded: true), kind: .youFM)
        #expect(quota.message.hasPrefix("Spotify\u{2019}s daily limit"))
        #expect(StationMessages.failure(StationError.empty, kind: .artist(name: "Pelican")).message
                == "Couldn\u{2019}t find songs for a Pelican station.")
        #expect(StationMessages.failure(StationError.empty, kind: .youFM).message.contains("You FM"))
        #expect(StationMessages.failure(StationError.empty, kind: .label(id: "L", name: "Sub Pop Records")).message
                == "Couldn\u{2019}t find songs from Sub Pop Records on Spotify.")
        #expect(StationMessages.failure(URLError(.notConnectedToInternet), kind: .youFM).message
                == "Couldn't reach Spotify. Check your connection.")
    }
}

/// Second review, discovery M3: signed out, You FM never says the library is empty.
@Suite struct YouFMSignedOutTests {
    @Test func signedOutAsksToSignIn() {
        let e = StationMessages.youFMBlocker(libraryIsEmpty: true, isLoading: false, libraryBlockedUntil: nil,
                                             loadError: nil, signedIn: false)
        #expect(e?.message == "You FM is made from your library. Sign in to Spotify first.")
        #expect(e?.action == .spotifySetup)
    }

    /// Signed in with an empty library that hasn't started loading yet (just after launch): not
    /// "empty" either.
    @Test func notYetLoadedIsNotEmpty() {
        let e = StationMessages.youFMBlocker(libraryIsEmpty: true, isLoading: false, libraryBlockedUntil: nil,
                                             loadError: nil, signedIn: true, libraryLoaded: false)
        #expect(e?.message.contains("still loading") == true)
    }
}
