import AppKit
import CryptoKit
import Foundation

public struct PKCE: Sendable, Equatable {
    public let verifier: String
    public let challenge: String

    public static func make() -> PKCE {
        let verifier = randomURLSafe(byteCount: 32)
        return PKCE(verifier: verifier, challenge: challenge(for: verifier))
    }

    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func randomURLSafe(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        precondition(SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes) == errSecSuccess)
        return base64URL(Data(bytes))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// What `SpotifyAPI` needs from auth; lets tests inject a fake.
public protocol SpotifyTokenProviding: Sendable {
    func accessToken() async throws -> String
    func invalidateAccessToken() async
}

public enum SpotifyAuthError: Error, Equatable, Sendable {
    case notSignedIn
    case stateMismatch
    case denied(String)
    /// Non-2xx from the token endpoint (refresh or code exchange).
    case refreshFailed(status: Int)
}

/// Spotify Authorization Code + PKCE (public client, no secret). Tokens never leave memory/Keychain.
public actor SpotifyAuth: SpotifyTokenProviding {
    public static let redirectURI = "http://127.0.0.1:43821/callback"
    public static let loopbackPort: UInt16 = 43821
    public static let scopes = "user-library-read user-library-modify user-follow-read playlist-read-private playlist-read-collaborative playlist-modify-private playlist-modify-public user-top-read user-read-recently-played user-read-playback-state user-modify-playback-state user-read-currently-playing"
    static let authorizeEndpoint = "https://accounts.spotify.com/authorize"
    static let tokenEndpoint = URL(string: "https://accounts.spotify.com/api/token")!

    private let clientID: String
    private let keychain: KeychainStore
    private let session: URLSession
    private var cachedToken: String?
    private var cachedExpiry: Date = .distantPast
    private var refreshTask: Task<String, Error>?
    /// The refresh token Spotify rejected (400 or 401: the app was revoked or the grant expired)
    /// and the status it gave. Until a sign-in stores a different token, `accessToken()` throws
    /// at once instead of asking the token endpoint again on every poll.
    private var rejected: (token: String, status: Int)?
    /// Bumped by `signOut()`. A token request that started before it never writes the Keychain.
    private var epoch = 0

    public init(clientID: String, keychain: KeychainStore, session: URLSession = .shared) {
        self.clientID = clientID
        self.keychain = keychain
        self.session = session
    }

    public func authorizeURL(pkce: PKCE, state: String) -> URL {
        let items: [(String, String)] = [
            ("client_id", clientID),
            ("response_type", "code"),
            ("redirect_uri", Self.redirectURI),
            ("scope", Self.scopes),
            ("code_challenge_method", "S256"),
            ("code_challenge", pkce.challenge),
            ("state", state),
            // Always the consent page (with Spotify's "Not you?"), so signing in again can pick
            // another account instead of silently reusing the one the browser is logged into.
            ("show_dialog", "true"),
        ]
        return URL(string: Self.authorizeEndpoint + "?" + Self.formEncode(items))!
    }

    public func signIn(openURL: @Sendable (URL) -> Void = { _ = NSWorkspace.shared.open($0) }) async throws {
        let pkce = PKCE.make()
        let state = PKCE.randomURLSafe(byteCount: 16)
        let server = LoopbackServer(port: Self.loopbackPort)
        try await server.start()  // bound before the browser can redirect
        openURL(authorizeURL(pkce: pkce, state: state))
        let comps = try await server.waitForCallback()
        let q = Dictionary(comps.queryItems?.compactMap { i in i.value.map { (i.name, $0) } } ?? [],
                           uniquingKeysWith: { a, _ in a })
        if let error = q["error"] { throw SpotifyAuthError.denied(error) }
        guard q["state"] == state else { throw SpotifyAuthError.stateMismatch }
        guard let code = q["code"] else { throw SpotifyAuthError.denied("missing_code") }
        try await tokenRequest([
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", Self.redirectURI),
            ("client_id", clientID),
            ("code_verifier", pkce.verifier),
        ])
    }

    public func accessToken() async throws -> String {
        if let t = cachedToken, Date() < cachedExpiry { return t }
        if let task = refreshTask { return try await task.value }
        guard let refresh = keychain.get(.spotifyRefreshToken) else { throw SpotifyAuthError.notSignedIn }
        if let rejected, rejected.token == refresh { throw SpotifyAuthError.refreshFailed(status: rejected.status) }
        let task = Task { try await self.tokenRequest([
            ("grant_type", "refresh_token"),
            ("refresh_token", refresh),
            ("client_id", self.clientID),
        ]) }
        refreshTask = task
        defer { if refreshTask == task { refreshTask = nil } }
        do {
            return try await task.value
        } catch SpotifyAuthError.refreshFailed(let status) where status == 400 || status == 401 {
            rejected = (refresh, status)
            throw SpotifyAuthError.refreshFailed(status: status)
        }
    }

    /// Drops the cached access token so the next `accessToken()` refreshes (used after a 401).
    public func invalidateAccessToken() {
        cachedToken = nil
        cachedExpiry = .distantPast
    }

    /// Forgets the sign-in. A refresh still in flight is cancelled, and if its answer lands anyway
    /// it is dropped (`epoch`), so a rotated refresh token is never written back after sign-out.
    public func signOut() {
        epoch += 1
        refreshTask?.cancel()
        refreshTask = nil
        keychain.remove(.spotifyRefreshToken)
        cachedToken = nil
        cachedExpiry = .distantPast
    }

    // MARK: - Private

    private struct TokenResponse: Decodable {
        let access_token: String
        let expires_in: Double
        let refresh_token: String?
    }

    @discardableResult
    private func tokenRequest(_ fields: [(String, String)]) async throws -> String {
        var req = URLRequest(url: Self.tokenEndpoint)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(Self.formEncode(fields).utf8)
        let started = epoch
        let (data, resp) = try await session.data(for: req)
        // Signed out while Spotify answered: the answer belongs to the old sign-in.
        guard started == epoch else { throw SpotifyAuthError.notSignedIn }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw SpotifyAuthError.refreshFailed(status: status) }
        let tok = try JSONDecoder().decode(TokenResponse.self, from: data)
        if let r = tok.refresh_token { try keychain.set(r, for: .spotifyRefreshToken) }
        rejected = nil
        cachedToken = tok.access_token
        cachedExpiry = Date().addingTimeInterval(tok.expires_in - 60)
        return tok.access_token
    }

    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func formEncode(_ items: [(String, String)]) -> String {
        items.map { k, v in
            "\(k)=\(v.addingPercentEncoding(withAllowedCharacters: unreserved) ?? v)"
        }.joined(separator: "&")
    }
}

/// "Sign in again" while an account's library, queue and caches are loaded: whether they must be
/// forgotten (`forgetAccount`) before the new sign-in loads anything.
public enum SpotifyAccountSwitch {
    /// - Parameters:
    ///   - previousID: the account RIPdio held before the sign-in (nil: none).
    ///   - signedInID: `/me`'s ID right after it (nil: `/me` failed, so it can't be told).
    /// - Returns: true only for another account. An unknown one is `decide`'s `.unconfirmed`.
    public static func mustForget(previousID: String?, signedInID: String?) -> Bool {
        decide(previousID: previousID, signedInID: signedInID) == .forget
    }

    public enum Decision: Sendable, Equatable {
        /// The same account, or a first sign-in: keep everything and load.
        case keep
        /// Another account: forget the old one's library, queue and caches before anything loads.
        case forget
        /// `/me` couldn't say who signed in after a previous account: forget nothing, and load or
        /// save nothing for the account until a `/me` answers and this is decided again.
        case unconfirmed
    }

    public static func decide(previousID: String?, signedInID: String?) -> Decision {
        guard let previousID else { return .keep }
        guard let signedInID else { return .unconfirmed }
        return signedInID == previousID ? .keep : .forget
    }
}
