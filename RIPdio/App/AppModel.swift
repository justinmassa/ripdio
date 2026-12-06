import AppKit
import CoreGraphics
import ImageIO
import Observation
import RIPdioKit

/// Every place the main content area can show. Later tasks add a view for each.
enum Route: Hashable {
    case home, trending, newReleases, recommendations, browse, stations
    case favorites, playlist(id: String), playlists
    case album(id: String), artist(id: String), search(String)
    /// One Browse genre or mood.
    case tag(String)
    case raidio, settings
    /// "How RIPdio works": what each service does, what stays on this Mac, credits.
    case howItWorks

    var title: String {
        switch self {
        case .home: "Home"
        case .trending: "Trending"
        case .newReleases: "New Releases"
        case .recommendations: "Recommendations"
        case .browse: "Browse"
        case .stations: "Stations"
        case .favorites: "Favorites"
        case .playlist: "Playlist"
        case .playlists: "Playlists"
        case .album: "Album"
        case .artist: "Artist"
        case .search(let q): q.isEmpty ? "Search" : "Search for \u{201C}\(q)\u{201D}"
        case .tag(let t): t
        case .raidio: "rAIdio"
        case .settings: "Settings"
        case .howItWorks: "How RIPdio works"
        }
    }
}

/// A playlist as the sidebar lists it.
struct SidebarPlaylist: Identifiable, Hashable {
    let id: String
    let name: String
    /// Owned or collaborative: songs can be dropped on it and it's offered in "Add to playlist".
    var editable = true
}

/// Loads cached art bytes; handed to views through the environment.
struct ArtDataLoader: Sendable {
    let load: @Sendable (URL) async throws -> Data
}

/// Stands in for Spotify sign-in until onboarding stores a Client ID.
private struct UnconfiguredTokens: SpotifyTokenProviding {
    func accessToken() async throws -> String { throw SpotifyError.unauthorized }
    func invalidateAccessToken() async {}
}

/// The one token source behind `SpotifyAPI`. Onboarding and Settings swap the `SpotifyAuth` in
/// when a Client ID is saved, so the app never needs a relaunch.
final class SpotifyTokenSwitch: SpotifyTokenProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _auth: SpotifyAuth?

    init(_ auth: SpotifyAuth?) { _auth = auth }

    var auth: SpotifyAuth? {
        get { lock.withLock { _auth } }
        set { lock.withLock { _auth = newValue } }
    }

    func accessToken() async throws -> String {
        guard let auth else { throw SpotifyAuthError.notSignedIn }
        return try await auth.accessToken()
    }

    func invalidateAccessToken() async { await auth?.invalidateAccessToken() }
}

@MainActor @Observable
final class AppModel {
    /// Keychain service for every RIPdio secret (Spotify Client ID, refresh token, keys).
    static let keychainService = "app.ripdio.RIPdio"

    let api: SpotifyAPI
    /// What the library screens read from; the real API, or the preview's fake catalog.
    let catalog: any CatalogAPI
    let library: LibraryStore
    let coordinator: PlaybackCoordinator
    /// Home, Trending, New Releases, Recommendations and Browse.
    let discovery: DiscoveryModel
    /// Builds artist stations, You FM and AutoPlay (the queue's refills and the Stations screen).
    let stationBuilder: StationBuilder
    /// The rAIdio panel: its agent, the current list and the first-use disclosure.
    let raidio: RAIdioPanelModel
    var route: Route = .home
    private(set) var backStack: [Route] = []
    private(set) var forwardStack: [Route] = []

