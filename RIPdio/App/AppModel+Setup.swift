import AppKit
import Foundation
import RIPdioKit

/// Every secret RIPdio stores. Live: the Keychain. DEBUG preview: memory only, so screenshots
/// never read or write the real Keychain.
final class SecretStore: @unchecked Sendable {
    private let keychain: KeychainStore?
    private let lock = NSLock()
    private var memory: [SecretKey: String] = [:]

    init(keychain: KeychainStore?) { self.keychain = keychain }

    func get(_ key: SecretKey) -> String? {
        if let keychain { return keychain.get(key) }
        return lock.withLock { memory[key] }
    }

    /// Trims the value; an empty value removes the item rather than storing "".
    func set(_ raw: String, for key: SecretKey) throws {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { remove(key); return }
        if let keychain { try keychain.set(value, for: key) } else { lock.withLock { memory[key] = value } }
    }

    func remove(_ key: SecretKey) {
        if let keychain { keychain.remove(key) } else { _ = lock.withLock { memory.removeValue(forKey: key) } }
    }

    func has(_ key: SecretKey) -> Bool { !(get(key) ?? "").isEmpty }
}

/// The links the wizard, Settings and "How RIPdio works" open (always in the default browser).
enum SetupLinks {
    static let spotifyDashboard = URL(string: "https://developer.spotify.com/dashboard")!
    static let spotifyDevelopers = URL(string: "https://developer.spotify.com")!
    static let spotifyDownload = URL(string: "https://www.spotify.com/download/mac/")!
    static let listenBrainz = URL(string: "https://listenbrainz.org")!
    static let listenBrainzSignUp = URL(string: "https://musicbrainz.org/register")!
    static let listenBrainzConnectSpotify = URL(string: "https://listenbrainz.org/settings/music-services/details/")!
    static let listenBrainzImport = URL(string: "https://listenbrainz.org/settings/import/")!
    static let listenBrainzToken = URL(string: "https://listenbrainz.org/settings/")!
    static let spotifyPrivacy = URL(string: "https://www.spotify.com/account/privacy/")!
    static let musicBrainz = URL(string: "https://musicbrainz.org")!

    static func open(_ url: URL) { NSWorkspace.shared.open(url) }

    /// The dashboard page for the user's own Spotify app (it needs their Client ID).
    static func spotifyApp(clientID: String) -> URL {
        let id = clientID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return id.isEmpty ? spotifyDashboard : URL(string: "https://developer.spotify.com/dashboard/\(id)")!
    }

    /// Where to get a key for each AI provider.
    static func aiKeys(_ kind: AIProviderKind) -> URL? {
        switch kind {
        case .anthropic: URL(string: "https://console.anthropic.com/settings/keys")
        case .openai: URL(string: "https://platform.openai.com/api-keys")
        case .gemini: URL(string: "https://aistudio.google.com/apikey")
        case .compatible: nil
        }
    }

    /// The provider's own site, for "How RIPdio works".
    static func aiProvider(_ kind: AIProviderKind) -> URL? {
        switch kind {
        case .anthropic: URL(string: "https://www.anthropic.com")
        case .openai: URL(string: "https://openai.com")
        case .gemini: URL(string: "https://ai.google.dev")
        case .compatible: nil
        }
    }
}

extension AIProviderKind {
    var displayName: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openai: "OpenAI"
        case .gemini: "Google Gemini"
        case .compatible: "OpenAI-compatible server"
        }
    }
}

extension AppModel {
    // MARK: - Spotify

    var spotifyClientID: String { secrets.get(.spotifyClientID) ?? "" }

    /// Stores (or, when empty, removes) the Client ID and swaps sign-in over to it. A new Client
    /// ID drops the old refresh token: it belongs to the old app.
    func saveSpotifyClientID(_ raw: String) throws {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id != spotifyClientID else { return }
        secrets.remove(.spotifyRefreshToken)
        tokens.auth = nil
        isSignedIn = false
        // The old app's sign-in is gone, and with it the account's library.
        forgetAccount()
        guard !id.isEmpty else {
            secrets.remove(.spotifyClientID)
            isSpotifyConfigured = isPreview
            return
        }
        try secrets.set(id, for: .spotifyClientID)
        if !isPreview {
            tokens.auth = SpotifyAuth(clientID: id, keychain: KeychainStore(service: Self.keychainService))
        }
        isSpotifyConfigured = true
    }

    /// Opens Spotify's sign-in page in the browser and waits for the redirect. Cancel the calling
    /// task to stop waiting (the loopback listener closes).
    ///
    /// Spotify always shows its consent page (`show_dialog`), so this can sign in as another
    /// account. When the account differs from the one loaded, the old account's library, queue and
    /// caches are forgotten before anything loads, so the two never mix (`SpotifyAccountSwitch`).
    /// When `/me` can't say which account it is, nothing is forgotten and nothing loads or saves
    /// until a `/me` answers (`confirmAccountIfPending`, when RIPdio comes forward, at launch and
    /// when a daily-limit block ends).
    func signInToSpotify() async throws {
        guard let auth = tokens.auth else { throw SpotifyAuthError.notSignedIn }
        let previousID = userID ?? UserDefaults.standard.string(forKey: "profileID")
        try await auth.signIn()
        let me = try? await api.me()
        switch SpotifyAccountSwitch.decide(previousID: previousID, signedInID: me?.id) {
        case .forget: forgetAccount()
        case .keep: UserDefaults.standard.removeObject(forKey: Self.unconfirmedAccountKey)
        case .unconfirmed:
            UserDefaults.standard.set(previousID, forKey: Self.unconfirmedAccountKey)
            isSignedIn = true
            library.loadError = Self.unconfirmedAccountMessage
            // Playing keeps working (local reads); a queue found to be another account's is
            // forgotten once `/me` answers.
            coordinator.start()
            return
        }
        isSignedIn = true
        spotifyDidConnect(profile: me)
    }

