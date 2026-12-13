import AppKit
import CoreGraphics
import ImageIO
import OSLog
import Observation
import RIPdioKit
import SwiftUI

private let miniLog = Logger(subsystem: "app.ripdio", category: "mini-player")

@MainActor @Observable
final class AppModel {
    /// Keychain service for every RIPdio secret (Spotify Client ID, refresh token, keys).
    static let keychainService = "app.ripdio.RIPdio"

    let api: SpotifyAPI
    /// What the library screens read from; the real API, or the preview's fake catalog.
    let catalog: any CatalogAPI
    let library: LibraryStore
    /// The library and playlist rows kept between launches; nil in the preview.
    let libraryDisk: LibraryDiskStore?
    let coordinator: PlaybackCoordinator
    /// Song names and lengths for the current queue item, shared by now playing's Up next list
    /// and the mini player's flip side so they never fetch the same item twice.
    let queueDetails: QueueDetails
    /// Home, Trending, New Releases, Recommendations and Browse.
    let discovery: DiscoveryModel
    /// Builds artist and label stations, You FM and AutoPlay (the queue's refills and the Stations screen).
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
    /// A Spotify sign-in is stored (a refresh token). False after Sign out or a new Client ID,
    /// true after a sign-in; the toolbar's name, rAIdio and the AI recommendations read it.
    var isSignedIn: Bool
    /// The setup wizard, shown over the window on first launch and from Settings.
    var showOnboarding = false
    /// The "Modern look" (glass toolbar). Persists in `Settings`; switching is live.
    var modernChrome: Bool { didSet { if !isPreview { var s = Settings(); s.modernChrome = modernChrome } } }
    var userName: String?
    /// The signed-in Spotify user's ID, for "is this playlist mine".
    var userID: String?
    /// A failed library action (add to playlist, reorder) shown in the error strip.
    var actionError: UserFacingError?
    /// macOS hasn't been answered about RIPdio controlling the Spotify app: songs play over
    /// Spotify Connect meanwhile, and the strip asks the person to allow it.
    var waitingForSpotifyPermission = false
    /// The open "+" action menu, drawn by the window's overlay host.
    var actionMenu: ActionMenuRequest?
    /// The toolbar search field's focus and whether it is being edited: the dropdown shows only
    /// while both hold (F82).
    var searchDropdown = SearchDropdownState()
    /// Where the search field and its dropdown are, in the window's top-left coordinates, so a
    /// click anywhere else closes the dropdown (`searchMouseDown`).
    @ObservationIgnored var searchFieldFrame: CGRect = .zero
    @ObservationIgnored var searchDropdownFrame: CGRect = .zero
    @ObservationIgnored private var searchClickMonitor: Any?
    /// Bumped to ask the toolbar to drop search focus (a dropdown row was picked).
    private(set) var searchDismissRequest = 0
    /// Bumped after songs are added to a playlist so an open playlist page reloads.
    var playlistEdits = 0
    var playlists: [SidebarPlaylist] = []
    /// Where the player bar's blurred background comes from; nil when nothing is playing.
    var blurSource: BlurSource?
    var showNowPlaying = false {
        didSet { if showNowPlaying { searchDropdown.close() } }
    }
    var searchText = ""
    /// Bumped to ask the toolbar to focus the search field (Cmd-F).
    private(set) var searchFocusRequest = 0
    /// Spotify's volume on this Mac, 0...1, as the coordinator last read or set it; follows a
    /// change made in the Spotify app. 0.7 only until the first read carries one.
    var volume: Double { Double(coordinator.volumePercent ?? 70) / 100 }
    /// Stations screen: the slider (familiar 0 ... adventurous 1) and the AutoPlay switch.
    /// Both persist in `Settings`; the coordinator reads AutoPlay from the same defaults.
    var adventurousness: Double { didSet { var s = Settings(); s.adventurousness = adventurousness } }
    var autoPlay: Bool { didSet { var s = Settings(); s.autoPlay = autoPlay } }
    /// True while a station's first songs are being found.
    var isBuildingStation = false
    /// Bumped each time a Spotify daily-limit block ends (`quotaLifted`): pages that couldn't load
    /// because of it (an artist's albums) load again.
    private(set) var quotaLifts = 0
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
    /// The AppleScript half of the live engine, for the Automation permission (nil in the preview).
    @ObservationIgnored var localEngine: AppleScriptEngine?
    /// Spotify sign-in; its `SpotifyAuth` is replaced when the Client ID changes.
    @ObservationIgnored let tokens: SpotifyTokenSwitch
    /// Every secret RIPdio stores: the Keychain, or memory only in the DEBUG preview.
    @ObservationIgnored let secrets: SecretStore
    /// The wizard's and Settings' Check buttons.
    @ObservationIgnored private(set) lazy var setupChecks: SetupChecks = makeSetupChecks()
    @ObservationIgnored private let artCache: ArtCache
    @ObservationIgnored private let blurArt: BlurArtSource
    /// Each album's UPC for the blur, on disk: `/albums/{id}` is asked once per album, ever.
    @ObservationIgnored private let upcCache = AlbumUPCCache(directory: SpotifyResolver.defaultCacheDirectory)
    @ObservationIgnored let isPreview: Bool
    @ObservationIgnored private var started = false
    @ObservationIgnored private var bridge: NowPlayingBridge?
    @ObservationIgnored private var keyboard: KeyboardShortcuts?
    @ObservationIgnored private var blurKey: String?
    @ObservationIgnored var previewSetup: (@MainActor (AppModel) -> Void)?
    /// The first library load; discovery waits on it so saved albums and followed artists are known.
    @ObservationIgnored var libraryLoad: Task<Void, Never>?
    @ObservationIgnored var stationTask: Task<Void, Never>?
    /// Artist pages read in full this session (an hour), so Back to one costs nothing.
    @ObservationIgnored let artistPages = ArtistPageCache()
    /// An artist page's website and Wikipedia bio (MusicBrainz, Wikidata, Wikipedia; no Spotify
    /// request). Nil in the preview, which shows none.
    @ObservationIgnored let artistAbout: ArtistAboutSource?
    /// The record labels behind an album, for the album page's label links (MusicBrainz; kept on
    /// disk 30 days). Nil in the preview, which shows none.
    @ObservationIgnored let albumLabels: AlbumLabels?
    /// MusicBrainz for label search and a label page's details (the app's one shared lookup).
    /// Nil in the preview, which finds no labels.
    @ObservationIgnored let labelSource: MusicBrainzLookup?
    /// The `/me` call naming a sign-in it couldn't name before (`confirmAccountIfPending`).
    @ObservationIgnored var accountCheck: Task<Void, Never>?
    @ObservationIgnored var lastAccountCheckAt: Date?
    /// A timer to the end of Spotify's current daily-limit block (no polling).
    @ObservationIgnored private var quotaWatcher: QuotaLiftWatcher?
    @ObservationIgnored private let miniStore = MiniPlayerModeStore(defaults: .standard)
    /// The big window, kept alive (ordered out, never closed) while the strip shows, so its frame
    /// and page survive. Held strongly so "Back to full app" always has it; cleared when it closes.
    @ObservationIgnored private(set) var mainWindow: NSWindow?
    @ObservationIgnored private(set) weak var miniWindow: NSWindow?
    /// A strip that appeared outside mini mode (macOS brought it back): closed once the big window
    /// is there, never before.
    @ObservationIgnored private weak var strayStrip: NSWindow?
    /// SwiftUI's `openWindow` from each window's view (the model can't reach it otherwise). Kept
    /// apart so a window can always be opened from a view that is still alive.
    @ObservationIgnored private var mainOpenWindow: OpenWindowAction?
    @ObservationIgnored private var stripOpenWindow: OpenWindowAction?
    /// The menu bar's `openWindow`, handed over when the commands are built: it exists even when
    /// no window does, so a launch that showed nothing can still open the big window (F45).
    @ObservationIgnored private var commandsOpenWindow: OpenWindowAction?
    /// The big window's close button hides it instead of closing it (F58).
    @ObservationIgnored private lazy var closeTarget = MainWindowCloseTarget(model: self)
    /// The launch check found nothing on screen and couldn't fix it yet: try again when RIPdio
    /// becomes active (a background launch makes no window until then).
    @ObservationIgnored private var launchRepairPending = false
    /// The big window is being opened to leave mini mode (or to replace a stray strip).
    @ObservationIgnored private var mainOpenRequestedAt: Date?
    /// The next strip to appear comes up without becoming key (the launch restore).
    @ObservationIgnored private(set) var miniOpensQuietly = false
    @ObservationIgnored private var launchRestoreDone = false
    /// Until then, the big window showing itself during a mini-mode launch is SwiftUI's own show
    /// at launch and is hidden again; after it, the person brought it up (Window menu): leave mini.
    @ObservationIgnored private var launchHideUntil: Date?
    @ObservationIgnored private var mainObservers: [NSObjectProtocol] = []
    /// The app becoming active or resigning, watched for the app's whole life (not by a window's
    /// view), so the library refresh still runs when only the mini player strip shows.
    @ObservationIgnored private var appObservers: [NSObjectProtocol] = []
    /// Set when the app starts quitting: windows closing after that don't change the mode.
    @ObservationIgnored var isTerminating = false
    @ObservationIgnored private var willTerminateRan = false

