import AppKit
import CoreGraphics
import ImageIO
import Observation
import RIPdioKit
import SwiftUI

@MainActor @Observable
final class AppModel {
    /// Keychain service for every RIPdio secret (Spotify Client ID, refresh token, keys).
    static let keychainService = "app.ripdio.RIPdio"

    let api: SpotifyAPI
    /// What the library screens read from; the real API, or the preview's fake catalog.
    let catalog: any CatalogAPI
    let library: LibraryStore
    let coordinator: PlaybackCoordinator
    /// Song names and lengths for the current queue item, shared by now playing's Up next list
    /// and the mini player's flip side so they never fetch the same item twice.
    let queueDetails: QueueDetails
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
    /// Mini player mode: the strip shows in place of the big window. Remembered across quits
    /// (`MiniPlayerModeStore`); never read or written by the DEBUG preview.
    private(set) var isMiniPlayer: Bool { didSet { if !isPreview { miniStore.isMini = isMiniPlayer } } }
    /// Settings switch: the strip stays on top of other windows (on by default).
    var miniPlayerFloats: Bool {
        didSet {
            if !isPreview { miniStore.floats = miniPlayerFloats }
            miniWindow?.level = miniPlayerFloats ? .floating : .normal
        }
    }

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
    @ObservationIgnored private let miniStore = MiniPlayerModeStore(defaults: .standard)
    /// The big window, kept alive (ordered out, never closed) while the strip shows, so its frame
    /// and page survive.
    @ObservationIgnored private(set) weak var mainWindow: NSWindow?
    @ObservationIgnored private(set) weak var miniWindow: NSWindow?
    /// SwiftUI's `openWindow`, handed over by the main window's view (the model can't reach it).
    @ObservationIgnored var openWindowAction: OpenWindowAction?
    /// The next strip to appear comes up without becoming key (the launch restore).
    @ObservationIgnored private(set) var miniOpensQuietly = false
    @ObservationIgnored private var launchRestoreDone = false
    /// Until then, the big window showing itself during a mini-mode launch is SwiftUI's own show
    /// at launch and is hidden again; after it, the person brought it up (Window menu): leave mini.
    @ObservationIgnored private var launchHideUntil: Date?
    @ObservationIgnored private var mainObservers: [NSObjectProtocol] = []
    /// Leaving mini mode had to open a new big window (none was attached, e.g. macOS restored
    /// only the strip): the strip closes once that window arrives, never before.
    @ObservationIgnored private var stripClosesWhenMainAttaches = false
    /// Set when the app starts quitting: windows closing after that don't change the mode.
    @ObservationIgnored var isTerminating = false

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
        self.queueDetails = QueueDetails(catalog: catalog)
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
        let mini = MiniPlayerModeStore(defaults: .standard)
        self.isMiniPlayer = preview ? false : mini.isMini
        self.miniPlayerFloats = preview ? true : mini.floats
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
        isTerminating = true
        coordinator.flush()
    }

    // MARK: - Mini player

    /// ⌥⌘M, Window ▸ Mini Player, the player bar's icon: hides the big window and shows the strip.
    /// Does nothing while the setup wizard is open (it lives in the big window).
    func enterMiniPlayer() {
        guard !showOnboarding else { return }
        guard !isMiniPlayer else { showMiniWindow(activating: true); return }
        isMiniPlayer = true
        // Transparent for as long as the mode is mini, so it can't flash if anything orders it in.
        mainWindow?.alphaValue = 0
        mainWindow?.orderOut(nil)
        showMiniWindow(activating: true)
    }

    /// "Back to full app", the strip's close button, ⌥⌘M again: the big window comes back where
    /// it was, on the page it was on, then the strip closes.
    func exitMiniPlayer() {
        guard isMiniPlayer else { return }
        // The big window shows first, so closing the strip never leaves RIPdio with no window
        // (which would quit it). With no big window and no way to open one, stay in mini mode.
        if let mainWindow {
            isMiniPlayer = false
            mainWindow.alphaValue = 1
            mainWindow.makeKeyAndOrderFront(nil)
            NSApp.activate()
            closeStrip()
        } else if let openWindowAction {
            isMiniPlayer = false
            stripClosesWhenMainAttaches = true
            openWindowAction(id: "main")
            NSApp.activate()
        }
    }

    private func closeStrip() {
        let strip = miniWindow
        miniWindow = nil
        strip?.close()
    }

    func toggleMiniPlayer() {
        isMiniPlayer ? exitMiniPlayer() : enterMiniPlayer()
    }

    /// Shows the strip: makes it key when opened on purpose; on the launch restore (and the Dock
    /// icon) it only orders front, so it never takes keyboard focus from another app.
    func showMiniWindow(activating: Bool) {
        if let miniWindow, miniWindow.isVisible || miniWindow.isMiniaturized {
            if miniWindow.isMiniaturized { miniWindow.deminiaturize(nil) }
            if activating { miniWindow.makeKeyAndOrderFront(nil) } else { miniWindow.orderFrontRegardless() }
            return
        }
        miniOpensQuietly = !activating
        openWindowAction?(id: "mini")
    }

    /// The big window's configurator reports its window. On the first launch in mini mode it is
    /// hidden again and the strip opens in its place.
    func attachMainWindow(_ window: NSWindow) {
        mainWindow = window
        mainObservers.forEach(NotificationCenter.default.removeObserver)
        // Becoming key, or becoming visible on screen (ordered in without becoming key).
        let names: [Notification.Name] = [NSWindow.didBecomeKeyNotification,
                                          NSWindow.didChangeOcclusionStateNotification]
        mainObservers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.mainWindowShowed() }
            }
        }
        if isMiniPlayer { window.alphaValue = 0 }
        if stripClosesWhenMainAttaches {
            stripClosesWhenMainAttaches = false
            window.alphaValue = 1
            closeStrip()
        }
        restoreMiniPlayerIfNeeded()
    }

    /// The big window became key or visible while the strip is the mode.
    private func mainWindowShowed() {
        guard isMiniPlayer, let mainWindow else { return }
        guard mainWindow.isKeyWindow || (mainWindow.isVisible && mainWindow.occlusionState.contains(.visible))
        else { return }
        if let until = launchHideUntil, Date() < until {
            mainWindow.orderOut(nil)
        } else {
            exitMiniPlayer()
        }
    }

    /// Runs once, when both the big window and `openWindow` are known.
    func restoreMiniPlayerIfNeeded() {
        guard !launchRestoreDone, let window = mainWindow, openWindowAction != nil else { return }
        launchRestoreDone = true
        guard isMiniPlayer else { return }
        // The setup wizard lives in the big window: never hide it behind the strip.
        guard !showOnboarding else { isMiniPlayer = false; window.alphaValue = 1; return }
        // SwiftUI shows (and keys) the big window itself after this; hide it now and again on the
        // next turn. It stays transparent until mini mode ends (`exitMiniPlayer`).
        window.alphaValue = 0
        launchHideUntil = Date().addingTimeInterval(2)
        window.orderOut(nil)
        DispatchQueue.main.async { [weak self, weak window] in
            guard let window else { return }
            if self?.isMiniPlayer == true { window.orderOut(nil) }
        }
        showMiniWindow(activating: false)
    }

    /// The strip's configurator reports its window. A strip the system brought back while RIPdio
    /// isn't in mini mode (window restoration) is closed.
    func attachMiniWindow(_ window: NSWindow) -> Bool {
        guard isMiniPlayer else {
            DispatchQueue.main.async { window.close() }
            return false
        }
        miniWindow = window
        return true
    }

    /// Takes the quiet-open request for the strip that is appearing now.
    func consumeMiniOpensQuietly() -> Bool {
        defer { miniOpensQuietly = false }
        return miniOpensQuietly
    }

    /// The strip is closing. From its close button (or ⌘W) that means back to the full app; when
    /// RIPdio is quitting, the mode is left as it was so the next launch comes back the same way.
    func miniWindowWillClose(_ window: NSWindow) {
        if miniWindow === window { miniWindow = nil }
        guard !isTerminating, isMiniPlayer else { return }
        exitMiniPlayer()
    }

    /// Dock icon clicked while in mini mode: show the strip, not the big window. Returns whether
    /// AppKit should go on with its usual reopen.
    func handleReopen() -> Bool {
        guard isMiniPlayer else { return true }
        showMiniWindow(activating: true)
        return false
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
        // From the mini player: back to the big window, showing now playing.
        if isMiniPlayer { exitMiniPlayer(); showNowPlaying = true; return }
        showNowPlaying.toggle()
    }

    /// Cmd-F. Does nothing while the setup wizard covers the window.
    func focusSearch() {
        guard !showOnboarding else { return }
        exitMiniPlayer()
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