    /// False until a Spotify Client ID is in the Keychain.
    var isSpotifyConfigured: Bool
    /// The setup wizard, shown over the window on first launch and from Settings.
    var showOnboarding = false
    /// The "Modern look" (glass toolbar). Persists in `Settings`; switching is live.
    var modernChrome: Bool { didSet { if !isPreview { var s = Settings(); s.modernChrome = modernChrome } } }
    var userName: String?
    /// The signed-in Spotify user's ID, for "is this playlist mine".
    var userID: String?
    /// A failed library action (add to playlist, reorder) shown in the error strip.
    var actionError: UserFacingError?
    /// The open "+" action menu, drawn by the window's overlay host.
    var actionMenu: ActionMenuRequest?
    /// Mirrors the toolbar search field's focus so the dropdown knows when to show.
    var searchFieldFocused = false
    /// Bumped to ask the toolbar to drop search focus (a dropdown row was picked).
    private(set) var searchDismissRequest = 0
    /// Bumped after songs are added to a playlist so an open playlist page reloads.
    var playlistEdits = 0
    var playlists: [SidebarPlaylist] = []
    /// Where the player bar's blurred background comes from; nil when nothing is playing.
    private(set) var blurSource: BlurSource?
    var showNowPlaying = false
    var searchText = ""
    /// Bumped to ask the toolbar to focus the search field (Cmd-F).
    private(set) var searchFocusRequest = 0
    /// Last volume set from the player bar, 0...1.
    var volume: Double = 0.7
    /// Stations screen: the slider (familiar 0 ... adventurous 1) and the AutoPlay switch.
    /// Both persist in `Settings`; the coordinator reads AutoPlay from the same defaults.
    var adventurousness: Double { didSet { var s = Settings(); s.adventurousness = adventurousness } }
    var autoPlay: Bool { didSet { var s = Settings(); s.autoPlay = autoPlay } }
    /// True while a station's first songs are being found.
    var isBuildingStation = false

    @ObservationIgnored let artLoader: ArtDataLoader
    @ObservationIgnored private let engine: any PlaybackEngine
    /// Spotify sign-in; its `SpotifyAuth` is replaced when the Client ID changes.
    @ObservationIgnored let tokens: SpotifyTokenSwitch
    /// Every secret RIPdio stores: the Keychain, or memory only in the DEBUG preview.
    @ObservationIgnored let secrets: SecretStore
    /// The wizard's and Settings' Check buttons.
    @ObservationIgnored private(set) lazy var setupChecks: SetupChecks = makeSetupChecks()
    @ObservationIgnored private let artCache: ArtCache
    @ObservationIgnored private let blurArt: BlurArtSource
    @ObservationIgnored let isPreview: Bool
    @ObservationIgnored private var started = false
    @ObservationIgnored private var bridge: NowPlayingBridge?
    @ObservationIgnored private var keyboard: KeyboardShortcuts?
    @ObservationIgnored private var blurKey: String?
    @ObservationIgnored private var previewSetup: (@MainActor (AppModel) -> Void)?
    /// The first library load; discovery waits on it so saved albums and followed artists are known.
    @ObservationIgnored private var libraryLoad: Task<Void, Never>?
    @ObservationIgnored var stationTask: Task<Void, Never>?

    private init(api: SpotifyAPI, catalog: (any CatalogAPI)? = nil, engine: any PlaybackEngine,
                 coordinator: PlaybackCoordinator, tokens: SpotifyTokenSwitch, secrets: SecretStore,
                 configured: Bool, preview: Bool,
                 artLoader: ArtDataLoader? = nil, discovery: (LibraryStore) -> DiscoveryModel,
                 stations: (LibraryStore) -> StationBuilder,
                 raidio: (LibraryStore) -> RAIdioPanelModel) {
        self.api = api
        let catalog = catalog ?? api
        self.catalog = catalog
        let library = LibraryStore(api: catalog)
        self.library = library
        self.discovery = discovery(library)
        let builder = stations(library)
        self.stationBuilder = builder
        self.raidio = raidio(library)
        let settings = Settings()
        self.adventurousness = settings.adventurousness
        self.autoPlay = settings.autoPlay
        var modern = settings.modernChrome
        #if DEBUG
        if CommandLine.arguments.contains("-RIPdioModern") { modern = true }
        #endif
        self.modernChrome = modern
        self.engine = engine
        self.coordinator = coordinator
        self.tokens = tokens
        self.secrets = secrets
        self.isSpotifyConfigured = configured
        self.isPreview = preview
        let cache = ArtCache()
        self.artCache = cache
        self.blurArt = BlurArtSource(cache: cache)
        self.artLoader = artLoader ?? ArtDataLoader { try await cache.data(for: $0) }
        wireStations(builder)
    }

    /// The real app, or the DEBUG-only preview when launched with `-RIPdioPreview`.
    static func make() -> AppModel {
        #if DEBUG
        if CommandLine.arguments.contains("-RIPdioPreview") { return preview() }
        #endif
        return live()
    }

