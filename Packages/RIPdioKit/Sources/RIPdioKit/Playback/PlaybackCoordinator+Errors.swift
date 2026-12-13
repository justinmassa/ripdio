import Foundation

/// Where an error's action button sends the user.
public enum SettingsDestination: Sendable, Equatable {
    case spotifySetup, listenBrainz, ai
}

/// A message safe to show in the UI, with an optional fix-it action.
public struct UserFacingError: Sendable, Equatable {
    public var message: String
    public var actionTitle: String?
    public var action: SettingsDestination?

    /// macOS hasn't answered whether RIPdio may control the Spotify app. Seen live: its
    /// permission service hangs and never shows the question until the Mac restarts, so the copy
    /// says what's happening and what fixes it, not "click Allow" on a dialog that isn't there.
    public static let permissionWaitingMessage = "RIPdio can\u{2019}t control the Spotify app right now, so it\u{2019}s playing through Spotify\u{2019}s web connection (this uses Spotify\u{2019}s daily limit). Restarting your Mac usually fixes this; then press Play and click OK when macOS asks."

    public init(message: String, actionTitle: String? = nil, action: SettingsDestination? = nil) {
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    /// The one place Spotify, sign-in and engine errors become user copy. Unknown causes get the
    /// player's generic line; screens with their own wording use `init(_:fallback:)`.
    public init(_ error: Error) {
        self = Self.precise(error) ?? UserFacingError(message: "Something went wrong talking to Spotify.")
    }

    /// The precise copy when the cause is known (sign-in, User Management, Premium, rate limit,
    /// network, Spotify not installed or not showing up), else `fallback` ("Couldn't load Home.
    /// Check your connection."). Used by discovery, the library and the play path.
    public init(_ error: Error, fallback: String) {
        self = Self.precise(error) ?? UserFacingError(message: fallback)
    }

    /// Nil for causes with no precise copy (and for cancellation, which callers ignore).
    public static func precise(_ error: Error) -> UserFacingError? {
        if isSignInRequired(error) {
            return UserFacingError(message: "Sign in to Spotify again.", actionTitle: "Open Spotify setup",
                                   action: .spotifySetup)
        }
        switch error {
        case SpotifyError.premiumRequired:
            return UserFacingError(message: "Spotify Premium is required to play music.")
        case SpotifyError.appOwnerPremiumRequired:
            return UserFacingError(message: "Spotify needs Premium on the account that owns your Spotify developer app.",
                                   actionTitle: "Open Spotify setup", action: .spotifySetup)
        case SpotifyError.forbidden:
            return UserFacingError(message: "Add your Spotify account under User Management in your Spotify developer app. The account that owns the app also needs Premium.",
                                   actionTitle: "Open Spotify setup", action: .spotifySetup)
        case PlaybackEngineError.spotifyNotInstalled:
            return UserFacingError(message: "Install Spotify for Mac, open it once and sign in.",
                                   actionTitle: "Open Spotify setup", action: .spotifySetup)
        case PlaybackEngineError.spotifyNotReady:
            return UserFacingError(message: "Spotify isn\u{2019}t ready. Open Spotify and make sure you\u{2019}re signed in.")
        case PlaybackEngineError.adPlaying:
            return UserFacingError(message: "Spotify is playing an ad. RIPdio carries on when it ends.")
        case PlaybackEngineError.deviceNotFound, SpotifyError.noActiveDevice:
            return UserFacingError(message: "Open Spotify once and sign in, then try again.")
        case SpotifyScriptError.timedOut:
            return UserFacingError(message: "Spotify didn\u{2019}t answer in time. Try again in a moment.")
        case SpotifyScriptError.notRunning:
            return UserFacingError(message: "Spotify isn\u{2019}t open. Press play to start it again.")
        case SpotifyScriptError.permissionPending:
            return UserFacingError(message: UserFacingError.permissionWaitingMessage)
        case SpotifyScriptError.notPermitted:
            return UserFacingError(message: "RIPdio isn\u{2019}t allowed to control Spotify. Allow it in System Settings, Privacy & Security, Automation.")
        case SpotifyScriptError.failed:
            return UserFacingError(message: "Spotify didn\u{2019}t do that. Try again, or quit and reopen Spotify.")
        case SpotifyError.rateLimited(let seconds, quotaExceeded: true):
            return UserFacingError(message: quotaMessage(resetIn: seconds))
        case SpotifyError.rateLimited:
            return UserFacingError(message: "Spotify is busy. Trying again in a moment.")
        case DiscoveryError.serviceBusy(.musicBrainz):
            return UserFacingError(message: "MusicBrainz, where RIPdio gets genres and labels, is busy right now. Try again in a few minutes.")
        case DiscoveryError.serviceBusy(.listenBrainz):
            return UserFacingError(message: "ListenBrainz, where RIPdio gets listening data, is busy right now. Try again in a few minutes.")
        case DiscoveryError.network:
            return UserFacingError(message: "Couldn't connect. Check your connection.")
        case let e as URLError where e.code != .cancelled:
            return UserFacingError(message: "Couldn't reach Spotify. Check your connection.")
        default:
            return nil
        }
    }

    /// The sign-in is gone: signed out, or Spotify rejected the refresh token (revoked app,
    /// 400 `invalid_grant`, or 401). A 5xx or no answer from the token endpoint is not this.
    public static func isSignInRequired(_ error: Error) -> Bool {
        switch error {
        case SpotifyAuthError.notSignedIn, SpotifyError.unauthorized: true
        case SpotifyAuthError.refreshFailed(let status): status == 400 || status == 401
        default: false
        }
    }

    static let unplayableRun = UserFacingError(
        message: "Couldn't play the next few songs. Skipping ahead didn't help.")
}

/// Spotify's daily request allowance for the developer account is spent (429 QUOTA_EXCEEDED).
func quotaMessage(resetIn seconds: Int, now: Date = Date()) -> String {
    let reset = now.addingTimeInterval(TimeInterval(seconds))
    let time = reset.formatted(date: .omitted, time: .shortened)
    let when = Calendar.current.isDate(reset, inSameDayAs: now) ? "at \(time)" : "tomorrow at \(time)"
    return "Spotify\u{2019}s daily limit for your developer account is used up. It comes back \(when)."
}

/// The part of the app a spent Spotify allowance blocks, for the plain "blocked until" message.
public enum QuotaFeature: String, Sendable {
    case library, hearts, playlists, search, remotePlayback, artistPages