    init(api: SpotifyAPI, catalog: (any CatalogAPI)? = nil, engine: any PlaybackEngine,
                 coordinator: PlaybackCoordinator, tokens: SpotifyTokenSwitch, secrets: SecretStore,
                 configured: Bool, preview: Bool,
                 artLoader: ArtDataLoader? = nil, requestGuard: RAIdioRequestGuard = RAIdioRequestGuard(),
                 libraryDisk: LibraryDiskStore? = nil,
                 artistAbout: ArtistAboutSource? = nil,
                 albumLabels: AlbumLabels? = nil,
                 labelSource: MusicBrainzLookup? = nil,
                 discovery: (LibraryStore) -> DiscoveryModel,
                 stations: (LibraryStore) -> StationBuilder,
                 raidio: (LibraryStore) -> RAIdioPanelModel) {
        self.api = api
        let catalog = catalog ?? api
        self.catalog = catalog
        self.queueDetails = QueueDetails(catalog: catalog)
        let quota = api.quota
        let library = LibraryStore(api: catalog, quotaBlockedUntil: { quota.blockedUntil(path: "/me/library") },
                                   disk: libraryDisk)
        self.libraryDisk = libraryDisk
        self.artistAbout = artistAbout
        self.albumLabels = albumLabels
        self.labelSource = labelSource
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
        self.isSignedIn = preview || (configured && secrets.has(.spotifyRefreshToken))
        self.isPreview = preview
        let cache = ArtCache()
        self.artCache = cache
        self.blurArt = BlurArtSource(cache: cache)
        self.artLoader = artLoader ?? ArtDataLoader { try await cache.data(for: $0) }
        wireStations(builder)
        // Now playing's full song (album ID included) and every play's expected song come from
        // what RIPdio already knows: the library, then the current item's loaded songs.
        let details = self.queueDetails
        coordinator.trackLookup = { [weak library, weak details, weak coordinator] uri in
            if let track = library?.tracks.first(where: { $0.uri == uri }) { return track }
            guard let item = coordinator?.queue.current else { return nil }
            return details?.track(for: uri, in: item)
        }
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
        // Plays on this Mac by controlling the Spotify app (no Web API requests); Spotify Connect
        // for other devices, and for everything if the user won't let RIPdio control Spotify.
        let local = AppleScriptEngine(runner: AppleEventSpotifyRunner(), localDeviceName: deviceName)
        let engine = SelectingEngine(local: local, connect: ConnectEngine(api: api, localDeviceName: deviceName))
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
                        libraryDisk: LibraryDiskStore(),
                        artistAbout: ArtistAboutSource(musicBrainz: listenBrainz.musicBrainz),
                        albumLabels: AlbumLabels(musicBrainz: listenBrainz.musicBrainz),
                        labelSource: listenBrainz.musicBrainz,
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

        model.localEngine = local
        // First launch (no Client ID), or setup left before sign-in finished: open the wizard.
        model.showOnboarding = auth == nil || keychain.get(.spotifyRefreshToken) == nil
        return model
    }

