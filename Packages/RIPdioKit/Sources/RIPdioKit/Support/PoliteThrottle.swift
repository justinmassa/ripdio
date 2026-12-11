import Foundation

public typealias MusicBrainzThrottle = PoliteThrottle

public enum MusicBrainz {
    /// MusicBrainz asks every client to identify itself; requests without this are throttled harder.
    public static let userAgent = RIPdioKit.userAgent
}

/// Keeps requests to one service at least `interval` apart across everything in the app that calls
/// it. Production shares `.musicBrainz`, `.listenBrainz` and `.wikimedia`; tests make their own.
public actor PoliteThrottle {
    public static let musicBrainz = PoliteThrottle()
    public static let listenBrainz = PoliteThrottle()
    /// Wikidata and Wikipedia (artist bios): at most two requests a second.
    public static let wikimedia = PoliteThrottle(interval: 0.5)
    /// The MusicBrainz throttle (blur art and new-release lookups).
    public static var shared: PoliteThrottle { musicBrainz }

    private let interval: Duration
    private let sleep: @Sendable (Double) async -> Void
    private var last: ContinuousClock.Instant?

    /// - Parameter sleep: waits the given seconds; injected so tests don't pause.
    public init(interval: Double = 1.0,
                sleep: @escaping @Sendable (Double) async -> Void = { s in try? await Task.sleep(for: .seconds(s)) }) {
        self.interval = .seconds(interval)
        self.sleep = sleep
    }

    /// Returns when the caller may send its request. The slot is reserved before suspending, so
    /// concurrent callers (actor reentrancy) each get their own later slot.
    public func wait() async {
        let clock = ContinuousClock()
        let now = clock.now
        let next = max(now, last.map { $0 + interval } ?? now)
        last = next
        guard next > now else { return }
        let d = now.duration(to: next)
        await sleep(Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)
    }
}
