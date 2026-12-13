import Foundation

/// What the Stations screen says when a station can't start: You FM before anything is asked
/// (it is made from the library, so an empty or blocked library is the reason), and any station
/// after its build failed. Never silent: every outcome is one plain line.
public enum StationMessages {
    /// Why You FM can't start right now, or nil when it can try. Asks nothing of anyone.
    /// - Parameters:
    ///   - libraryIsEmpty: no saved songs, saved albums or followed artists are held.
    ///   - isLoading: a library read is running now.
    ///   - libraryBlockedUntil: when Spotify's daily limit for the library comes back, nil when not spent.
    ///   - loadError: why the last library read stopped, if it did.
    ///   - signedIn: a Spotify sign-in is stored; signed out, the library is empty because it was
    ///     forgotten, not because nothing is saved (second review M3).
    ///   - libraryLoaded: a library read has finished at least one list, so "empty" is an answer;
    ///     false in the moment after launch before the first read starts.
    public static func youFMBlocker(libraryIsEmpty: Bool, isLoading: Bool, libraryBlockedUntil: Date?,
                                    loadError: UserFacingError?, signedIn: Bool = true, libraryLoaded: Bool = true,
                                    now: Date = Date()) -> UserFacingError? {
        guard libraryIsEmpty else { return nil }
        if !signedIn {
            return UserFacingError(message: "You FM is made from your library. Sign in to Spotify first.",
                                   actionTitle: "Open Spotify setup", action: .spotifySetup)
        }
        if let until = libraryBlockedUntil, until > now {
            let blocked = UserFacingError.quotaBlocked(.library, until: until, now: now).message
            return UserFacingError(message: "You FM is made from your library. \(blocked)")
        }
        if isLoading || (!libraryLoaded && loadError == nil) {
            return UserFacingError(message: "You FM is made from your library, which is still loading. Try again in a moment.")
        }
        if let loadError {
            return UserFacingError(message: "You FM is made from your library, which didn\u{2019}t load. \(loadError.message)",
                                   actionTitle: loadError.actionTitle, action: loadError.action)
        }
        return UserFacingError(message: "You FM is made from your library, and it\u{2019}s empty. Heart some albums or songs, or follow an artist on Spotify.")
    }

    /// The line shown when building a station failed. A known cause (Spotify's daily limit,
    /// sign-in, no connection) is said precisely; nothing found names the station.
    public static func failure(_ error: Error, kind: StationKind) -> UserFacingError {
        if let precise = UserFacingError.precise(error) { return precise }
        if case StationError.empty = error {
            switch kind {
            case .youFM:
                return UserFacingError(message: "Couldn\u{2019}t find songs for You FM. Try again in a moment.")
            case .label(_, let name):
                return UserFacingError(message: "Couldn\u{2019}t find songs from \(name) on Spotify.")
            case .artist(let name), .autoPlay(let name):
                return UserFacingError(message: "Couldn\u{2019}t find songs for a \(name) station.")
            }
        }
        return UserFacingError(message: "Couldn\u{2019}t build this station. Try again in a moment.")
    }
}
