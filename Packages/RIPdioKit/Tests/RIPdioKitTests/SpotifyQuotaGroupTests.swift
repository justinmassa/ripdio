import Foundation
import Testing
@testable import RIPdioKit

/// A clock the tests move by hand.
private final class QuotaTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Date
    init(_ t: Date) { self.t = t }
    var now: Date { lock.withLock { t } }
    func advance(_ s: TimeInterval) { lock.withLock { t = t.addingTimeInterval(s) } }
}

@Suite struct SpotifyQuotaGroupTests {
    private static let noon = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 12))!

    private func quota(_ clock: QuotaTestClock) -> SpotifyQuota {
        SpotifyQuota(defaults: nil, now: { clock.now })
    }

    @Test func groupsFoldLibraryPaths() {
        #expect(SpotifyQuota.group(of: "/me/tracks") == "library")
        #expect(SpotifyQuota.group(of: "/me/library/contains") == "library")
        #expect(SpotifyQuota.group(of: "/me/following") == "library")
        #expect(SpotifyQuota.group(of: "/me/player") == "player")
        #expect(SpotifyQuota.group(of: "/me/player/devices") == "player")
        #expect(SpotifyQuota.group(of: "/search") == "search")
        #expect(SpotifyQuota.group(of: "/albums/{id}/tracks") == "/albums/{id}/tracks")
    }

    @Test func quotaOnOneLibraryEndpointBlocksAll() {
        let q = quota(QuotaTestClock(Self.noon))
        q.recordExhausted(path: "/me/tracks", retryAfter: 3600)
        #expect(q.blockedUntil(path: "/me/albums") != nil)
        #expect(q.blockedUntil(path: "/me/library/contains") != nil)
        #expect(q.blockedUntil(path: "/me/player") == nil)
        #expect(throws: SpotifyError.self) { try q.checkAvailable(path: "/me/following") }
    }

    @Test func countsPerEndpointWithIDsFolded() {
        let q = quota(QuotaTestClock(Self.noon))
        q.recordRequest(path: "/albums/4aawyAB9vmqN3uQ7FjRGTy/tracks")
        q.recordRequest(path: "/albums/4aawyAB9vmqN3uQ7FjRGTy/tracks")
        q.recordRequest(path: "/me/tracks")
        #expect(q.countsToday == ["/albums/{id}/tracks": 2, "/me/tracks": 1])
        #expect(q.requestsToday == 3)
    }

    @Test func countsResetOnNewDay() {
        let clock = QuotaTestClock(Self.noon)
        let q = quota(clock)
        q.recordRequest(path: "/me/tracks")
        clock.advance(13 * 3600)
        #expect(q.countsToday.isEmpty)
        #expect(q.requestsToday == 0)
    }

    @Test func countsPersistAcrossInstances() {
        let name = "RIPdioQuotaGroupTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = QuotaTestClock(Self.noon)
        SpotifyQuota(defaults: defaults, now: { clock.now }).recordRequest(path: "/search")
        let second = SpotifyQuota(defaults: defaults, now: { clock.now })
        #expect(second.countsToday == ["/search": 1])
        #expect(second.requestsToday == 1)
    }

    @Test func oldPerEndpointBlocksFoldIntoTheirGroup() {
        let name = "RIPdioQuotaGroupTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let until = Self.noon.addingTimeInterval(7200)
        defaults.set(["/me/tracks": until], forKey: SpotifyQuota.blockedKey)
        let q = SpotifyQuota(defaults: defaults, now: { Self.noon })
        #expect(q.blockedUntil(path: "/me/albums") == until)
    }

    @Test func quotaBlockedMessageNamesFeatureAndTime() {
        let until = Self.noon.addingTimeInterval(3 * 3600)
        let msg = UserFacingError.quotaBlocked(.hearts, until: until, now: Self.noon).message
        #expect(msg.hasPrefix("Spotify\u{2019}s daily limit for Liked Songs is used up until "))
        #expect(msg.hasSuffix("Playing music still works."))
        let remote = UserFacingError.quotaBlocked(.remotePlayback, until: until, now: Self.noon).message
        #expect(remote.hasSuffix("Music on this Mac keeps playing."))
        let tomorrow = UserFacingError.quotaBlocked(.library, until: Self.noon.addingTimeInterval(26 * 3600), now: Self.noon).message
        #expect(tomorrow.contains(Self.noon.addingTimeInterval(26 * 3600).formatted(.dateTime.month(.abbreviated).day())))
    }
    // MARK: Batch C (F06/F14): a recently-played block never stops song starts

    @Test func recentlyPlayedIsNotThePlayerGroup() {
        #expect(SpotifyQuota.group(of: "/me/player/recently-played") != "player")
        #expect(SpotifyQuota.group(of: "/me/player/play") == "player")
        #expect(SpotifyQuota.group(of: "/me/player/devices") == "player")
    }

    @Test func exhaustedRecentlyPlayedLeavesPlayOpen() {
        let q = quota(QuotaTestClock(Self.noon))
        q.recordExhausted(path: "/me/player/recently-played", retryAfter: 7200)
        #expect(q.blockedUntil(path: "/me/player/recently-played") != nil)
        #expect(q.blockedUntil(path: "/me/player/play") == nil)
        #expect(q.blockedUntil(path: "/me/player/devices") == nil)
        #expect(throws: Never.self) { try q.checkAvailable(path: "/me/player/play") }
    }

    @Test func oldRecentlyPlayedKeyDoesNotBlockThePlayerAfterLaunch() {
        let name = "RIPdioQuotaGroupTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        // The record found on the test Mac (old per-endpoint keys, no leading slash).
        defaults.set(["me/player/recently-played": Self.noon.addingTimeInterval(7200),
                      "me/tracks": Self.noon.addingTimeInterval(7200)], forKey: SpotifyQuota.blockedKey)
        let q = SpotifyQuota(defaults: defaults, now: { Self.noon })
        #expect(q.blockedUntil(path: "/me/player/play") == nil)
        #expect(q.blockedUntil(path: "/me/albums") != nil)
    }

    @Test func expiredBlocksAreIgnoredAndPrunedFromDisk() {
        let name = "RIPdioQuotaGroupTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(["me/tracks": Self.noon.addingTimeInterval(-60),
                      "/search": Self.noon.addingTimeInterval(600)], forKey: SpotifyQuota.blockedKey)
        let q = SpotifyQuota(defaults: defaults, now: { Self.noon })
        #expect(q.blockedUntil(path: "/me/tracks") == nil)
        #expect(q.activeBlocks.keys.sorted() == ["search"])
        let stored = defaults.dictionary(forKey: SpotifyQuota.blockedKey) as? [String: Date] ?? [:]
        #expect(stored.keys.sorted() == ["search"])
    }

    @Test func blocksThatExpireWhileRunningArePrunedAtTheNextCheck() {
        let name = "RIPdioQuotaGroupTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = QuotaTestClock(Self.noon)
        let q = SpotifyQuota(defaults: defaults, now: { clock.now })
        q.recordExhausted(path: "/me/tracks", retryAfter: 3_600)
        clock.advance(3_601)
        #expect(throws: Never.self) { try q.checkAvailable(path: "/me/tracks") }
        #expect(q.activeBlocks.isEmpty)
        #expect((defaults.dictionary(forKey: SpotifyQuota.blockedKey) ?? [:]).isEmpty)
    }
}
