import Foundation

public enum SpotifyError: Error, Equatable, Sendable {
    case unauthorized
    case forbidden(reason: String?)
    case notFound
    /// `retryAfter` is seconds from the `Retry-After` header; `quotaExceeded` when the body says QUOTA_EXCEEDED.
    case rateLimited(retryAfter: Int, quotaExceeded: Bool)
    case premiumRequired
    case noActiveDevice
    case server(Int)
    case decoding(String)
}
