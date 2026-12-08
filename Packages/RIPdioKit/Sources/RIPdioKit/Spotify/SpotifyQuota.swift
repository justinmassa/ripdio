import Foundation

/// Spotify caps how many requests a development-mode app may make per day, across the owner's
/// whole developer account, and doesn't publish the number. Once spent it answers 429
/// QUOTA_EXCEEDED with a Retry-After of up to a day. The cap is per endpoint (on 2026-12-06 the
/// library endpoints were refused while the player still answered), so `SpotifyQuota` remembers
/// the reset time per endpoint: a refused endpoint sends nothing until then, even across
/// relaunches, while playback keeps working. It also counts today's requests for Settings.
public final class SpotifyQuota: @unchecked Sendable {
    /// Remembers across launches. The app uses this one.
    public static let persistent = SpotifyQuota(defaults: .standard)

    private let defaults: UserDefaults?
    private let lock = NSLock()
    private var blocked: [String: Date]
    private var day: String
    private var count: Int
    private let now: @Sendable () -> Date

    static let blockedKey = "spotifyQuotaBlockedUntil"
    static let dayKey = "spotifyRequestDay"
    static let countKey = "spotifyRequestCount"

    /// - Parameter defaults: nil keeps everything in memory (tests, previews).
    public init(defaults: UserDefaults? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        blocked = defaults?.dictionary(forKey: Self.blockedKey) as? [String: Date] ?? [:]
        day = defaults?.string(forKey: Self.dayKey) ?? ""
        count = defaults?.integer(forKey: Self.countKey) ?? 0
    }

    /// While any endpoint's allowance is spent, the latest time Spotify said one comes back.
    public var exhaustedUntil: Date? {
        lock.withLock { blocked.values.filter { $0 > now() }.max() }
    }

    /// The endpoint a request counts against: its path with Spotify IDs folded, so every album
    /// shares "/albums/{id}/tracks".
    static func endpoint(_ path: String) -> String {
        path.split(separator: "/").map { seg in
            seg.count == 22 && seg.allSatisfy({ $0.isLetter || $0.isNumber }) ? "{id}" : String(seg)
        }.joined(separator: "/")
    }

    /// When one endpoint's allowance comes back, or nil while it isn't spent. `path` may name the
    /// endpoint with `{id}` ("/artists/{id}/albums") or carry a real Spotify ID.
    public func blockedUntil(path: String) -> Date? {
        let key = Self.endpoint(path)
        return lock.withLock { blocked[key].flatMap { $0 > now() ? $0 : nil } }
    }

    /// Requests sent today (local calendar day).
    public var requestsToday: Int {
        lock.withLock { day == Self.dayString(now()) ? count : 0 }
    }

    /// Throws the quota error, without a network call, while this endpoint's allowance is spent.
    func checkAvailable(path: String) throws {
        let key = Self.endpoint(path)
        let until: Date? = lock.withLock { blocked[key].flatMap { $0 > now() ? $0 : nil } }
        if let until {
            throw SpotifyError.rateLimited(retryAfter: max(1, Int(until.timeIntervalSince(now()).rounded(.up))),
                                           quotaExceeded: true)
        }
    }

    func recordRequest() {
        lock.withLock {
            let today = Self.dayString(now())
            if day != today { day = today; count = 0 }
            count += 1
            defaults?.set(day, forKey: Self.dayKey)
            defaults?.set(count, forKey: Self.countKey)
        }
    }

    func recordExhausted(path: String, retryAfter seconds: Int) {
        lock.withLock {
            let t = now()
            blocked = blocked.filter { $0.value > t }
            blocked[Self.endpoint(path)] = t.addingTimeInterval(TimeInterval(max(seconds, 1)))
            defaults?.set(blocked, forKey: Self.blockedKey)
        }
    }

    private static func dayString(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }
}
