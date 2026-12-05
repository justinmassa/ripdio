import Foundation

/// Where an error's action button sends the user.
public enum SettingsDestination: Sendable, Equatable {
    case spotifySetup, lastfm, ai
}

/// A message safe to show in the UI, with an optional fix-it action.
public struct UserFacingError: Sendable, Equatable {
    public var message: String
    public var actionTitle: String?
    public var action: SettingsDestination?

    public init(message: String, actionTitle: String? = nil, action: SettingsDestination? = nil) {
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    /// The one place Spotify and engine errors become user copy.
    public init(_ error: Error) {
        switch error {
        case SpotifyError.premiumRequired:
            self.init(message: "Spotify Premium is required to play music.")
        case SpotifyError.forbidden:
            self.init(message: "Add your Spotify account under User Management in your Spotify developer app.",
                      actionTitle: "Open Spotify setup", action: .spotifySetup)
        case SpotifyError.unauthorized:
            self.init(message: "Sign in to Spotify again.", actionTitle: "Open Spotify setup", action: .spotifySetup)
        case PlaybackEngineError.spotifyNotInstalled:
            self.init(message: "Install Spotify for Mac, open it once and sign in.",
                      actionTitle: "Open Spotify setup", action: .spotifySetup)
        case PlaybackEngineError.deviceNotFound:
            self.init(message: "Open Spotify once and sign in, then try again.")
        case SpotifyError.rateLimited:
            self.init(message: "Spotify is busy. Trying again in a moment.")
        default:
            self.init(message: "Something went wrong talking to Spotify.")
        }
    }

    static let unplayableRun = UserFacingError(
        message: "Couldn't play the next few songs. Skipping ahead didn't help.")
}
