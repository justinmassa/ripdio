import Foundation
import Testing
@testable import RIPdioKit

/// Playback M-7 / library I1 (2026-12-10): a daily-limit 429 whose Retry-After is missing,
/// unreadable or short is never a block of seconds (the lift timer would retry it every few
/// seconds); it lasts until the next daily reset.
@Suite struct QuotaBlockFloorTests {
    private static let noon = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12))!

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock(); private var t: Date
        init(_ t: Date) { self.t = t }
        var now: Date { lock.withLock { t } }
        func advance(_ s: TimeInterval) { lock.withLock { t = t.addingTimeInterval(s) } }
    }

    @Test func missingRetryAfterBlocksForADay() {
        let clock = Clock(Self.noon)
        let q = SpotifyQuota(defaults: nil, now: { clock.now })
        q.recordExhausted(path: "/me/tracks", retryAfter: nil)
        #expect(q.blockedUntil(path: "/me/tracks") == Self.noon.addingTimeInterval(SpotifyQuota.fallbackBlock))
        #expect(SpotifyQuota.fallbackBlock == 86_400)
    }

    /// A short one is real just before the reset, so it holds for the shortest block, never seconds.
    @Test func shortRetryAfterHoldsAtLeastTheShortestBlock() {
        let clock = Clock(Self.noon)
        let q = SpotifyQuota(defaults: nil, now: { clock.now })
        q.recordExhausted(path: "/search", retryAfter: 1)
        #expect(q.blockedUntil(path: "/search") == Self.noon.addingTimeInterval(SpotifyQuota.shortestBlock))
        #expect(SpotifyQuota.shortestBlock == 900)
        clock.advance(10)
        #expect(throws: SpotifyError.self) { try q.checkAvailable(path: "/search") }
    }

    /// Spotify answers short again right after the short block: it lasts until the next reset.
    @Test func aShortBlockThatComesStraightBackLastsUntilTheReset() {
        let clock = Clock(Self.noon)
        let q = SpotifyQuota(defaults: nil, now: { clock.now })
        q.recordExhausted(path: "/search", retryAfter: 1)
        clock.advance(SpotifyQuota.shortestBlock + 3)
        q.recordExhausted(path: "/search", retryAfter: 1)
        #expect(q.blockedUntil(path: "/search") == clock.now.addingTimeInterval(86_400))
    }

    /// The library sync sends four requests at once: several short answers for one group while its
    /// short block runs are the same refusal, not Spotify coming straight back.
    @Test func shortAnswersWhileTheShortBlockRunsKeepIt() {
        let clock = Clock(Self.noon)
        let q = SpotifyQuota(defaults: nil, now: { clock.now })
        q.recordExhausted(path: "/me/tracks", retryAfter: 5)
        clock.advance(0.01)
        q.recordExhausted(path: "/me/albums", retryAfter: 5)
        clock.advance(0.01)
        q.recordExhausted(path: "/me/following", retryAfter: 5)
        #expect(q.blockedUntil(path: "/me/tracks") == Self.noon.addingTimeInterval(SpotifyQuota.shortestBlock))
    }

    /// A missing one joins another group's block, the best guess at the reset: Spotify's groups
    /// were seen ending together.
    @Test func missingRetryAfterJoinsAnotherGroupsReset() {
        let clock = Clock(Self.noon)
        let q = SpotifyQuota(defaults: nil, now: { clock.now })
        q.recordExhausted(path: "/me/tracks", retryAfter: 30_000)
        q.recordExhausted(path: "/search", retryAfter: nil)
        #expect(q.blockedUntil(path: "/search") == Self.noon.addingTimeInterval(30_000))
    }

    @Test func longRetryAfterIsKeptAsIs() {
        let clock = Clock(Self.noon)
        let q = SpotifyQuota(defaults: nil, now: { clock.now })
        q.recordExhausted(path: "/me/tracks", retryAfter: 5_000)
        #expect(q.blockedUntil(path: "/me/tracks") == Self.noon.addingTimeInterval(5_000))
    }

    @Test func apiQuotaWithoutRetryAfterBlocksForADay() async throws {
        let stub = Stub()
        let api = SpotifyAPI(tokens: FakeTokens(), session: stub.session, sleep: { _ in })
        stub.handler = { req in
            (SpotifyAPITests.ok(req, 429), SpotifyAPITests.errorBody(429, "QUOTA_EXCEEDED"))
        }
        do {
            _ = try await api.search("x", types: [.track], offset: 0)
            Issue.record("expected a quota error")
        } catch SpotifyError.rateLimited(let retryAfter, let quota) {
            #expect(quota)
            #expect(retryAfter >= 86_000)
        }
        let until = try #require(api.quota.blockedUntil(path: "/search"))
        #expect(until.timeIntervalSinceNow > 86_000)
    }

    /// An HTTP-date Retry-After is read as the time it names.
    @Test func httpDateRetryAfterIsRead() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let later = now.addingTimeInterval(7_200)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        #expect(SpotifyAPI.retryAfterSeconds(f.string(from: later), now: now) == 7_200)
        #expect(SpotifyAPI.retryAfterSeconds("120", now: now) == 120)
        #expect(SpotifyAPI.retryAfterSeconds(nil, now: now) == nil)
        #expect(SpotifyAPI.retryAfterSeconds("soon", now: now) == nil)
    }
}
