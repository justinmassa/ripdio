import Foundation

/// Spotify caps how many requests a development-mode app may make per day, across the owner's
/// whole developer account, and doesn't publish the number. Once spent it answers 429
/// QUOTA_EXCEEDED with a Retry-After of up to a day. The cap is per endpoint group, not global:
/// on 2026-12-06 the library endpoints were refused while the player still answered, and on
/// 2026-12-08 every /me/* library endpoint (tracks, albums, following, library/contains) was
/// refused together until the same moment. So `SpotifyQuota` keeps one block per group
/// ("library", "player", "search", or an endpoint on its own): one refused library endpoint
/// sends nothing from any library endpoint until the reset time, even across relaunches,
/// while playback keeps working. It also counts today's requests per endpoint for Settings.
public final class SpotifyQuota: @unchecked Sendable {
    /// Remembers across launches. The app uses this one.
    public static let persistent = SpotifyQuota(defaults: .standard)

    private let defaults: UserDefaults?
    private let lock = NSLock()
    private var blocked: [String: Date]
    private var day: String
    private var count: Int
    private var counts: [String: Int]
    private let now: @Sendable () -> Date

    static let blockedKey = "spotifyQuotaBlockedUntil"
    static let dayKey = "spotifyRequestDay"
    static let countKey = "spotifyRequestCount"
    static let countsKey = "spotifyRequestCounts"

    /// - Parameter defaults: nil keeps everything in memory (tests, previews).
    public init(defaults: UserDefaults? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        // Blocks saved before groups existed are keyed by endpoint; fold them into their group.
        // Expired ones are dropped, and the record on disk is rewritten when that changed it.
        let raw = defaults?.dictionary(forKey: Self.blockedKey) as? [String: Date] ?? [:]
        let t = now()
        var stored: [String: Date] = [:]
        for (k, v) in raw where v > t {
            let g = Self.group(of: k)
            stored[g] = max(stored[g] ?? .distantPast, v)
        }
        blocked = stored
        if stored != raw { defaults?.set(stored, forKey: Self.blockedKey) }
        counts = defaults?.dictionary(forKey: Self.countsKey) as? [String: Int] ?? [:]
        day = defaults?.string(forKey: Self.dayKey) ?? ""
        count = defaults?.integer(forKey: Self.countKey) ?? 0
    }

    /// While any endpoint's allowance is spent, the latest time Spotify said one comes back.
    public var exhaustedUntil: Date? {
        lock.withLock { blocked.values.filter { $0 > now() }.max() }
    }

    /// The endpoint a request counts against: its path with Spotify IDs folded, so every album
    /// shares "/albums/{id}/tracks" (always with a leading slash).
    static func endpoint(_ path: String) -> String {
        "/" + path.split(separator: "/").map { seg in
            seg.count == 22 && seg.allSatisfy({ $0.isLetter || $0.isNumber }) ? "{id}" : String(seg)
        }.joined(separator: "/")
    }

    /// The block a request shares: "library" for every /me/* endpoint but the player, "player" for
    /// /me/player* (the controls: state, devices, play, transfer), "search" for /search, else the
    /// folded endpoint itself. Recently played is a Discovery read, not a control: it is its own
    /// block, so running out of it never stops song starts (2026-12-09, F06/F14).
    static func group(of endpoint: String) -> String {
        let e = Self.endpoint(endpoint)
        if e == "/me/player/recently-played" { return e }
        if e == "/me/player" || e.hasPrefix("/me/player/") { return "player" }
        if e.hasPrefix("/me/") { return "library" }
        if e == "/search" { return "search" }
        return e
    }

    /// When this path's group allowance comes back, or nil while it isn't spent. `path` may name
    /// the endpoint with `{id}` ("/artists/{id}/albums") or carry a real Spotify ID.
    public func blockedUntil(path: String) -> Date? {
        let key = Self.group(of: path)
        return lock.withLock { blocked[key].flatMap { $0 > now() ? $0 : nil } }
    }

    /// Requests sent today (local calendar day).
    public var requestsToday: Int {
        lock.withLock { day == Self.dayString(now()) ? count : 0 }
    }

