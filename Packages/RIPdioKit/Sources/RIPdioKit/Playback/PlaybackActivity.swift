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

/// The real one: a `.userInitiated` process activity, held between `begin` and `end`.
@MainActor
public final class ProcessPlaybackActivity: PlaybackActivity {
    private var token: NSObjectProtocol?

    public init() {}

    public func begin() {
        guard token == nil else { return }
        token = ProcessInfo.processInfo.beginActivity(options: .userInitiated,
                                                      reason: "Playing the RIPdio queue in Spotify")
    }

    public func end() {
        guard let token else { return }
        ProcessInfo.processInfo.endActivity(token)
        self.token = nil
    }
}