    /// The account RIPdio held before a sign-in whose account `/me` couldn't name yet.
    static let unconfirmedAccountKey = "accountUnconfirmedPrevious"
    static let unconfirmedAccountMessage = UserFacingError(
        message: "Signed in, but Spotify didn\u{2019}t say which account yet. RIPdio loads your library once it does.")

    /// A sign-in is waiting for `/me` to say which account it is: nothing loads or saves for it.
    var accountUnconfirmed: Bool {
        !isPreview && UserDefaults.standard.string(forKey: Self.unconfirmedAccountKey) != nil
    }

    /// Asks `/me` again for a sign-in it couldn't name (second review library I3); one at a time.
    /// Once it answers: another account is forgotten first, then everything loads as after any
    /// sign-in. Still no answer: nothing changes until the next try.
    func confirmAccountIfPending() async {
        guard accountUnconfirmed, accountCheck == nil else { return }
        // At most one `/me` every 5 minutes, however often RIPdio comes forward.
        if let last = lastAccountCheckAt, Date().timeIntervalSince(last) < 300 { return }
        lastAccountCheckAt = Date()
        let check = Task {
            defer { accountCheck = nil }
            guard let previous = UserDefaults.standard.string(forKey: Self.unconfirmedAccountKey),
                  let me = try? await api.me() else { return }
            UserDefaults.standard.removeObject(forKey: Self.unconfirmedAccountKey)
            if SpotifyAccountSwitch.decide(previousID: previous, signedInID: me.id) == .forget { forgetAccount() }
            if library.loadError == Self.unconfirmedAccountMessage { library.loadError = nil }
            spotifyDidConnect(profile: me)
        }
        accountCheck = check
        await check.value
    }

    /// Runs what `start()` skipped when there was no Client ID: polling, profile, library, discovery.
    func spotifyDidConnect(profile: SpotifyUser? = nil) {
        coordinator.start()
        Task {
            await reloadAfterSignIn(profile: profile)
            discovery.retry()
        }
    }

    // MARK: - ListenBrainz and rAIdio

    /// Saves the username and token. An empty token removes the saved one, so call it with the
    /// saved token to keep it.
    func saveListenBrainz(username: String, token: String) throws {
        try secrets.set(token, for: .listenBrainzToken)
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isPreview {
            var s = Settings()
            s.listenBrainzUsername = user.isEmpty ? nil : user
        }
    }

    /// Saves the typed taste description (trimmed and capped by `Settings`).
    func saveTaste(_ text: String) {
        guard !isPreview else { return }
        var s = Settings()
        s.tasteDescription = text
    }

    func saveAIKey(_ key: String, for kind: AIProviderKind) throws {
        try secrets.set(key, for: LLMProviders.secretKey(for: kind))
    }

    /// Ends the wizard on Home.
    /// Ends the wizard on Home. When the library is empty or its last load failed (Spotify's
    /// limit, say, which the wizard's Check has just seen pass), it is synced again now rather
    /// than at the next launch (F67).
    func finishOnboarding() {
        showOnboarding = false
        navigate(.home)
        guard isSpotifyConfigured, isSignedIn, !isPreview else { return }
        let empty = library.tracks.isEmpty && library.albums.isEmpty && library.playlists.isEmpty
        guard empty || library.loadError != nil else { return }
        Task {
            await refreshLibrary()
            discovery.retry()
        }
    }

    // MARK: - Checks

    func makeSetupChecks() -> SetupChecks {
        let secrets = secrets
        let api = api
        #if DEBUG
        if isPreview {
            let forbidden = CommandLine.arguments.contains("-RIPdioPreviewSpotifyForbidden")
            return SetupChecks(
                spotifyClientID: { secrets.get(.spotifyClientID) },
                spotifyProfile: {
                    if forbidden { throw SpotifyError.forbidden(reason: nil) }
                    let json = Data(#"{"id":"preview","display_name":"Preview User","images":[]}"#.utf8)
                    return try SpotifyAPI.decoder.decode(SpotifyUser.self, from: json)
                },
                spotifyPremiumProbe: {},
                spotifyApp: SpotifyAppLauncher(),
                aiProvider: { _, _ in throw RAIdioError.network })
        }
        #endif
        return SetupChecks(
            spotifyClientID: { secrets.get(.spotifyClientID) },
            spotifyProfile: { try await api.me() },
            // Player endpoints are the only place Spotify still says "Premium required".
            spotifyPremiumProbe: { _ = try await api.devices() },
            spotifyApp: SpotifyAppLauncher(),
            aiProvider: { kind, key in
                let s = Settings()
                // The connection test sends only fixed text ("Reply with OK."), so it gets a guard of
                // its own: it still blocks any Spotify link, and no Spotify name in the shared guard
                // (a song called "OK") can fail the test.
                return try LLMProviders.make(kind: kind, model: s.aiModel(for: kind), compatibleBaseURL: s.compatibleBaseURL,
                                             key: { _ in key }, checker: RAIdioRequestGuard())
            })
    }
}