    /// Posted (on no particular thread) when a new block is recorded.
    public static let blocksChanged = Notification.Name("SpotifyQuota.blocksChanged")

    /// Every group whose allowance is spent right now, with when it comes back.
    public var activeBlocks: [String: Date] {
        lock.withLock { blocked.filter { $0.value > now() } }
    }

    /// Today's requests per folded endpoint. Empty on a new day.
    public var countsToday: [String: Int] {
        lock.withLock { day == Self.dayString(now()) ? counts : [:] }
    }

    /// Throws the quota error, without a network call, while this path's group allowance is spent.
    func checkAvailable(path: String) throws {
        let key = Self.group(of: path)
        let until: Date? = lock.withLock {
            guard let d = blocked[key] else { return nil }
            if d > now() { return d }
            // Its time passed: forget it here and on disk.
            blocked[key] = nil
            defaults?.set(blocked, forKey: Self.blockedKey)
            return nil
        }
        if let until {
            throw SpotifyError.rateLimited(retryAfter: max(1, Int(until.timeIntervalSince(now()).rounded(.up))),
                                           quotaExceeded: true)
        }
    }

    func recordRequest(path: String) {
        lock.withLock {
            let today = Self.dayString(now())
            if day != today { day = today; count = 0; counts = [:] }
            count += 1
            counts[Self.endpoint(path), default: 0] += 1
            defaults?.set(day, forKey: Self.dayKey)
            defaults?.set(count, forKey: Self.countKey)
            defaults?.set(counts, forKey: Self.countsKey)
        }
    }

    /// A daily-limit block is never shorter than this. Spotify's Retry-After is the time to its
    /// reset, so a short one is real just before the reset; a block of seconds, though, would have
    /// the lift timer retry it every few seconds if Spotify kept answering that way.
    static let shortestBlock: TimeInterval = 900
    /// How long a daily-limit block lasts when Spotify's Retry-After is missing or unreadable, or
    /// when a short one comes straight back, and no other block names the reset: a day, the
    /// longest Spotify has been seen to ask for.
    static let fallbackBlock: TimeInterval = 86_400
    /// When each group's last short block (under `shortestBlock` as given) ends.
    private var shortBlockEnds: [String: Date] = [:]

    /// Records a spent allowance and returns when it comes back. `seconds` is Spotify's
    /// Retry-After, nil when missing or unreadable. A short one while that group's short block still
    /// runs keeps that block. A missing one, or a short one for a group whose previous short block
    /// ended within the last hour (Spotify still refusing), means "until the
    /// next daily reset": the end of another group's block when one is on (Spotify's groups were
    /// seen ending together), else `fallbackBlock` from now. Any other short one counts as
    /// `shortestBlock`. Never a block of seconds.
    @discardableResult
    func recordExhausted(path: String, retryAfter seconds: Int?) -> Date {
        let until: Date = lock.withLock {
            let t = now()
            let group = Self.group(of: path)
            blocked = blocked.filter { $0.value > t }
            let nextReset: () -> Date = {
                self.blocked.values.filter { $0.timeIntervalSince(t) >= Self.shortestBlock }.max()
                    ?? t.addingTimeInterval(Self.fallbackBlock)
            }
            let until: Date
            let shortEnd = shortBlockEnds[group]
            if let seconds, TimeInterval(seconds) >= Self.shortestBlock {
                until = t.addingTimeInterval(TimeInterval(seconds))
            } else if seconds != nil, let shortEnd, shortEnd > t {
                // The same refusal again while its short block runs (requests sent together): keep it.
                until = shortEnd
            } else if let seconds, shortEnd.map({ t.timeIntervalSince($0) > 3_600 }) ?? true {
                until = t.addingTimeInterval(max(TimeInterval(seconds), Self.shortestBlock))
                shortBlockEnds[group] = until
            } else {
                until = nextReset()
                shortBlockEnds[group] = nil
            }
            blocked[group] = until
            defaults?.set(blocked, forKey: Self.blockedKey)
            return until
        }
        NotificationCenter.default.post(name: Self.blocksChanged, object: self)
        return until
    }

    private static func dayString(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }
}
