import Foundation

/// Why "New from your artists" couldn't be fetched in full, kept with the cached sections so the
/// section isn't treated as the day's answer (F76/F42/F27). Each case says when to look again.
public enum NewReleaseWait: Codable, Equatable, Sendable {
    /// Spotify's daily limit for artist pages was spent (until this time, when known) while some
    /// artists were due a fetch. Fetched again once the block is gone: when the lift timer fires,
    /// or at the next visit if the block ended while RIPdio was closed.
    case limit(until: Date?)
    /// The library hadn't loaded, so no followed artists or saved albums were known. Fetched again
    /// once it has loaded (after the lift's library sync, or at a later visit).
    case library
    /// Some artists' fetches failed and the section came out empty. Fetched again once, an hour
    /// later at the earliest; a second failure keeps the normal daily refresh.
    case failed(attempts: Int)

    static let failedRetryAfter: TimeInterval = 3_600

    /// Whether the cached section should be fetched again now.
    public func isOver(artistPagesBlocked: Bool, libraryLoaded: Bool, cacheAge: TimeInterval) -> Bool {
        switch self {
        case .limit: !artistPagesBlocked
        case .library: libraryLoaded
        case .failed(let attempts): attempts < 2 && cacheAge >= Self.failedRetryAfter
        }
    }

    /// This wait after a fetch that replaced a section waiting on `previous`: a second failure in
    /// a row counts its attempt, so it is retried only once.
    public func following(_ previous: NewReleaseWait?) -> NewReleaseWait {
        if case .failed(let n) = self, case .failed(let before)? = previous { return .failed(attempts: max(n, before + 1)) }
        return self
    }
}

extension NewReleaseWait {
    /// The wait the next visit judges "New from your artists" by: the latest fetch's this session
    /// when it came after the cached copy was written (a partial fetch is shown but never cached,
    /// so the copy on disk can hold a wait that is long over), else the cached copy's (second
    /// review, discovery I1).
    public static func current(cached: NewReleaseWait?, cachedAt: Date?,
                               fetched: (wait: NewReleaseWait?, at: Date)?) -> NewReleaseWait? {
        guard let fetched else { return cached }
        guard let cachedAt else { return fetched.wait }
        return fetched.at > cachedAt ? fetched.wait : cached
    }
}

extension NewReleaseWait {
    /// The line an empty "New from your artists" shows while it waits, so the section never just
    /// disappears (second review, discovery M2). Nil once a limit wait has ended (a fetch is due).
    public func note(now: Date = Date()) -> String? {
        switch self {
        case .limit(let until?):
            guard until > now else { return nil }
            return UserFacingError.quotaBlocked(.artistPages, until: until, now: now).message
        case .limit(nil):
            return "Spotify\u{2019}s daily limit for artist pages is used up. RIPdio looks again when it comes back."
        case .library:
            return "Waiting for your library to load."
        case .failed:
            return "Couldn\u{2019}t check your artists for new albums. RIPdio tries again later."
        }
    }
}
