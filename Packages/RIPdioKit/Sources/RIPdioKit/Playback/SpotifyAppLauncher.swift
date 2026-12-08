import AppKit

public protocol SpotifyAppLaunching: Sendable {
    func isInstalled() -> Bool
    func launchHidden() async throws
    /// Spotify is the app the person is using right now.
    func spotifyIsFrontmost() -> Bool
    /// Spotify's `play track` brings its window forward and takes the keyboard. For `seconds`
    /// after a play RIPdio sent, puts it back: hides Spotify whenever it comes to the front.
    func keepInBackground(seconds: Double)
}

public extension SpotifyAppLaunching {
    func spotifyIsFrontmost() -> Bool { false }
    func keepInBackground(seconds: Double) {}
}

public struct SpotifyAppLauncher: SpotifyAppLaunching {
    public static let bundleID = "com.spotify.client"

    public init() {}

    public func isInstalled() -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) != nil
    }

    public func spotifyIsFrontmost() -> Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.bundleID
    }

    public func keepInBackground(seconds: Double) {
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if let spotify = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first,
                   spotify.isActive {
                    // Hiding hands the keyboard back to the app that had it (usually RIPdio).
                    spotify.hide()
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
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