    private static func live() -> AppModel {
        let keychain = KeychainStore(service: keychainService)
        let clientID = keychain.get(.spotifyClientID) ?? ""
        let auth = clientID.isEmpty ? nil : SpotifyAuth(clientID: clientID, keychain: keychain)
        let tokens = SpotifyTokenSwitch(auth)
        // Every name any Spotify response carries, for rAIdio's request guard.
        let corpus = SpotifyNameCorpus()
        let api = SpotifyAPI(tokens: tokens, nameCorpus: corpus)
        let deviceName = Host.current().localizedName ?? ""
        let engine = ConnectEngine(api: api, localDeviceName: deviceName)
        let coordinator = PlaybackCoordinator(engine: engine, localDeviceName: deviceName)
        // One limiter for every Spotify call discovery and stations make.
        let limiter = RequestLimiter(permits: 4)
        let resolver = SpotifyResolver(search: api, limiter: limiter)
        let model = AppModel(api: api, engine: engine, coordinator: coordinator,
                        tokens: tokens, secrets: SecretStore(keychain: keychain),
                        configured: auth != nil, preview: false,
                        discovery: { library in
                            liveDiscovery(api: api, library: library, limiter: limiter, resolver: resolver)
                        },
                        stations: { library in
                            liveStations(api: api, library: library, limiter: limiter, resolver: resolver)
                        },
                        raidio: { library in liveRAIdio(api: api, corpus: corpus, resolver: resolver) })
        // First launch (no Client ID), or setup left before sign-in finished: open the wizard.
        model.showOnboarding = auth == nil || keychain.get(.spotifyRefreshToken) == nil
        return model
    }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        let bridge = NowPlayingBridge(coordinator: coordinator)
        bridge.start()
        self.bridge = bridge
        let keyboard = KeyboardShortcuts(model: self)
        keyboard.install()
        self.keyboard = keyboard

