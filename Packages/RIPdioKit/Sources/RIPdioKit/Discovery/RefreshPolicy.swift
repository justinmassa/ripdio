import Foundation

/// When a discovery section should go to the network: no cache or a cache older than its TTL,
/// unless the last attempt failed less than `backoff` ago. "Try again" forces it.
public struct RefreshPolicy: Sendable {
    public var backoff: TimeInterval

    public init(backoff: TimeInterval = 120) { self.backoff = backoff }

    public func shouldFetch(cacheAge: TimeInterval?, ttl: TimeInterval, lastFailure: Date?,
                            force: Bool, now: Date) -> Bool {
        if force { return true }
        if let age = cacheAge, age < ttl { return false }
        if let lastFailure, now.timeIntervalSince(lastFailure) < backoff { return false }
        return true
    }
}
