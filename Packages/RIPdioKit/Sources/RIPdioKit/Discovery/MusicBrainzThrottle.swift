import Foundation

public enum MusicBrainz {
    /// MusicBrainz asks every client to identify itself; requests without this are throttled harder.
    public static let userAgent = "RIPdio/\(RIPdioKit.version) ( https://github.com/ripdio )"
}

/// Keeps MusicBrainz requests at least one second apart across everything in the app that calls it
/// (blur art lookups, new releases). Production shares `.shared`; tests make their own.
public actor MusicBrainzThrottle {
    public static let shared = MusicBrainzThrottle()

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
