import Foundation
import os

private let quotaLog = Logger(subsystem: "app.ripdio", category: "quota")

/// Notices when Spotify's daily limit lifts, with a timer to the block's end time (never by
/// asking Spotify): at each end it calls `onLifted` once, then waits for the next block, if any.
/// Blocks that end within `coalesce` of the soonest one (Spotify's groups often trip together and
/// end seconds apart) are waited out together, so they cost one retry, not one each.
/// `arm()` again whenever a new block is recorded (`SpotifyQuota.blocksChanged`) or at launch.
@MainActor
public final class QuotaLiftWatcher {
    /// A little after the end time, so the block reads as expired when `onLifted` runs.
    static let slack: TimeInterval = 2
    static let coalesce: TimeInterval = 5 * 60

    private let ends: @Sendable () -> [Date]
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async -> Void
    private let onLifted: @MainActor () -> Void
    private var task: Task<Void, Never>?
    private var armedFor: Date?

    /// - Parameter ends: when each spent allowance comes back (expired ones are ignored).
    public init(ends: @escaping @Sendable () -> [Date],
                now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                onLifted: @escaping @MainActor () -> Void) {
        self.ends = ends
        self.now = now
        self.sleep = sleep
        self.onLifted = onLifted
    }

    public convenience init(quota: SpotifyQuota, onLifted: @escaping @MainActor () -> Void) {
        self.init(ends: { Array(quota.activeBlocks.values) }, onLifted: onLifted)
    }

    /// The timer for the soonest block's end, replacing one set for a later time. Does nothing
    /// while no block is spent, or when it is already set for that time.
    public func arm() {
        let t = now()
        let pending = ends().filter { $0 > t }
        guard let soonest = pending.min() else { return }
        let end = pending.filter { $0 <= soonest.addingTimeInterval(Self.coalesce) }.max() ?? soonest
        if let armedFor, armedFor <= end, task != nil { return }
        task?.cancel()
        armedFor = end
        let wait = max(0, end.timeIntervalSince(now())) + Self.slack
        quotaLog.notice("Spotify limit timer set for \(end.formatted(date: .omitted, time: .shortened), privacy: .public)")
        task = Task { [weak self, sleep] in
            await sleep(.milliseconds(Int(wait * 1000)))
            guard !Task.isCancelled else { return }
            self?.fire()
        }
    }

    public func cancel() {
        task?.cancel()
        task = nil
        armedFor = nil
    }

    private func fire() {
        task = nil
        armedFor = nil
        quotaLog.notice("Spotify limit lifted; retrying what waited")
        onLifted()
        arm()
    }
}
