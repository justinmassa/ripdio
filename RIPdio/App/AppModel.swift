import AppKit
import CoreGraphics
import ImageIO
import Observation
import RIPdioKit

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
    /// The one check every AI request passes (spec 6), shared by rAIdio and Recommendations, so a
    /// Spotify name either has seen is blocked for both.
    let requestGuard: RAIdioRequestGuard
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
    var blurSource: BlurSource?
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
    @ObservationIgnored var previewSetup: (@MainActor (AppModel) -> Void)?
    /// The first library load; discovery waits on it so saved albums and followed artists are known.
    @ObservationIgnored var libraryLoad: Task<Void, Never>?
    @ObservationIgnored var stationTask: Task<Void, Never>?

    init(api: SpotifyAPI, catalog: (any CatalogAPI)? = nil, engine: any PlaybackEngine,
                 coordinator: PlaybackCoordinator, tokens: SpotifyTokenSwitch, secrets: SecretStore,
                 configured: Bool, preview: Bool,
                 artLoader: ArtDataLoader? = nil, requestGuard: RAIdioRequestGuard = RAIdioRequestGuard(),
                 discovery: (LibraryStore) -> DiscoveryModel,
                 stations: (LibraryStore) -> StationBuilder,
                 raidio: (LibraryStore) -> RAIdioPanelModel) {
        self.api = api
        let catalog = catalog ?? api
        self.catalog = catalog
        let library = LibraryStore(api: catalog)
        self.library = library
        self.requestGuard = requestGuard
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
        // Recommendations skip albums you saved without a lookup, so they wait for the library.
        self.discovery.prepareRecommendations = { [weak self] in await self?.awaitLibrary() }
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
        // Once: the earlier version's key, username and cached results, before any cache is read.
        LegacyCleanup.run(keychain: keychain, defaults: .standard, cacheDirectory: SpotifyResolver.defaultCacheDirectory)
        let clientID = keychain.get(.spotifyClientID) ?? ""
        let auth = clientID.isEmpty ? nil : SpotifyAuth(clientID: clientID, keychain: keychain)
        let tokens = SpotifyTokenSwitch(auth)
        // Every name any Spotify response carries, for rAIdio's request guard.
        let corpus = SpotifyNameCorpus()
        let api = SpotifyAPI(tokens: tokens, nameCorpus: corpus, quota: .persistent)
        let deviceName = Host.current().localizedName ?? ""
        let engine = ConnectEngine(api: api, localDeviceName: deviceName)
        let coordinator = PlaybackCoordinator(engine: engine, localDeviceName: deviceName)
        // One limiter for every Spotify call discovery and stations make.
        let limiter = RequestLimiter(permits: 4)
        let resolver = SpotifyResolver(search: api, limiter: limiter)
        // Each artist's albums page, kept a week and shared by New Releases and stations: Spotify
        // gives that endpoint a small daily allowance.
        let artistAlbums = ArtistAlbumsCache(directory: SpotifyResolver.defaultCacheDirectory)
        let listenBrainz = ListenBrainzHub(token: { keychain.get(.listenBrainzToken) })
        let requestGuard = RAIdioRequestGuard(observer: requestLog)
        let model = AppModel(api: api, engine: engine, coordinator: coordinator,
                        tokens: tokens, secrets: SecretStore(keychain: keychain),
                        configured: auth != nil, preview: false, requestGuard: requestGuard,
                        discovery: { library in
                            liveDiscovery(api: api, library: library, limiter: limiter, resolver: resolver,
                                          listenBrainz: listenBrainz, corpus: corpus, requestGuard: requestGuard,
                                          artistAlbums: artistAlbums)
                        },
                        stations: { library in
                            liveStations(api: api, library: library, limiter: limiter, resolver: resolver,
                                         listenBrainz: listenBrainz, artistAlbums: artistAlbums)
                        },
                        raidio: { library in
                            liveRAIdio(api: api, corpus: corpus, resolver: resolver, listenBrainz: listenBrainz,
                                       requestGuard: requestGuard)
                        })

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
        // Without a Client ID, or signed out (a Client ID but no sign-in), there is nothing to
        // poll; signing in starts it (`spotifyDidConnect`).
        guard isSpotifyConfigured, secrets.has(.spotifyRefreshToken) else { return }
        coordinator.start()
        Task { await loadProfile() }
    }

    func willTerminate() {
        coordinator.flush()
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