        if let previewSetup {
            previewSetup(self)
            return
        }
        // Without a Client ID there is nothing to poll; onboarding (later) restarts this.
        guard isSpotifyConfigured else { return }
        coordinator.start()
        Task { await loadProfile() }
    }

    func willTerminate() {
        coordinator.flush()
    }

    func loadProfile() async {
        if let me = try? await api.me() {
            userName = me.displayName ?? me.id
            userID = me.id
        }
        await libraryTask().value
    }

    /// After a sign-in: a fresh profile and a fresh library load. The cached first load may have
    /// run (and failed) before there was a token, so it is replaced: a load still running is
    /// cancelled and waited for first, so two loads never write the library at once.
    func reloadAfterSignIn() async {
        if let me = try? await api.me() {
            userName = me.displayName ?? me.id
            userID = me.id
        }
        if let old = libraryLoad {
            old.cancel()
            await old.value
        }
        let t = Task { await refreshLibrary() }
        libraryLoad = t
        await t.value
    }

    /// Returns once the first library load has finished (starting it if nothing has yet).
    func awaitLibrary() async {
        guard isSpotifyConfigured || isPreview else { return }
        await libraryTask().value
    }

    private func libraryTask() -> Task<Void, Never> {
        if let libraryLoad { return libraryLoad }
        let t = Task { await refreshLibrary() }
        libraryLoad = t
        return t
    }

    /// Reloads Favorites and Playlists, then the sidebar's playlist list.
    func refreshLibrary() async {
        await library.refresh()
        syncSidebarPlaylists()
    }

    /// Reloads when Favorites or Playlists appears or the app comes forward, at most once a minute.
    func refreshLibraryIfStale() async {
        guard isSpotifyConfigured || isPreview else { return }
        await library.refreshIfStale(olderThan: .seconds(60))
        syncSidebarPlaylists()
    }

    private func syncSidebarPlaylists() {
        playlists = library.playlists.map {
            SidebarPlaylist(id: $0.id, name: $0.name, editable: isEditable($0))
        }
    }

    /// The user's own playlists and collaborative ones can be changed; followed ones can't.
    func isEditable(_ p: Playlist) -> Bool {
        p.collaborative || (userID != nil && p.ownerID == userID)
    }

    func signOut() {
        guard let auth = tokens.auth else { return }
        Task { await auth.signOut() }
        forgetAccount()
    }

    /// Drops everything that belonged to the signed-in account (profile, library, sidebar
    /// playlists) and stops polling Spotify until the next sign-in (`spotifyDidConnect`).
    func forgetAccount() {
        coordinator.stop()
        libraryLoad?.cancel()
        libraryLoad = nil
        library.reset()
        userName = nil
        userID = nil
        playlists = []
    }

    // MARK: - Navigation

    func navigate(_ r: Route) {
        showNowPlaying = false
        guard r != route else { return }
        backStack.append(route)
        forwardStack.removeAll()
        route = r
    }

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    func goBack() {
        guard let r = backStack.popLast() else { return }
        forwardStack.append(route)
        route = r
    }

    func goForward() {
        guard let r = forwardStack.popLast() else { return }
        backStack.append(route)
        route = r
    }

    /// Cmd-U. Does nothing while the setup wizard covers the window.
    func toggleNowPlaying() {
        guard !showOnboarding else { return }
        showNowPlaying.toggle()
    }

    /// Cmd-F. Does nothing while the setup wizard covers the window.
    func focusSearch() {
        guard !showOnboarding else { return }
        searchFocusRequest += 1
    }
    func dismissSearch() { searchDismissRequest += 1 }

    func submitSearch() {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        navigate(.search(q))
    }

    // MARK: - Player bar support

    /// The coordinator has no volume call yet, so this goes straight to the engine.
    func setVolume(_ value: Double) {
        volume = value
        guard isSpotifyConfigured || isPreview else { return }
        let engine = engine
        let percent = Int((value * 100).rounded())
        Task { try? await engine.setVolume(percent) }
    }

    /// Finds the blurred-background source for the playing track's album. Never blurs Spotify's
    /// cover: the cover is loaded only so `BlurArtSource` can pick mesh colors from it.
    func refreshBlur(for track: Track?) async {
        guard !isPreview else { return }
        guard let track, let album = track.album else {
            blurKey = nil
            blurSource = nil
            return
        }
        guard blurKey != album.id else { return }
        blurKey = album.id
        let coverURL = album.images.first.flatMap { URL(string: $0.url) }
        let cache = artCache
        // A track's album has no UPC; the full album does, and the UPC lookup matches best.
        let upc = (try? await api.album(id: album.id))?.upc
        guard blurKey == album.id else { return }
        let source = await blurArt.blurSource(upc: upc,
                                              artist: track.artists.first?.name ?? "",
                                              album: album.name) {
            guard let coverURL, let data = try? await cache.data(for: coverURL),
                  let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(src, 0, nil)
        }
        if blurKey == album.id { blurSource = source }
    }
}

#if DEBUG
// MARK: - Preview (DEBUG only): a fake engine and sample queue for screenshots without Spotify.

extension AppModel {
    static let previewColors = [KitColor(hex: "#8c5a3c"), KitColor(hex: "#3f5f78"), KitColor(hex: "#b89466")]

