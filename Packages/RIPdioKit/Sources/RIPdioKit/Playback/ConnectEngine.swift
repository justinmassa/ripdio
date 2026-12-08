import Foundation

/// The player calls ConnectEngine uses. `SpotifyAPI` conforms; tests use a fake.
public protocol SpotifyPlayerAPI: Sendable {
    func devices() async throws -> [Device]
    func playbackState() async throws -> PlaybackState?
    func transfer(to deviceID: String, play: Bool) async throws
    func play(deviceID: String?, contextURI: String?, offsetURI: String?,
              uris: [String]?, positionMs: Int?) async throws
    func pause(deviceID: String?) async throws
    func resume(deviceID: String?) async throws
    func seek(ms: Int, deviceID: String?) async throws
    func volume(percent: Int, deviceID: String?) async throws
    func next() async throws
    func previous() async throws
    func setShuffle(_ on: Bool) async throws
}

extension SpotifyAPI: SpotifyPlayerAPI {}

/// Remote-controls the official Spotify Mac app (kept hidden) over Spotify Connect.
public actor ConnectEngine: PlaybackEngine {
    private static let waitSeconds = 10

    private let api: any SpotifyPlayerAPI
    private let launcher: any SpotifyAppLaunching
    private let localDeviceName: String
    private let sleep: @Sendable (Duration) async -> Void
    private var deviceID: String?

    public init(api: any SpotifyPlayerAPI,
                launcher: any SpotifyAppLaunching = SpotifyAppLauncher(),
                localDeviceName: String = Host.current().localizedName ?? "",
                sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.api = api
        self.launcher = launcher
        self.localDeviceName = localDeviceName
        self.sleep = sleep
    }

    public func prepare() async throws -> Device {
        deviceID = nil
        var current = try await api.devices()
        if let d = byName(current) { return remember(d) }
        guard launcher.isInstalled() else { throw PlaybackEngineError.spotifyNotInstalled }
        try await launcher.launchHidden()
        for _ in 0..<Self.waitSeconds {
            await sleep(.seconds(1))
            current = try await api.devices()
            if let d = byName(current) { return remember(d) }
        }
        // No name match after the full wait: settle for another desktop Computer, never the Web Player.
        if let d = current.first(where: {
            $0.id != nil && $0.type.caseInsensitiveCompare("Computer") == .orderedSame
                && !$0.name.localizedCaseInsensitiveContains("Web Player")
        }) { return remember(d) }
        throw PlaybackEngineError.deviceNotFound(waitedSeconds: Self.waitSeconds)
    }

    public func play(trackURIs: [String], startMs: Int) async throws {
        try await withDeviceRetry { id in
            try await api.play(deviceID: id, contextURI: nil, offsetURI: nil,
                               uris: trackURIs, positionMs: startMs)
        }
    }

    /// Transport targets this Mac's device, like `play`. After Spotify goes idle or quits the
    /// stored ID answers 404, so these re-prepare (relaunching Spotify hidden) and retry once.
    public func pause() async throws { try await withDeviceRetry { id in try await api.pause(deviceID: id) } }
    public func resume() async throws { try await withDeviceRetry { id in try await api.resume(deviceID: id) } }
    public func seek(ms: Int) async throws { try await withDeviceRetry { id in try await api.seek(ms: ms, deviceID: id) } }
    public func setVolume(_ percent: Int) async throws {
        try await withDeviceRetry { id in try await api.volume(percent: percent, deviceID: id) }
    }

    public func preparedDeviceID() async -> String? { deviceID }

    /// No device ID: Spotify applies these to the active device (the remote bar's phone or speaker).
    public func sendToActiveDevice(_ command: ActiveDeviceCommand) async throws {
        switch command {
        case .pause: try await api.pause(deviceID: nil)
        case .resume: try await api.resume(deviceID: nil)
        case .seek(let ms): try await api.seek(ms: ms, deviceID: nil)
        case .next: try await api.next()
        case .previous: try await api.previous()
        }
    }

    /// Plays the playlist on this Mac. With shuffle, turns Spotify's shuffle on and skips once,
    /// so the first song is a random one rather than the playlist's first.
    public func playContext(_ uri: String, shuffle: Bool) async throws {
        try await withDeviceRetry { id in
            try await api.play(deviceID: id, contextURI: uri, offsetURI: nil, uris: nil, positionMs: nil)
        }
        try await api.setShuffle(shuffle)
        if shuffle { try await api.next() }
    }
    public func state() async throws -> PlaybackState? { try await api.playbackState() }

    /// Starts songs (or a playlist) on the Spotify app already running on this Mac, for the
    /// AppleScript engine: Spotify's `play track` brings its window to the front, a Web API play
    /// doesn't. One request a play, plus one device lookup when the ID is unknown or stale.
    /// Never launches Spotify and never waits for a device: no match for this Mac in one lookup
    /// is `deviceNotFound`, and the caller plays over AppleScript instead.
    public func playHere(uris: [String]?, contextURI: String?, startMs: Int?) async throws {
        let send: (String) async throws -> Void = { id in
            try await self.api.play(deviceID: id, contextURI: contextURI, offsetURI: nil, uris: uris, positionMs: startMs)
        }
        let id = try await lookUpHere()
        do {
            try await send(id)
        } catch let e as SpotifyError where e == .noActiveDevice || e == .notFound {
            deviceID = nil
            try await send(try await lookUpHere())
        }
    }

    private func lookUpHere() async throws -> String {
        if let deviceID { return deviceID }
        let current = try await api.devices()
        let computers = current.filter {
            $0.id != nil && $0.type.caseInsensitiveCompare("Computer") == .orderedSame
                && !$0.name.localizedCaseInsensitiveContains("Web Player")
        }
        // By name; else the only desktop computer Spotify knows, which is this Mac's running app.
        guard let d = byName(current) ?? (computers.count == 1 ? computers.first : nil), let id = d.id else {
            throw PlaybackEngineError.deviceNotFound(waitedSeconds: 0)
        }
        deviceID = id
        return id
    }
    public func remoteState() async throws -> PlaybackState? { try await api.playbackState() }
    public func nextTrack() async throws { try await api.next() }
    public func previousTrack() async throws { try await api.previous() }

    /// By the prepared ID; before the first prepare, or with no ID, by the computer's name.
    public func isLocalDevice(_ device: Device) async -> Bool {
        if let deviceID, let id = device.id { return id == deviceID }
        return !localDeviceName.isEmpty && device.name == localDeviceName
    }
    public func devices() async throws -> [Device] { try await api.devices() }

    public func transferHere() async throws {
        try await withDeviceRetry { id in try await api.transfer(to: id, play: true) }
    }

    // MARK: - Private

    private func remember(_ d: Device) -> Device { deviceID = d.id; return d }

    private func byName(_ devices: [Device]) -> Device? {
        guard !localDeviceName.isEmpty else { return nil }
        return devices.first { $0.id != nil && $0.name == localDeviceName }
    }

    /// Runs `body` against the local device ID; on `noActiveDevice` or `notFound` (stale device ID), re-prepares once and retries.
    private func withDeviceRetry(_ body: (String) async throws -> Void) async throws {
        let id = try await currentDeviceID()
        do {
            try await body(id)
        } catch let e as SpotifyError where e == .noActiveDevice || e == .notFound {
            deviceID = nil
            try await body(try await currentDeviceID())
        }
    }

    private func currentDeviceID() async throws -> String {
        if let deviceID { return deviceID }
        let d = try await prepare()
        // findLocal only returns devices with an ID.
        return d.id ?? ""
    }
}