    // MARK: - Lifecycle

    /// Runs once, from the app delegate at launch (a launch may make no window) and from the
    /// windows' views.
    func start() {
        guard !started else { return }
        started = true
        observeAppActivation()
        observeSpotifyPermission()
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
        // A sign-in `/me` couldn't name before the last quit: name it first (library I3).
        if accountUnconfirmed {
            library.loadError = Self.unconfirmedAccountMessage
            coordinator.start()
            Task { await confirmAccountIfPending() }
            return
        }
        coordinator.start()
        Task { await loadProfile() }
    }

    /// Coming forward refreshes the library if it is stale.
    private func observeAppActivation() {
        let center = NotificationCenter.default
        appObservers = [
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.recheckLaunchIfPending()
                    // Still waiting on "RIPdio wants to control Spotify": ask now it can show.
                    if self.waitingForSpotifyPermission, let local = self.localEngine {
                        Task { await local.askForPermissionAgain() }
                    }
                    Task {
                        await self.confirmAccountIfPending()
                        await self.refreshLibraryIfStale()
                    }
                }
            },
            // A new block: set (or move up) the timer to its end.
            center.addObserver(forName: SpotifyQuota.blocksChanged, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.quotaWatcher?.arm() }
            },
        ]
        guard !isPreview else { return }
        let watcher = QuotaLiftWatcher(quota: api.quota) { [weak self] in self?.quotaLifted() }
        quotaWatcher = watcher
        watcher.arm()
    }

    /// The strip under the toolbar follows the engine's wait for the Automation permission.
    private func observeSpotifyPermission() {
        guard let local = localEngine else { return }
        Task {
            await local.setPermissionObserver { [weak self] waiting in
                Task { @MainActor in self?.waitingForSpotifyPermission = waiting }
            }
        }
    }

    /// The strip's button: brings RIPdio to the front (macOS shows the prompt only for the
    /// active app) and asks again. Activation asks too; the engine runs one ask at a time.
    func askSpotifyPermissionAgain() {
        NSApp.activate()
        guard let local = localEngine else { return }
        Task { await local.askForPermissionAgain() }
    }

    /// A Spotify daily-limit block just ended (F66): its messages go, and what waited on it is
    /// tried once: the library sync (an empty library reads whole now), the discovery sections
    /// that failed, and an artist page that couldn't load its albums.
    /// Only what actually waited is retried: the library when it is empty, incomplete or its
    /// load hit the limit; discovery when a section hit the limit.
    func quotaLifted() {
        let libraryWaited = library.loadError?.isQuotaMessage == true
            || (library.tracks.isEmpty && library.albums.isEmpty)
            || !library.tracksComplete || !library.albumsComplete
        let discoveryWaited = discovery.error?.isQuotaMessage == true
        if library.loadError?.isQuotaMessage == true { library.loadError = nil }
        if discoveryWaited { discovery.error = nil }
        if actionError?.isQuotaMessage == true { actionError = nil }
        quotaLifts += 1
        guard isSpotifyConfigured, isSignedIn else { return }
        Task {
            await confirmAccountIfPending()
            if libraryWaited { await refreshLibrary() }
            if discoveryWaited { discovery.retry() }
            // After the library: "New from your artists" reads its artists (F76).
            await discovery.newReleasesLimitLifted(prepare: { [weak self] in await self?.awaitLibrary() })
        }
    }

    /// Runs once per quit: from the big window's view and from the app delegate, since the window
    /// may be gone (a full-screen window closed with Cmd-W) while RIPdio keeps running.
    func willTerminate() {
        guard !willTerminateRan else { return }
        willTerminateRan = true
        isTerminating = true
        coordinator.flush()
        // Spotify runs hidden: a song RIPdio started mustn't keep playing after RIPdio is gone.
        // Waits at most a second.
        coordinator.pauseForQuit()
    }

    // MARK: - Mini player

    /// A `openWindow` from a view whose window is still there: the big window's, else the strip's.
    var openWindowAction: OpenWindowAction? {
        if mainWindow != nil, let mainOpenWindow { return mainOpenWindow }
        if miniWindow != nil || strayStrip != nil, let stripOpenWindow { return stripOpenWindow }
        // No window alive: the menu bar's action, which never belonged to a closed window.
        return commandsOpenWindow ?? mainOpenWindow ?? stripOpenWindow
    }

    /// The menu bar hands over its `openWindow` (`ShellCommands`).
    func registerCommandsOpenWindow(_ openWindow: OpenWindowAction) {
        commandsOpenWindow = openWindow
    }

    /// Brings the big window up from anywhere: leaves mini mode, shows it after Cmd-W hid it, or
    /// opens it when there is none.
    func showMainWindow() {
        if isMiniPlayer { exitMiniPlayer(); return }
        guard let mainWindow else { requestMainWindow(reason: "show"); return }
        if mainWindow.isMiniaturized { mainWindow.deminiaturize(nil) }
        mainWindow.alphaValue = 1
        mainWindow.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Cmd-W or the close button on the big window: it is hidden, not closed, so RIPdio keeps
    /// running, the music keeps playing and the Dock icon brings it back on the same page (F58).
    /// A full-screen window really closes (`MiniPlayerModeRules.closeMain`).
    func closeMainWindow() {
        guard let window = mainWindow else { return }
        switch MiniPlayerModeRules.closeMain(isFullScreen: window.styleMask.contains(.fullScreen)) {
        case .hide:
            miniLog.info("big window hidden (Cmd-W)")
            window.orderOut(nil)
        case .close:
            window.close()
        }
    }

    /// Points the close button at `closeMainWindow`. Applied again whenever the window shows, in
    /// case SwiftUI rebuilt its title bar.
    private func interceptCloseButton(_ window: NSWindow) {
        guard let button = window.standardWindowButton(.closeButton) else { return }
        button.target = closeTarget
        button.action = #selector(MainWindowCloseTarget.closeMainWindow(_:))
    }

    /// The big window's view appeared and hands over its `openWindow`.
    func mainViewAppeared(_ openWindow: OpenWindowAction) {
        mainOpenWindow = openWindow
        restoreMiniPlayerIfNeeded()
    }

    /// The strip's view appeared and hands over its `openWindow`. A strip that showed up outside
    /// mini mode with no big window opens the big window from here (the only living view).
    func stripViewAppeared(_ openWindow: OpenWindowAction) {
        stripOpenWindow = openWindow
        if strayStrip != nil, mainWindow == nil { requestMainWindow(reason: "stray strip") }
    }

    /// ⌥⌘M, Window ▸ Mini Player, the player bar's icon: hides the big window and shows the strip.
    /// Does nothing while the setup wizard is open (it lives in the big window).
    func enterMiniPlayer() {
        guard !showOnboarding else { return }
        miniLog.info("enter (mini: \(self.isMiniPlayer), main: \(self.mainWindow != nil))")
        guard !isMiniPlayer else { showMiniWindow(activating: true); return }
        isMiniPlayer = true
        // Transparent for as long as the mode is mini, so it can't flash if anything orders it in.
        mainWindow?.alphaValue = 0
        mainWindow?.orderOut(nil)
        showMiniWindow(activating: true)
    }

    /// "Back to full app", the strip's close button, ⌥⌘M again: the big window comes back where
    /// it was, on the page it was on, then the strip closes. The mode only changes once the big
    /// window is there (`MiniPlayerModeRules`), so the toggles can never fall out of step.
    func exitMiniPlayer() {
        guard isMiniPlayer else { return }
        let step = MiniPlayerModeRules.exit(hasMainWindow: mainWindow != nil, canOpenWindow: openWindowAction != nil)
        miniLog.info("exit: \(String(describing: step))")
        switch step {
        case .showMain:
            guard let mainWindow else { return }
            mainOpenRequestedAt = nil
            isMiniPlayer = false
            mainWindow.alphaValue = 1
            mainWindow.makeKeyAndOrderFront(nil)
            NSApp.activate()
            closeStrip()
        case .openMain:
            requestMainWindow(reason: "exit")
        case .stayMini:
            break
        }
    }

    /// Opens the big window; mini mode ends (and the strip closes) when it attaches. If it hasn't
    /// arrived in a moment, the request is dropped and logged, and the mode is unchanged, so the
    /// next press tries again.
    private func requestMainWindow(reason: String) {
        guard let open = openWindowAction else {
            miniLog.error("no living view can open the big window (\(reason, privacy: .public))")
            openMainFromWindowMenu()
            return
        }
        let at = Date()
        mainOpenRequestedAt = at
        open(id: "main")
        NSApp.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.mainOpenRequestedAt == at else { return }
            self.mainOpenRequestedAt = nil
            miniLog.error("big window did not arrive after openWindow (\(reason, privacy: .public))")
        }
    }

    /// Last resort with no living view: the Window menu's item for the big window, which SwiftUI
    /// adds for the "main" scene (the strip's is removed).
    private func openMainFromWindowMenu() {
        guard let item = NSApp.windowsMenu?.items.first(where: { $0.title == "RIPdio" && $0.action != nil }),
              let action = item.action else {
            miniLog.error("no Window menu item for the big window")
            return
        }
        mainOpenRequestedAt = Date()
        NSApp.sendAction(action, to: item.target, from: item)
    }

    private func closeStrip() {
        let strip = miniWindow
        miniWindow = nil
        strip?.orderOut(nil)
        strip?.close()
        let stray = strayStrip
        strayStrip = nil
        stray?.orderOut(nil)
        stray?.close()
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
    /// hidden again and the strip opens in its place; if it was opened to leave mini mode, mini
    /// mode ends here and the strip closes.
    func attachMainWindow(_ window: NSWindow) {
        mainWindow = window
        miniLog.info("main window attached (mini: \(self.isMiniPlayer), opening: \(self.mainOpenRequestedAt != nil))")
        mainObservers.forEach(NotificationCenter.default.removeObserver)
        // Becoming key, or becoming visible on screen (ordered in without becoming key).
        let names: [Notification.Name] = [NSWindow.didBecomeKeyNotification,
                                          NSWindow.didChangeOcclusionStateNotification]
        mainObservers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    if let window { self?.interceptCloseButton(window) }
                    self?.mainWindowShowed()
                }
            }
        }
        interceptCloseButton(window)
        mainObservers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                                    object: window, queue: .main) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window, self.mainWindow === window else { return }
                self.mainWindow = nil
                // Its view's openWindow goes with it (a full-screen window closed with Cmd-W).
                self.mainOpenWindow = nil
            }
        })
        if mainOpenRequestedAt != nil || strayStrip != nil {
            // Opened to leave mini mode (or to replace a stray strip): the mode changes now that
            // the window is here, before the launch restore below could hide it again.
            mainOpenRequestedAt = nil
            launchRestoreDone = true
            isMiniPlayer = false
            window.alphaValue = 1
            closeStrip()
            return
        }
        if isMiniPlayer { window.alphaValue = 0 }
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

    /// Runs once, when both the big window and its `openWindow` are known.
    func restoreMiniPlayerIfNeeded() {
        guard !launchRestoreDone, let window = mainWindow, mainOpenWindow != nil else { return }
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

    /// The strip's configurator reports its window. Returns false for a strip that isn't the mini
    /// player (macOS brought it back outside mini mode): it is closed, but only once the big window
    /// is there, so RIPdio never has no window.
    func attachMiniWindow(_ window: NSWindow) -> Bool {
        // macOS never brings the strip back by itself: the launch decides (big window first, then
        // the strip if the mode is mini), so it can't come back alone without the big window.
        window.isRestorable = false
        let step = MiniPlayerModeRules.stripAppeared(isMini: isMiniPlayer, hasMainWindow: mainWindow != nil)
        miniLog.info("strip attached: \(String(describing: step))")
        switch step {
        case .keep:
            miniWindow = window
            return true
        case .close:
            DispatchQueue.main.async { window.close() }
            return false
        case .openMainThenClose:
            // Its view hands over `openWindow` on appear (`stripViewAppeared`), which opens the big
            // window; the strip closes when that window attaches.
            strayStrip = window
            return false
        }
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
        let step = MiniPlayerModeRules.reopen(isMini: isMiniPlayer, hasMainWindow: mainWindow != nil,
                                              canOpenWindow: openWindowAction != nil)
        miniLog.info("reopen: \(String(describing: step))")
        switch step {
        case .showStrip: showMiniWindow(activating: true)
        case .showMain: showMainWindow()
        case .openMain: requestMainWindow(reason: "reopen")
        case .systemDefault: return true
        }
        return false
    }

    /// Quitting: in mini mode the hidden big window is put back in the window list (still
    /// transparent) so macOS remembers it as open and brings it back at the next launch.
    func prepareForQuit() {
        isTerminating = true
        guard MiniPlayerModeRules.keepForRestore(hasMainWindow: mainWindow != nil,
                                                 mainVisible: mainWindow?.isVisible ?? false),
              let mainWindow else { return }
        mainWindow.alphaValue = 0
        mainWindow.orderBack(nil)
    }

    /// A moment after launch: something must be on screen (`MiniPlayerModeRules.launchRepair`).
    func checkSomethingShows() {
        let mainShowing = mainWindow.map { ($0.isVisible && $0.alphaValue > 0) || $0.isMiniaturized } ?? false
        let stripShowing = miniWindow.map { $0.isVisible || $0.isMiniaturized } ?? false
        let repair = MiniPlayerModeRules.launchRepair(isMini: isMiniPlayer, mainShowing: mainShowing,
                                                      stripShowing: stripShowing, hasMainWindow: mainWindow != nil,
                                                      canOpenWindow: openWindowAction != nil)
        launchRepairPending = false
        guard repair != .none else { return }
        miniLog.error("nothing on screen after launch: \(String(describing: repair))")
        switch repair {
        case .none: break
        case .showStrip: showMiniWindow(activating: false)
        case .showMain:
            guard let mainWindow else { return }
            isMiniPlayer = false
            mainWindow.alphaValue = 1
            mainWindow.makeKeyAndOrderFront(nil)
            NSApp.activate()
        case .openMain:
            // Look again once RIPdio is active, in case the window still didn't come (F45).
            launchRepairPending = true
            requestMainWindow(reason: "launch")
        case .menuFallback:
            // A background launch makes no window until RIPdio is active (F45): activate, and look
            // again once it is.
            launchRepairPending = true
            NSApp.activate()
            openMainFromWindowMenu()
        }
    }

    /// RIPdio became active: if the launch check is still waiting for a window, run it again.
    func recheckLaunchIfPending() {
        guard launchRepairPending else { return }
        checkSomethingShows()
    }

    // MARK: - Navigation

    func navigate(_ r: Route) {
        showNowPlaying = false
        searchDropdown.close()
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
        // From the menu bar with the big window hidden (Cmd-W): bring it back showing now playing.
        if mainWindow?.isVisible != true { showMainWindow(); showNowPlaying = true; return }
        showNowPlaying.toggle()
    }

    /// Cmd-F. Does nothing while the setup wizard covers the window.
    func focusSearch() {
        guard !showOnboarding else { return }
        showMainWindow()
        searchFocusRequest += 1
    }
    func dismissSearch() {
        searchDropdown.close()
        searchDismissRequest += 1
    }

    /// Whether the search dropdown is on screen.
    var isSearchDropdownShown: Bool {
        searchDropdown.isShown(text: searchText, nowPlaying: showNowPlaying)
    }

    /// Watches clicks in the big window: one outside the search field and its dropdown closes the
    /// dropdown and hands focus back to playback (Space plays again). The click itself still goes
    /// where it was aimed.
    func installSearchClickMonitor() {
        guard searchClickMonitor == nil else { return }
        searchClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let windowNumber = event.windowNumber
            let location = event.locationInWindow
            MainActor.assumeIsolated { self?.searchMouseDown(windowNumber: windowNumber, at: location) }
            return event
        }
    }

    private func searchMouseDown(windowNumber: Int, at location: NSPoint) {
        guard searchDropdown.focused, let window = mainWindow, window.windowNumber == windowNumber,
              let content = window.contentView else { return }
        var p = content.convert(location, from: nil)
        if !content.isFlipped { p.y = content.bounds.height - p.y }
        if searchFieldFrame.contains(p) { return }
        if isSearchDropdownShown, searchDropdownFrame.contains(p) { return }
        dismissSearch()
    }

    func submitSearch() {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        navigate(.search(q))
    }

    /// Return in the toolbar search field: opens the results page for whatever the field holds,
    /// edited or not, and hands the keys back to playback. False when the field isn't focused or is
    /// empty (the key goes on as usual). Called from the key monitor, so it doesn't depend on
    /// SwiftUI's submit, which a query left from before didn't reach (owner polish).
    func submitSearchFromReturn(editor: NSTextView) -> Bool {
        guard let q = searchDropdown.returnQuery(text: searchText,
                                                 editorInSearchField: isInSearchField(editor)) else { return false }
        navigate(.search(q))
        dismissSearch()
        return true
    }

    /// Whether this field editor is editing the toolbar search field: the text field it edits sits
    /// inside the search field's frame (window top-left coordinates, as `searchMouseDown` uses).
    /// Nil when that can't be told (no frame recorded yet, or no field behind the editor).
    private func isInSearchField(_ editor: NSTextView) -> Bool? {
        guard searchFieldFrame != .zero, let field = editor.delegate as? NSView,
              let window = mainWindow, field.window === window, let content = window.contentView else { return nil }
        var r = content.convert(field.bounds, from: field)
        if !content.isFlipped { r.origin.y = content.bounds.height - r.maxY }
        return searchFieldFrame.contains(CGPoint(x: r.midX, y: r.midY))
    }

    // MARK: - Player bar support

    /// From the player bar's slider: the coordinator shows it at once and sends it to Spotify.
    func setVolume(_ value: Double) {
        guard isSpotifyConfigured || isPreview else { return }
        coordinator.setVolume(Int((value * 100).rounded()))
    }

    /// True once the user has said no to RIPdio controlling the Spotify app this session, so
    /// playback goes over Spotify's web connection (Settings explains how to allow it).
    func playsOverWebConnection() async -> Bool {
        guard let selecting = engine as? SelectingEngine else { return false }
        return await selecting.kind() == .connect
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
        // A song read from the Spotify app over AppleScript has no album ID: key on the cover.
        let key = Self.blurKey(album)
        guard blurKey != key else { return }
        blurKey = key
        let coverURL = album.images.first.flatMap { URL(string: $0.url) }
        let cache = artCache
        // A track's album has no UPC; the full album does, and the UPC lookup matches best.
        // Without an album ID there is nothing to look up (and no request is sent).
        let upc = await albumUPC(album.id)
        guard blurKey == key else { return }
        let source = await blurArt.blurSource(upc: upc,
                                              artist: track.artists.first?.name ?? "",
                                              album: album.name) {
            guard let coverURL, let data = try? await cache.data(for: coverURL),
                  let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(src, 0, nil)
        }
        if blurKey == key { blurSource = source }
    }

    /// The album's UPC: from disk, else one `/albums/{id}` request whose answer is kept (a UPC or
    /// "none"). A failed request is not kept, so a 429 never marks an album as having no UPC.
    private func albumUPC(_ albumID: String) async -> String? {
        guard !albumID.isEmpty else { return nil }
        if let known = upcCache.upc(albumID: albumID) { return known }
        guard let album = try? await api.album(id: albumID) else { return nil }
        upcCache.store(album.upc, albumID: albumID)
        return album.upc
    }

    /// The album ID, or the cover URL (then the album name) when there is no ID.
    static func blurKey(_ album: AlbumRef) -> String {
        if !album.id.isEmpty { return album.id }
        return album.images.first?.url ?? album.name
    }
}

/// The big window's close button target: hides the window instead of closing it (F58).
@MainActor
final class MainWindowCloseTarget: NSObject {
    private weak var model: AppModel?

    init(model: AppModel) {
        self.model = model
    }

    @objc func closeMainWindow(_ sender: Any?) {
        model?.closeMainWindow()
    }
}