    fileprivate static func preview() -> AppModel {
        let remote = CommandLine.arguments.contains("-RIPdioPreviewRemote")
        let localName = "RIPdio Preview Mac"
        let engine = PreviewEngine(deviceName: remote ? "Living Room Speaker" : localName)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RIPdioPreview-\(UUID().uuidString)", isDirectory: true)
        let coordinator = PlaybackCoordinator(engine: engine,
                                              queueStore: QueueStore(directory: dir),
                                              playLog: PlayLog(directory: dir),
                                              localDeviceName: localName)
        let model = AppModel(api: SpotifyAPI(tokens: UnconfiguredTokens()), catalog: PreviewCatalog(), engine: engine,
                             coordinator: coordinator, tokens: SpotifyTokenSwitch(nil),
                             secrets: SecretStore(keychain: nil), configured: true, preview: true,
                             artLoader: PreviewCatalog.artLoader,
                             discovery: { _ in PreviewDiscovery.model(directory: dir) },
                             stations: { _ in PreviewStations.builder() },
                             raidio: { _ in PreviewRAIdio.panel() })
        model.userName = "Preview User"
        model.userID = PreviewCatalog.userID
        model.blurSource = .mesh(previewColors)
        model.route = PreviewCatalog.launchRoute()
        if PreviewSetup.onboardingStep != nil {
            // A first launch: the wizard is open and nobody is signed in yet.
            model.showOnboarding = true
            model.userName = nil
            try? model.secrets.set("0123456789abcdef0123456789abcdef", for: .spotifyClientID)
        }
        if PreviewStations.seedsRecents { PreviewStations.seedRecents(PlayLog(directory: dir)) }
        model.previewSetup = { m in
            _ = m.libraryTask()
            if let q = PreviewCatalog.launchSearch() {
                m.searchText = q
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { m.focusSearch() }
            }
            m.showNowPlaying = PreviewCatalog.opensNowPlaying
            m.coordinator.start()
            // `-RIPdioPreviewEmptyQueue` leaves the queue empty (now playing's empty state).
            guard !PreviewCatalog.emptyQueue else { return }
            if PreviewStations.startsStation {
                m.startStation(.artist(name: "Preview artist"))
                return
            }
            let item = QueueItem(kind: .album(id: "preview-album"), title: "Preview album",
                                 subtitle: "Preview artist", artURL: PreviewCatalog.artURL(0),
                                 trackURIs: PreviewEngine.trackURIs)
            m.coordinator.play(item, gesture: .plain)
            // A few more preview albums so Up next has rows to show.
            Task {
                let more: [ActionTarget] = [2, 5, 9].map { .album(PreviewCatalog.albums[$0]) }
                for target in more {
                    if let next = try? await m.queueItem(for: target) { m.coordinator.play(next, gesture: .later) }
                }
            }
        }
        return model
    }
}

/// Pretends to be Spotify: remembers what it was told to play and reports it back.
private actor PreviewEngine: PlaybackEngine {
    static let trackURIs = (1...3).map { "spotify:track:preview\($0)" }

    private let deviceName: String
    private var uri: String?
    private var startMs = 0
    private var startedAt = Date()
    private var playing = false

    init(deviceName: String) { self.deviceName = deviceName }

    func prepare() async throws -> Device { try Self.decode(Self.deviceJSON(deviceName)) }
    func play(trackURIs: [String], startMs: Int) async throws {
        uri = trackURIs.first; self.startMs = startMs; startedAt = Date(); playing = true
    }
    func pause() async throws { startMs = elapsed(); playing = false }
    func resume() async throws { startedAt = Date(); playing = true }
    func seek(ms: Int) async throws { startMs = ms; startedAt = Date() }
    func setVolume(_ percent: Int) async throws {}
    func devices() async throws -> [Device] { [try await prepare()] }
    func transferHere() async throws {}

    func state() async throws -> PlaybackState? {
        // The remote variant shows a track even though RIPdio never sent one.
        let current = uri ?? (deviceName == "RIPdio Preview Mac" ? nil : Self.trackURIs[0])
        guard let current else { return nil }
        // Station songs (see `PreviewStations`) carry their own artist and title.
        let station = PreviewStations.parse(current)
        let n = Self.trackURIs.firstIndex(of: current)
        guard station != nil || n != nil else { return nil }
        let name = station?.title ?? "Preview track \((n ?? 0) + 1)"
        let artist = station?.artist ?? "Preview artist"
        let json = """
        {"device": \(Self.deviceJSON(deviceName)), "is_playing": \(uri == nil ? true : playing),
         "progress_ms": \(uri == nil ? 83_000 : elapsed()), "shuffle_state": false, "repeat_state": "off",
         "item": {"id": "preview\((n ?? 0) + 1)", "name": "\(name)", "uri": "\(current)",
                  "duration_ms": 245000, "track_number": \((n ?? 0) + 1), "explicit": false,
                  "artists": [{"id": "preview-artist", "name": "\(artist)", "uri": "spotify:artist:preview"}],
                  "album": {"id": "preview-album", "name": "Preview album", "uri": "spotify:album:preview", "images": []}}}
        """
        return try Self.decode(json)
    }

    private func elapsed() -> Int {
        playing ? startMs + Int(Date().timeIntervalSince(startedAt) * 1000) : startMs
    }

    private static func deviceJSON(_ name: String) -> String {
        #"{"id": "preview-device", "name": "\#(name)", "type": "Computer", "is_active": true, "volume_percent": 70}"#
    }

    private static func decode<T: Decodable>(_ json: String) throws -> T {
        try SpotifyAPI.decoder.decode(T.self, from: Data(json.utf8))
    }
}
#endif
