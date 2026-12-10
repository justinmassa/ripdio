import Foundation

/// Keeps macOS from napping RIPdio while it drives Spotify through its queue. RIPdio plays no
/// audio itself, so with its window hidden or covered macOS may stretch the once-a-second state
/// read by several seconds, and a song end read late looked like the user taking over (the album
/// stopped after a song). The coordinator holds one while its queue plays; tests use a fake.
@MainActor
public protocol PlaybackActivity: AnyObject {
    func begin()
    func end()
}

/// The real one: a user-initiated process activity, held between `begin` and `end`. It stops
/// App Nap only; idle system sleep stays allowed (Spotify's own audio holds sleep off while music
/// is heard; second review M-5).
@MainActor
public final class ProcessPlaybackActivity: PlaybackActivity {
    private var token: NSObjectProtocol?
    nonisolated static let options: ProcessInfo.ActivityOptions = .userInitiatedAllowingIdleSystemSleep

    public init() {}

    public func begin() {
        guard token == nil else { return }
        token = ProcessInfo.processInfo.beginActivity(options: Self.options,
                                                      reason: "Playing the RIPdio queue in Spotify")
    }

    public func end() {
        guard let token else { return }
        ProcessInfo.processInfo.endActivity(token)
        self.token = nil
    }
}
