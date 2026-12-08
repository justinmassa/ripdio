import Foundation
import os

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
    /// Spotify's duration unit, settled once for the session: on the first read of a song whose
    /// catalog length the coordinator supplied, by which unit fits it; failing that, as ms once a
    /// value only milliseconds can explain (> 36,000) shows up. Until settled, a value is read as
    /// seconds unless it is over 36,000 (a 20 s song's 20000 would otherwise read as 5.5 hours).
    private enum DurationUnit { case seconds, milliseconds }
    private var durationUnit: DurationUnit?
    /// The song last sent and its catalog length, for settling `durationUnit`.
    private var expected: (uri: String, track: ExpectedTrack)?
    private static let log = Logger(subsystem: "app.ripdio", category: "applescript")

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

    public func play(trackURIs: [String], startMs: Int) async throws {
        try await play(trackURIs: trackURIs, startMs: startMs, expecting: nil)
    }

    /// Sends `play track`, then reads state every 0.25 s until Spotify reports that song (at
    /// most 3 s); sends it once more if it never shows. Still not there: a song with the
    /// expected name and artist counts (Spotify played a region-relinked copy under another
    /// ID). Otherwise it depends on where Spotify is: moved on to another song is `notFound`
    /// (the song can't play; the coordinator skips it); still stopped or still on the song it
    /// had is `spotifyNotReady` (nothing skips); `deviceNotFound` when Spotify never took either
    /// send. While an ad plays nothing is sent (`adPlaying`). A start position is applied once
    /// the song has landed.
    public func play(trackURIs: [String], startMs: Int, expecting: ExpectedTrack?) async throws {
        guard let uri = trackURIs.first else { return }
        let wasRunning = runner.isRunning()
        try await launchIfNeeded()
        try await ensurePermission()
        // What Spotify shows before the send, to tell "didn't move" from "moved elsewhere". A
        // just-launched Spotify has nothing yet. One local read, no request.
        let before = wasRunning ? (try? await state())?.item?.uri : nil
        if PlaybackEngineError.isAd(before) { throw PlaybackEngineError.adPlaying }
        if let expecting, expecting.durationMs != nil { expected = (uri, expecting) } else { expected = nil }
        keepSpotifyBack()
        var landed = false
        var accepted = false
        for _ in 0..<2 where !landed {
            do {
                _ = try await script(SpotifyScript.playTrack(uri))
                accepted = true
            } catch let e as SpotifyScriptError where e != .notPermitted {
                // Spotify still starting up, or a slow answer: the wait and the resend cover it.
            }
            landed = try await confirm(uri)
            Self.log.notice("play track \(uri, privacy: .public): landed=\(landed)")
        }
        if !landed {
            let playing = (try? await state())?.item
            if let expecting, let playing, expecting.matches(playing) {
                Self.log.info("Accepted relinked song: sent \(uri, privacy: .public), playing \(playing.uri, privacy: .public)")
                landed = true
            } else if !accepted {
                throw PlaybackEngineError.deviceNotFound(waitedSeconds: Self.launchWaitSeconds)
            } else if PlaybackEngineError.isAd(playing?.uri) {
                throw PlaybackEngineError.adPlaying
            } else if playing == nil || playing?.uri == before {
                Self.log.notice("play track \(uri, privacy: .public): Spotify didn't move; not ready")
                throw PlaybackEngineError.spotifyNotReady
            } else {
                throw SpotifyError.notFound
            }
        }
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
        do { _ = try await script(SpotifyScript.play) } catch SpotifyScriptError.notRunning {
            throw SpotifyError.noActiveDevice
        }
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
        let parsed = SpotifyScript.parseState(output, device: localDevice, durationsInMs: durationUnit == .milliseconds)
        guard durationUnit == nil, let raw = SpotifyScript.rawDuration(output), raw > 0 else { return parsed }
        if let expected, let ms = expected.track.durationMs, ms > 0, let item = parsed?.item,
           item.uri == expected.uri || expected.track.matches(item) {
            // Within 10% of the catalog length in one unit settles it.
            let asMs = abs(raw - Double(ms)), asSeconds = abs(raw * 1000 - Double(ms))
            if min(asMs, asSeconds) <= Double(ms) * 0.1 {
                durationUnit = asMs <= asSeconds ? .milliseconds : .seconds
            }
        }
        if durationUnit == nil, raw > 36_000 { durationUnit = .milliseconds }
        return durationUnit == nil ? parsed
            : SpotifyScript.parseState(output, device: localDevice, durationsInMs: durationUnit == .milliseconds)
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
        keepSpotifyBack()
        _ = try await script(SpotifyScript.playContext(uri))
        _ = try await script(SpotifyScript.shuffle(shuffle))
        if shuffle { _ = try await script(SpotifyScript.next) }
    }

    public func nextTrack() async throws { try await command(SpotifyScript.next) }

    /// Before a song started some other way (a Web API play, which leaves Spotify's repeat as
    /// it is): turns Spotify's repeat off, best effort. One Apple Event, no Web API request.
    func turnRepeatOff() async {
        do { _ = try await script(SpotifyScript.repeatOff) } catch {
            Self.log.notice("Couldn't turn Spotify's repeat off: \(String(describing: error), privacy: .public)")
        }
    }

    /// A song started some other way (a Web API play): remember it for settling the duration unit.
    func expect(_ uri: String, _ expecting: ExpectedTrack?) {
        if let expecting, expecting.durationMs != nil { expected = (uri, expecting) } else { expected = nil }
    }

    /// After a playlist started some other way: Spotify's shuffle, and with it one skip so the
    /// first song is a random one.
    func applyShuffle(_ shuffle: Bool) async throws {
        _ = try await script(SpotifyScript.shuffle(shuffle))
        if shuffle { _ = try await script(SpotifyScript.next) }
    }
    public func previousTrack() async throws { try await command(SpotifyScript.previous) }

    // MARK: - Private

    /// `play track` raises Spotify's window. Unless the person is in Spotify already, put it
    /// back for the next few seconds (the send, a resend, and Spotify's late raise).
    private func keepSpotifyBack() {
        guard !launcher.spotifyIsFrontmost() else { return }
        launcher.keepInBackground(seconds: 8)
    }

    /// A transport command that needs a running Spotify; a quit Spotify is `noActiveDevice`.
    private func command(_ source: String) async throws {
        guard runner.isRunning() else { throw SpotifyError.noActiveDevice }
        try await ensurePermission()
        do { _ = try await script(source) } catch SpotifyScriptError.notRunning {
            throw SpotifyError.noActiveDevice
        }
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
        // The process appears before it answers Apple Events: wait for both, 10 s in all.
        for _ in 0..<(Self.launchWaitSeconds * 4) {
            if runner.isRunning(), await answers() { return }
            await sleep(Self.pollInterval)
        }
        throw PlaybackEngineError.deviceNotFound(waitedSeconds: Self.launchWaitSeconds)
    }

    /// A just-launched Spotify is ready once a state read succeeds. Before the user has
    /// answered the permission prompt a script would raise it under a 2 s timeout, so then
    /// readiness is asked of macOS without prompting.
    private func answers() async -> Bool {
        switch await runner.permission(askIfNeeded: false) {
        case .granted: return (try? await runner.run(SpotifyScript.state)) != nil
        case .denied: return true  // Nothing will be sent; the caller falls back to Connect.
        case .notDetermined: return await runner.acceptsEvents()
        }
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
