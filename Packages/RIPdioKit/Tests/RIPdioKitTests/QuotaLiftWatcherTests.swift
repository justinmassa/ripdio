import Foundation
import Testing
@testable import RIPdioKit

private final class LiftClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSince1970: 1_800_000_000)
    private(set) var slept: [Duration] = []
    var now: Date { lock.withLock { t } }
    /// Sleeping moves the clock on by the whole wait, at once.
    func sleep(_ d: Duration) {
        lock.withLock {
            slept.append(d)
            t = t.addingTimeInterval(Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)
        }
    }
}

@MainActor
@Suite struct QuotaLiftWatcherTests {
    private func settle() async { for _ in 0..<50 { await Task.yield() } }

    @Test func firesOnceWhenTheBlockEndsWithoutAskingSpotify() async {
        let clock = LiftClock()
        let q = SpotifyQuota(defaults: nil, now: { clock.now })
        q.recordExhausted(path: "/me/tracks", retryAfter: 3600)
        var lifted = 0
        let w = QuotaLiftWatcher(ends: { Array(q.activeBlocks.values) }, now: { clock.now },
                                 sleep: { clock.sleep($0) }, onLifted: { lifted += 1 })
        w.arm()
        await settle()
        #expect(lifted == 1)
        #expect(clock.slept.count == 1)
        #expect(clock.slept[0] >= .seconds(3600) && clock.slept[0] <= .seconds(3600 + 3))
        #expect(q.blockedUntil(path: "/me/tracks") == nil)
        #expect(q.requestsToday == 0)
    }

    @Test func twoBlocksFireInTurn() async {
        let clock = LiftClock()
        let q = SpotifyQuota(defaults: nil, now: { clock.now })
        q.recordExhausted(path: "/me/tracks", retryAfter: 600)
        q.recordExhausted(path: "/search", retryAfter: 3600)
        var lifted = 0
        let w = QuotaLiftWatcher(ends: { Array(q.activeBlocks.values) }, now: { clock.now },
                                 sleep: { clock.sleep($0) }, onLifted: { lifted += 1 })
        w.arm()
        await settle()
        #expect(lifted == 2)
        #expect(q.activeBlocks.isEmpty)
    }

    @Test func noBlockNoTimer() async {
        let clock = LiftClock()
        var lifted = 0
        let w = QuotaLiftWatcher(ends: { [] }, now: { clock.now }, sleep: { clock.sleep($0) },
                                 onLifted: { lifted += 1 })
        w.arm()
        await settle()
        #expect(lifted == 0 && clock.slept.isEmpty)
    }

    @Test func armingTwiceForTheSameEndSetsOneTimer() async {
        let clock = LiftClock()
        let end = clock.now.addingTimeInterval(100)
        var lifted = 0
        let gate = AsyncStream<Void>.makeStream()
        let w = QuotaLiftWatcher(ends: { [end] }, now: { clock.now },
                                 sleep: { d in for await _ in gate.stream { break }; clock.sleep(d) },
                                 onLifted: { lifted += 1 })
        w.arm(); w.arm()
        gate.continuation.yield(); gate.continuation.yield(); gate.continuation.finish()
        await settle()
        #expect(lifted == 1)
    }

    /// The test Mac's record: library and /me ended at 14:32:59 and 14:33:00, artist albums at
    /// 14:33:36. One retry for all of them.
    @Test func blocksEndingSecondsApartCostOneRetry() async {
        let clock = LiftClock()
        let q = SpotifyQuota(defaults: nil, now: { clock.now })
        q.recordExhausted(path: "/me/tracks", retryAfter: 3599)
        q.recordExhausted(path: "/me/player/recently-played", retryAfter: 3600)
        q.recordExhausted(path: "/artists/{id}/albums", retryAfter: 3636)
        var lifted = 0
        let w = QuotaLiftWatcher(ends: { Array(q.activeBlocks.values) }, now: { clock.now },
                                 sleep: { clock.sleep($0) }, onLifted: { lifted += 1 })
        w.arm()
        await settle()
        #expect(lifted == 1)
        #expect(q.activeBlocks.isEmpty)
        #expect(clock.slept.count == 1)
    }
}
