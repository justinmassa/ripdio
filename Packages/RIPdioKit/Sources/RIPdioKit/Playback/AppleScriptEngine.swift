import Foundation

/// Controls the Spotify Mac app directly with AppleScript: no Web API request for local
/// playback. Never launches Spotify except to play (`prepare`, `play`, `playContext`), and then
/// hidden; every other call sends nothing while Spotify isn't running.
public actor AppleScriptEngine: PlaybackEngine {
    public static let localDeviceID = "ripdio-local-applescript"
    private static let launchWaitSeconds = 10
    private static let pollInterval: Duration = .milliseconds(250)
    /// Reads per confirmation: 3 s at a quarter second each.
    private static let confirmReads = 12

    private let runner: any SpotifyScripting
    private let launcher: any SpotifyAppLaunching
    private let localDeviceName: String
    private let sleep: @Sendable (Duration) async -> Void
    private var permissionGranted = false
    /// The question in flight, shared so two first calls ask macOS once.
    private var permissionQuestion: Task<AutomationPermission, Never>?

    public init(runner: any SpotifyScripting, launcher: any SpotifyAppLaunching = SpotifyAppLauncher(),
                localDeviceName: String,
                sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.runner = runner
        self.launcher = launcher
        self.localDeviceName = localDeviceName
        self.sleep = sleep
    }

    private var localDevice: Device {
        Device(id: Self.localDeviceID, name: localDeviceName, type: "Computer", isActive: true, volumePercent: nil)
    }

    // MARK: - PlaybackEngine

    public func prepare() async throws -> Device {
        try await launchIfNeeded()
        try await ensurePermission()
        return localDevice
    }

    /// Sends `play track`, then reads state every 0.25 s until Spotify reports that song (at
    /// most 3 s); sends it once more if it never shows, then gives up with `notFound` (the
    /// coordinator skips the song). A start position is applied once the song has landed.
    public func play(trackURIs: [String], startMs: Int) async throws {
        guard let uri = trackURIs.first else { return }
        try await launchIfNeeded()
        try await ensurePermission()
        var landed = false
        for attempt in 0..<2 where !landed {
            do {
                _ = try await script(SpotifyScript.playTrack(uri))
            } catch let e as SpotifyScriptError where e != .notPermitted && attempt == 0 {
                // Spotify may still be starting up; the confirmation wait and the resend cover it.
            }
            landed = try await confirm(uri)
        }
        guard landed else { throw SpotifyError.notFound }
        if startMs > 0 { _ = try await script(SpotifyScript.seek(seconds: Double(startMs) / 1000)) }
    }

    public func pause() async throws {
        guard runner.isRunning() else { return }
        try await ensurePermission()
        do { _ = try await script(SpotifyScript.pause) } catch SpotifyScriptError.notRunning {}
    }

    /// `noActiveDevice` when there's nothing to resume (Spotify closed, or stopped with no
    /// song), so the coordinator plays the song again instead.
    public func resume() async throws {
        guard runner.isRunning() else { throw SpotifyError.noActiveDevice }
        guard try await state()?.item != nil else { throw SpotifyError.noActiveDevice }
        _ = try await script(SpotifyScript.play)
    }

    public func seek(ms: Int) async throws {
        try await command(SpotifyScript.seek(seconds: Double(ms) / 1000))
    }

    public func setVolume(_ percent: Int) async throws {
        guard runner.isRunning() else { return }
        try await ensurePermission()
        _ = try await script(SpotifyScript.volume(percent))
    }

    /// Nil when Spotify isn't running; nothing is sent then.
    public func state() async throws -> PlaybackState? {
        guard runner.isRunning() else { return nil }
        try await ensurePermission()
        let output: String
        do { output = try await script(SpotifyScript.state) } catch SpotifyScriptError.notRunning { return nil }
        return SpotifyScript.parseState(output, device: localDevice)
    }

    /// AppleScript sees only this Mac.
    public func devices() async throws -> [Device] { runner.isRunning() ? [localDevice] : [] }
    public func transferHere() async throws {}
    public func preparedDeviceID() async -> String? { Self.localDeviceID }
    public func stateIsLocal() async -> Bool { true }

    public func isLocalDevice(_ device: Device) async -> Bool {
        device.id == Self.localDeviceID || (!localDeviceName.isEmpty && device.name == localDeviceName)
    }

    public func sendToActiveDevice(_ command: ActiveDeviceCommand) async throws {
        switch command {
        case .pause: try await pause()
        case .resume: try await resume()
        case .seek(let ms): try await seek(ms: ms)
        case .next: try await nextTrack()
        case .previous: try await previousTrack()
        }
    }

    /// Plays the playlist or album as a whole. With shuffle, turns Spotify's shuffle on and
    /// skips once, so the first song is a random one.
    public func playContext(_ uri: String, shuffle: Bool) async throws {
        try await launchIfNeeded()
        try await ensurePermission()
        _ = try await script(SpotifyScript.playTrack(uri))
        _ = try await script(SpotifyScript.shuffle(shuffle))
        if shuffle { _ = try await script(SpotifyScript.next) }
    }

    public func nextTrack() async throws { try await command(SpotifyScript.next) }
    public func previousTrack() async throws { try await command(SpotifyScript.previous) }

    // MARK: - Private

    /// A transport command that needs a running Spotify.
    private func command(_ source: String) async throws {
        guard runner.isRunning() else { throw SpotifyError.noActiveDevice }
        try await ensurePermission()
        _ = try await script(source)
    }

    private func script(_ source: String) async throws -> String {
        do {
            return try await runner.run(source)
        } catch SpotifyScriptError.notPermitted {
            // Turned off in System Settings since it was granted.
            permissionGranted = false
            throw SpotifyScriptError.notPermitted
        }
    }

    private func launchIfNeeded() async throws {
        if runner.isRunning() { return }
        guard launcher.isInstalled() else { throw PlaybackEngineError.spotifyNotInstalled }
        try await launcher.launchHidden()
        let checks = Self.launchWaitSeconds * 4
        for _ in 0..<checks {
            if runner.isRunning() { return }
            await sleep(Self.pollInterval)
        }
        throw PlaybackEngineError.deviceNotFound(waitedSeconds: Self.launchWaitSeconds)
    }

    /// Asks once, at first use and only once Spotify is running (macOS can't ask about an app
    /// that isn't open). Outside any script, so the prompt isn't cut off by the 2 s timeout.
    private func ensurePermission() async throws {
        if permissionGranted { return }
        let question: Task<AutomationPermission, Never>
        if let permissionQuestion {
            question = permissionQuestion
        } else {
            let runner = self.runner
            question = Task { await runner.permission(askIfNeeded: true) }
            permissionQuestion = question
        }
        let answer = await question.value
        permissionQuestion = nil
        switch answer {
        case .granted: permissionGranted = true
        case .denied: throw SpotifyScriptError.notPermitted
        // Prompt dismissed without an answer: ask again next time, don't fall back for good.
        case .notDetermined: throw SpotifyScriptError.failed(code: -1744)
        }
    }

    /// True once Spotify reports `uri` as the current song; at most 3 s of quarter-second reads.
    private func confirm(_ uri: String) async throws -> Bool {
        for _ in 0..<Self.confirmReads {
            await sleep(Self.pollInterval)
            do {
                if try await state()?.item?.uri == uri { return true }
            } catch SpotifyScriptError.notPermitted {
                throw SpotifyScriptError.notPermitted
            } catch {
                continue
            }
        }
        return false
    }
}
