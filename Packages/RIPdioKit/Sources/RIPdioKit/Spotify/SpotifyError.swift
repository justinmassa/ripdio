import Foundation

public enum SpotifyError: Error, Equatable, Sendable {
    case unauthorized
    case forbidden(reason: String?)
    case notFound
    /// `retryAfter` is seconds from the `Retry-After` header; `quotaExceeded` when the body says QUOTA_EXCEEDED.
    case rateLimited(retryAfter: Int, quotaExceeded: Bool)
    case premiumRequired
    /// Spotify refused the developer app because the account that owns it has no Premium
    /// (since Spotify's 2025 development-mode changes). The fix is on the owner's account.
    case appOwnerPremiumRequired
    case noActiveDevice
    case server(Int)
    case decoding(String)
}
