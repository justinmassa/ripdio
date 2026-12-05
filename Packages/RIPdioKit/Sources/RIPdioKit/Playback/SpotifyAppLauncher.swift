import AppKit

public protocol SpotifyAppLaunching: Sendable {
    func isInstalled() -> Bool
    func launchHidden() async throws
}

public struct SpotifyAppLauncher: SpotifyAppLaunching {
    public static let bundleID = "com.spotify.client"

    public init() {}

    public func isInstalled() -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) != nil
    }

    public func launchHidden() async throws {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) else {
            throw PlaybackEngineError.spotifyNotInstalled
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
    }
}
