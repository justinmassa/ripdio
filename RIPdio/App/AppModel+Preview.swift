#if DEBUG
import Foundation
import RIPdioKit

// MARK: - Preview (DEBUG only): a fake engine and sample queue for screenshots without Spotify.

/// Stands in for Spotify sign-in until onboarding stores a Client ID.
private struct UnconfiguredTokens: SpotifyTokenProviding {
    func accessToken() async throws -> String { throw SpotifyError.unauthorized }
    func invalidateAccessToken() async {}
}


extension AppModel {
    /// The mesh behind the player bar. `-RIPdioPreviewArt light|dark` swaps in a near-white or a
    /// near-black cover's colors, to check the overlay's darkening.
    static var previewColors: [KitColor] {
        let i = CommandLine.arguments.firstIndex(of: "-RIPdioPreviewArt")
        let kind = i.flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }
        switch kind {
        case "light": return [KitColor(hex: "#f4f1ea"), KitColor(hex: "#e6e9ee"), KitColor(hex: "#fafafa")]
        case "dark": return [KitColor(hex: "#1c1c1e"), KitColor(hex: "#2a2622"), KitColor(hex: "#14181c")]
        default: return [KitColor(hex: "#8c5a3c"), KitColor(hex: "#3f5f78"), KitColor(hex: "#b89466")]
        }
    }

    static func preview() -> AppModel {
        let remote = CommandLine.arguments.contains("-RIPdioPreviewRemote")
        let localName = "RIPdio Preview Mac"
        let engine = PreviewEngine(deviceName: remote ? "Living Room Speaker" : localName)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RIPdioPreview-\(UUID().uuidString)", isDirectory: true)
        let coordinator = PlaybackCoordinator(engine: engine,
                                              queueStore: QueueStore(directory: dir),
                                              playLog: PlayLog(directory: dir),
                                              localDeviceName: localName)
        let requestGuard = RAIdioRequestGuard()
        let model = AppModel(api: SpotifyAPI(tokens: UnconfiguredTokens()), catalog: PreviewCatalog(), engine: engine,
                             coordinator: coordinator, tokens: SpotifyTokenSwitch(nil),
                             secrets: SecretStore(keychain: nil), configured: true, preview: true,
                             artLoader: PreviewCatalog.artLoader, requestGuard: requestGuard,
                             discovery: { _ in PreviewDiscovery.model(directory: dir, requestGuard: requestGuard) },
                             stations: { _ in PreviewStations.builder() },
                             raidio: { _ in PreviewRAIdio.panel(requestGuard: requestGuard) })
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
    private var volume = 70

    init(deviceName: String) { self.deviceName = deviceName }

    func prepare() async throws -> Device { try Self.decode(Self.deviceJSON(deviceName, volume: volume)) }
    func play(trackURIs: [String], startMs: Int) async throws {
        uri = trackURIs.first; self.startMs = startMs; startedAt = Date(); playing = true
    }
    func pause() async throws { startMs = elapsed(); playing = false }
    func resume() async throws { startedAt = Date(); playing = true }
    func seek(ms: Int) async throws { startMs = ms; startedAt = Date() }
    func setVolume(_ percent: Int) async throws { volume = percent }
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
        {"device": \(Self.deviceJSON(deviceName, volume: volume)), "is_playing": \(uri == nil ? true : playing),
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

    private static func deviceJSON(_ name: String, volume: Int) -> String {
        #"{"id": "preview-device", "name": "\#(name)", "type": "Computer", "is_active": true, "volume_percent": \#(volume)}"#
    }

    private static func decode<T: Decodable>(_ json: String) throws -> T {
        try SpotifyAPI.decoder.decode(T.self, from: Data(json.utf8))
    }
}
#endif