    var phrase: String {
        switch self {
        case .library: "your library"
        case .hearts: "Liked Songs"
        case .playlists: "playlists"
        case .search: "search"
        case .remotePlayback: "other devices"
        case .artistPages: "artist pages"
        }
    }

    var stillWorks: String {
        self == .remotePlayback ? "Music on this Mac keeps playing." : "Playing music still works."
    }
}

extension UserFacingError {
    /// The message is about Spotify's daily limit (it clears when the limit lifts). Every quota
    /// message starts with it; others (the permission strip) may mention the limit in passing.
    public var isQuotaMessage: Bool { message.hasPrefix("Spotify\u{2019}s daily limit") }

    /// "Spotify's daily limit for Liked Songs is used up until 3:40 PM. Playing music still works."
    /// The time carries a short date when it isn't today.
    public static func quotaBlocked(_ feature: QuotaFeature, until: Date, now: Date = Date()) -> UserFacingError {
        let time = until.formatted(date: .omitted, time: .shortened)
        let when = Calendar.current.isDate(until, inSameDayAs: now)
            ? time : "\(time) on \(until.formatted(.dateTime.month(.abbreviated).day()))"
        return UserFacingError(message: "Spotify\u{2019}s daily limit for \(feature.phrase) is used up until \(when). \(feature.stillWorks)")
    }
}
