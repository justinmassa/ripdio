import Foundation

/// The outcome of one setup check. `problem` carries a short message and the exact fix to show.
/// Both are fixed strings: no error description is ever interpolated, because some (a failed
/// Last.fm URL, a provider's error body) could carry a key.
public enum CheckResult: Equatable, Sendable {
    case ok
    case problem(message: String, fix: String)
}

/// The onboarding wizard's and Settings' "Check" buttons. Every dependency is injected, so the
/// mapping from outcome to fix text is tested without Keychain, network or the Spotify app.
public actor SetupChecks {
    public enum Fix {
        public static let pasteClientID = "Paste the Client ID from your Spotify developer app"
        public static let signIn = "Sign in with Spotify"
        public static let userManagement = "Add your Spotify account under User Management in your Spotify developer app"
        public static let premium = "Spotify Premium is required"
        public static let installSpotify = "Install Spotify for Mac, open it once and sign in"
        public static let connection = "Check your internet connection and try again"
        public static let lastfmKey = "That Last.fm key didn't work. Copy the API key, not the shared secret."
        public static let pasteLastfmKey = "Paste the API key from your Last.fm API account"
        public static let lastfmUser = "Check the spelling of your Last.fm username, or leave it blank"
        public static let listenBrainzUser = "Check the spelling of your ListenBrainz username, or leave it blank"
        public static let listenBrainzToken = "That token doesn't match your ListenBrainz username. Copy it again from your ListenBrainz settings, or leave it blank."
        public static let listenBrainzNoListens = "Connect Spotify inside ListenBrainz so it records what you play, or import your Spotify listening history there. You can use RIPdio without it."
        public static let aiKey = "Paste the API key from your AI provider"
        public static let aiKeyRejected = "Your AI provider didn't accept that key. Copy it again from your provider's site."
        public static let aiModel = "Type a model name your provider offers"
        public static let aiBaseURL = "Add your server's address"
        public static let aiBusy = "Your AI provider is busy or your account is out of credit. Try again later."
        public static let aiNetwork = "Check your internet connection, or that your server is running"
        public static let aiModelOrURL = "Check the model name and the server address"
        public static let tryAgain = "Try again in a minute"
    }

    private let spotifyClientID: @Sendable () -> String?
    private let spotifyProfile: @Sendable () async throws -> SpotifyUser
    private let spotifyPremiumProbe: @Sendable () async throws -> Void
    private let spotifyApp: any SpotifyAppLaunching
    private let lastFMSession: URLSession
    private let listenBrainzSession: URLSession
    private let listenBrainzThrottle: PoliteThrottle
    private let aiProvider: @Sendable (AIProviderKind, String) throws -> any LLMProvider

    /// - Parameters:
    ///   - spotifyProfile: `SpotifyAPI.me()`; proves sign-in and User Management.
    ///   - spotifyPremiumProbe: a cheap player call. Spotify no longer returns `product` on `/me`,
    ///     so Premium only shows up as a `premiumRequired` from the player endpoints.
    ///   - aiProvider: builds the provider for a kind and the typed key (model and base URL come
    ///     from Settings in the app).
    public init(spotifyClientID: @escaping @Sendable () -> String?,
                spotifyProfile: @escaping @Sendable () async throws -> SpotifyUser,
                spotifyPremiumProbe: @escaping @Sendable () async throws -> Void,
                spotifyApp: any SpotifyAppLaunching,
                lastFMSession: URLSession = LastFM.defaultSession,
                listenBrainzSession: URLSession = ListenBrainz.defaultSession,
                listenBrainzThrottle: PoliteThrottle = .listenBrainz,
                aiProvider: @escaping @Sendable (AIProviderKind, String) throws -> any LLMProvider) {
        self.spotifyClientID = spotifyClientID
        self.spotifyProfile = spotifyProfile
        self.spotifyPremiumProbe = spotifyPremiumProbe
        self.spotifyApp = spotifyApp
        self.lastFMSession = lastFMSession
        self.listenBrainzSession = listenBrainzSession
        self.listenBrainzThrottle = listenBrainzThrottle
        self.aiProvider = aiProvider
    }

    // MARK: - Spotify

    public func spotify() async -> CheckResult {
        let id = spotifyClientID()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !id.isEmpty else { return .problem(message: "No Client ID yet", fix: Fix.pasteClientID) }
        do {
            let me = try await spotifyProfile()
            if let product = me.product, product != "premium" {
                return Self.spotifyProblem(SpotifyError.premiumRequired)
            }
            try await spotifyPremiumProbe()
        } catch {
            return Self.spotifyProblem(error)
        }
        guard spotifyApp.isInstalled() else {
            return .problem(message: "The Spotify app isn't on this Mac", fix: Fix.installSpotify)
        }
        return .ok
    }

    /// The fix for a Spotify failure (also used for sign-in errors in the views).
    public static func spotifyProblem(_ error: any Error) -> CheckResult {
        switch error {
        case SpotifyAuthError.notSignedIn, SpotifyAuthError.refreshFailed, SpotifyError.unauthorized:
            return .problem(message: "You're not signed in to Spotify", fix: Fix.signIn)
        case SpotifyAuthError.denied, SpotifyAuthError.stateMismatch:
            return .problem(message: "Spotify sign-in didn't finish", fix: Fix.signIn)
        case SpotifyError.forbidden:
            return .problem(message: "Spotify refused this account for your app", fix: Fix.userManagement)
        case SpotifyError.premiumRequired:
            return .problem(message: "This Spotify account isn't Premium", fix: Fix.premium)
        case SpotifyError.rateLimited(let seconds, quotaExceeded: true):
            return .problem(message: quotaMessage(resetIn: seconds), fix: Fix.tryAgain)
        case SpotifyError.rateLimited:
            return .problem(message: "Spotify is busy", fix: Fix.tryAgain)
        default:
            return .problem(message: "Couldn't reach Spotify", fix: Fix.connection)
        }
    }

    // MARK: - Last.fm

    public func lastfm(key: String, username: String? = nil) async -> CheckResult {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .problem(message: "No Last.fm key yet", fix: Fix.pasteLastfmKey) }
        let client = LastFM(apiKey: key, session: lastFMSession)
        do {
            try await client.verifyKey()
            let user = username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !user.isEmpty, try await !client.userExists(user) {
                return .problem(message: "Last.fm doesn't know that username", fix: Fix.lastfmUser)
            }
            return .ok
        } catch DiscoveryError.lastfmKeyInvalid {
            return .problem(message: "Last.fm didn't accept that key", fix: Fix.lastfmKey)
        } catch {
            return .problem(message: "Couldn't reach Last.fm", fix: Fix.connection)
        }
    }

    // MARK: - ListenBrainz

    /// ListenBrainz is optional, so every message says what to do next in plain words.
    /// A blank token skips the token check.
    public func listenBrainz(username: String, token: String?) async -> CheckResult {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else {
            return .problem(message: "No ListenBrainz username yet", fix: Fix.listenBrainzUser)
        }
        let token = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let client = ListenBrainz(token: token, session: listenBrainzSession, throttle: listenBrainzThrottle)
        do {
            if try await client.listenCount(user: user) == 0 {
                return .problem(message: "ListenBrainz has no listens for you yet", fix: Fix.listenBrainzNoListens)
            }
            if !token.isEmpty {
                let owner = try await client.validateToken(token)
                guard let owner, owner.caseInsensitiveCompare(user) == .orderedSame else {
                    return .problem(message: "That token isn't for this ListenBrainz account", fix: Fix.listenBrainzToken)
                }
            }
            return .ok
        } catch DiscoveryError.listenBrainzUnknownUser {
            return .problem(message: "ListenBrainz doesn't know that username", fix: Fix.listenBrainzUser)
        } catch DiscoveryError.listenBrainzNotReady {
            return .problem(message: "ListenBrainz is still getting your listens ready", fix: Fix.tryAgain)
        } catch {
            return .problem(message: "Couldn't reach ListenBrainz", fix: Fix.connection)
        }
    }

    // MARK: - rAIdio

    /// Sends one tiny request ("Reply with OK") with no tools and nothing from Spotify.
    public func ai(kind: AIProviderKind, key: String) async -> CheckResult {
        do {
            let provider = try aiProvider(kind, key.trimmingCharacters(in: .whitespacesAndNewlines))
            _ = try await provider.complete(system: "This is a connection test. Reply with OK.",
                                            messages: [.user("Reply with OK.")], tools: [])
            return .ok
        } catch let error as RAIdioError {
            return Self.aiProblem(error)
        } catch {
            return Self.aiProblem(.network)
        }
    }

    static func aiProblem(_ error: RAIdioError) -> CheckResult {
        switch error {
        case .noKey: .problem(message: "No AI key yet", fix: Fix.aiKey)
        case .keyRejected: .problem(message: "Key not accepted", fix: Fix.aiKeyRejected)
        case .noModel: .problem(message: "No model chosen", fix: Fix.aiModel)
        case .noBaseURL: .problem(message: "No server address", fix: Fix.aiBaseURL)
        case .rateLimited: .problem(message: "Provider busy", fix: Fix.aiBusy)
        case .providerFailed(let status) where status == 404 || status == 400:
            .problem(message: "Your provider couldn't find that model", fix: Fix.aiModelOrURL)
        case .providerFailed, .badResponse:
            .problem(message: "Your provider returned an error", fix: Fix.aiModelOrURL)
        default: .problem(message: "Couldn't reach your AI provider", fix: Fix.aiNetwork)
        }
    }
}

/// Validates the OpenAI-compatible server address typed in Settings. https anywhere; plain http
/// only for a server on this Mac (localhost, 127.0.0.1, [::1]), so a key never crosses the
/// network unencrypted. No user name or password in the address.
public enum CompatibleBaseURL: Equatable, Sendable {
    case empty
    case valid(URL)
    case invalid

    public static let invalidMessage = "Use https, or a server on this Mac"
    static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]"]

    public static func validate(_ text: String) -> CompatibleBaseURL {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return .empty }
        guard let comps = URLComponents(string: s),
              let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased(), !host.isEmpty,
              comps.user == nil, comps.password == nil,
              let url = comps.url else { return .invalid }
        switch scheme {
        case "https": return .valid(url)
        case "http": return loopbackHosts.contains(host) ? .valid(url) : .invalid
        default: return .invalid
        }
    }
}
