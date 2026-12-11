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
    /// macOS said "not determined" and nothing has answered since: the strip asks the person to
    /// allow it. Reported through `permissionObserver` on every change.
    private var permissionWaiting = false {
        didSet { if permissionWaiting != oldValue { permissionObserver?(permissionWaiting) } }
    }
    private var permissionObserver: (@Sendable (Bool) -> Void)?
    /// The one ask with a prompt in flight. Its answer is recorded whenever it lands, even long
    /// after its waiters gave up; callers that wait share its deadline.
    private struct PendingAsk {
        let id: Int
        var waiters: [CheckedContinuation<AutomationPermission?, Never>] = []
    }
    private var ask: PendingAsk?
    private var asksStarted = 0
    /// The last ask went unanswered for `permissionTimeout`: plays don't ask again (each would
    /// wait the full timeout); RIPdio coming forward or the strip's button does (`askForPermissionAgain`).
    private var askStalled = false
    private let permissionTimeout: Duration
    private let permissionWait: @Sendable (Duration) async -> Void
    /// The checks without a prompt (and `acceptsEvents`), each raced against `silentTimeout`:
    /// macOS's permission service can hang even these for RIPdio (seen live). One at a time;
    /// while one is stuck past its timeout no other is started and callers get "unknown" at once.
    private let silentCheck: TimedCall<AutomationPermission>
    private let acceptsCheck: TimedCall<Bool>
    private var silentLateHooked = false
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
                sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                permissionTimeout: Duration = .seconds(30),
                silentTimeout: Duration = .seconds(2),
                permissionWait: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.runner = runner
        self.launcher = launcher
        self.localDeviceName = localDeviceName
        self.sleep = sleep
        self.permissionTimeout = permissionTimeout
        self.permissionWait = permissionWait
        self.silentCheck = TimedCall(name: "permission check", timeout: silentTimeout, wait: permissionWait)
        self.acceptsCheck = TimedCall(name: "accepts-events check", timeout: silentTimeout, wait: permissionWait)
    }

    /// The check without a prompt; nil when macOS didn't answer within `silentTimeout` (or an
    /// earlier check is still stuck).
    private func checkSilently() async -> AutomationPermission? {
        if !silentLateHooked {
            silentLateHooked = true
            await silentCheck.onLateAnswer { [weak self] answer in await self?.silentAnsweredLate(answer) }
        }
        let runner = self.runner
        return await silentCheck.run { await runner.permission(askIfNeeded: false) }
    }

    /// A stuck check finally answered: it still counts (a grant switches back to the app).
    private func silentAnsweredLate(_ answer: AutomationPermission) {
        Self.log.notice("permission check answered late: \(String(describing: answer), privacy: .public)")
        record(answer, running: runner.isRunning())
    }

    /// Told `true` when RIPdio is waiting for the person to allow it to control Spotify, `false`
    /// once macOS answers (either way). Called on the engine's actor; hop to the main actor.
    public func setPermissionObserver(_ observer: @escaping @Sendable (Bool) -> Void) {
        permissionObserver = observer
        observer(permissionWaiting)
    }

    /// Whether RIPdio is waiting on the Automation permission (`setPermissionObserver`).
    public func isWaitingForPermission() -> Bool { permissionWaiting }

    /// RIPdio came forward, or the strip's button: if a use found the permission not yet
    /// answered, check again without a prompt, and ask (with the prompt) when RIPdio is the
    /// active app and no ask is in flight. Never waits for the answer.
    public func askForPermissionAgain() async {
        guard permissionWaiting, !permissionGranted, runner.isRunning() else { return }
        guard let silent = await checkSilently() else {
            // macOS's permission service isn't answering: an ask would hang the same way.
            Self.log.notice("permission check (again) timed out; not asking now")
            return
        }
        Self.log.notice("permission check (again): \(String(describing: silent), privacy: .public)")
        guard record(silent) == .notDetermined, ask == nil else { return }
        guard await runner.canAskForPermission() else {
            Self.log.notice("permission: not asking now, RIPdio isn't the active app")
            return
        }
        if ask == nil { askStalled = false; startAsk() }
    }

    private var localDevice: Device {
        Device(id: Self.localDeviceID, name: localDeviceName, type: "Computer", isActive: true, volumePercent: nil)
    }

    // MARK: - PlaybackEngine

    public func prepare() async throws -> Device {
        try await launchIfNeeded()
        try await ensurePermission(waitForAnswer: true)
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
        try await launchIfNeeded()
        try await ensurePermission(waitForAnswer: true)
        // What Spotify shows before the send, to tell "didn't move" from "moved elsewhere". Read
        // after a launch too: Spotify for Mac restores its last song, paused, when it starts. One
        // local read, no request.
        let before = (try? await state())?.item?.uri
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
        try await ensurePermission(waitForAnswer: true)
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
    /// A permission service that doesn't answer counts as ready: the permission check after it
    /// sends the call to Connect at once, rather than waiting out the 10 s launch wait.
    private func answers() async -> Bool {
        switch await checkSilently() {
        case .granted?: return (try? await runner.run(SpotifyScript.state)) != nil
        case .denied?: return true  // Nothing will be sent; the caller falls back to Connect.
        case .notDetermined?:
            let runner = self.runner
            return await acceptsCheck.run { await runner.acceptsEvents() } ?? true
        case nil: return true
        }
    }

    /// Checks without a prompt first (instant, every time until granted). Not determined: a
    /// play (`waitForAnswer`) asks with the prompt, but only when RIPdio is the active app (a
    /// prompt asked for in the background may never show) and waits for the answer at most
    /// `permissionTimeout` from when the ask started; anything else, or a play that can't ask,
    /// throws `permissionPending` at once so the caller plays over Connect instead. Only once
    /// Spotify is running (macOS can't ask about an app that isn't open). Outside any script,
    /// so the prompt isn't cut off by the 2 s timeout.
    private func ensurePermission(waitForAnswer: Bool = false) async throws {
        if permissionGranted { return }
        guard let silent = await checkSilently() else {
            if permissionGranted { return }
            // Stuck for RIPdio (seen live): treat as not answered yet, never as a wait.
            Self.log.notice("permission check timed out; playing over Connect")
            record(.notDetermined, running: runner.isRunning())
            throw SpotifyScriptError.permissionPending
        }
        if permissionGranted { return }  // an ask's answer landed meanwhile
        Self.log.notice("permission check: \(String(describing: silent), privacy: .public)")
        switch record(silent, running: runner.isRunning()) {
        case .granted: return
        case .denied: throw SpotifyScriptError.notPermitted
        // Also what macOS says about a Spotify that quit just now (procNotFound): not a wait.
        case .notDetermined: if !runner.isRunning() { throw SpotifyScriptError.notRunning }
        }
        if ask == nil {
            guard waitForAnswer, !askStalled else { throw SpotifyScriptError.permissionPending }
            guard await runner.canAskForPermission() else {
                Self.log.notice("permission: not asking now, RIPdio isn't the active app")
                throw SpotifyScriptError.permissionPending
            }
            if permissionGranted { return }
            if ask == nil { startAsk() }
        }
        guard waitForAnswer, ask != nil else { throw SpotifyScriptError.permissionPending }
        let answer = await withCheckedContinuation { continuation in
            ask?.waiters.append(continuation)
        }
        switch answer {
        case .granted?: return
        case .denied?: throw SpotifyScriptError.notPermitted
        // Prompt dismissed without an answer, or no answer in time.
        case .notDetermined?, nil: throw SpotifyScriptError.permissionPending
        }
    }

    /// Notes what macOS said; returns it.
    @discardableResult
    private func record(_ answer: AutomationPermission, running: Bool = true) -> AutomationPermission {
        switch answer {
        case .granted: permissionGranted = true; permissionWaiting = false; askStalled = false
        case .denied: permissionGranted = false; permissionWaiting = false
        case .notDetermined: if running { permissionWaiting = true }
        }
        return answer
    }

    /// Asks macOS with the prompt on its own task; never awaited directly. A timer gives its
    /// waiters up after `permissionTimeout`; the answer still counts whenever it comes.
    private func startAsk() {
        asksStarted += 1
        let id = asksStarted
        ask = PendingAsk(id: id)
        Self.log.notice("permission: asking macOS (ask \(id))")
        let runner = self.runner
        Task { let answer = await runner.permission(askIfNeeded: true); self.askAnswered(id, answer) }
        let timeout = permissionTimeout, wait = permissionWait
        Task {
            await wait(timeout)
            self.askTimedOut(id)
        }
    }

    private func askAnswered(_ id: Int, _ answer: AutomationPermission) {
        Self.log.notice("permission: ask \(id) answered \(String(describing: answer), privacy: .public)")
        record(answer)
        // The current ask's waiters get it; a late answer from an earlier ask also settles a
        // newer one, unless it says nothing new.
        guard let current = ask, current.id == id || answer != .notDetermined else { return }
        ask = nil
        current.waiters.forEach { $0.resume(returning: answer) }
    }

    private func askTimedOut(_ id: Int) {
        guard let current = ask, current.id == id else { return }
        Self.log.notice("permission: ask \(id) timed out with no answer; playing over Connect until it comes")
        ask = nil
        askStalled = true
        current.waiters.forEach { $0.resume(returning: nil) }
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

/// Runs one call at a time against a deadline. Callers get the answer, or nil once the call
/// has gone `timeout` without one. A call past its deadline keeps its slot (and its thread)
/// until it returns, so no second one piles up behind a stuck macOS service; meanwhile every
/// caller gets nil at once.
actor TimedCall<T: Sendable> {
    private struct InFlight {
        let id: Int
        var overdue = false
        var waiters: [CheckedContinuation<T?, Never>] = []
        var timer: Task<Void, Never>?
    }
    private let name: String
    private let timeout: Duration
    private let wait: @Sendable (Duration) async -> Void
    private var inFlight: InFlight?
    private var started = 0
    private var lateHandler: (@Sendable (T) async -> Void)?

    /// Told the answer of a call that returned after its deadline.
    func onLateAnswer(_ handler: @escaping @Sendable (T) async -> Void) { lateHandler = handler }
    private static var log: Logger { Logger(subsystem: "app.ripdio", category: "applescript") }

    init(name: String, timeout: Duration, wait: @escaping @Sendable (Duration) async -> Void) {
        self.name = name
        self.timeout = timeout
        self.wait = wait
    }

    func run(_ body: @escaping @Sendable () async -> T) async -> T? {
        if let current = inFlight {
            if current.overdue { return nil }
        } else {
            started += 1
            let id = started
            inFlight = InFlight(id: id)
            Task { let value = await body(); self.finish(id, value) }
            let timeout = self.timeout, wait = self.wait
            inFlight?.timer = Task {
                await wait(timeout)
                guard !Task.isCancelled else { return }
                self.expire(id)
            }
        }
        return await withCheckedContinuation { continuation in
            inFlight?.waiters.append(continuation)
        }
    }

    private func finish(_ id: Int, _ value: T) {
        guard let current = inFlight, current.id == id else { return }
        if current.overdue {
            Self.log.notice("\(self.name, privacy: .public) answered late")
            if let lateHandler { Task { await lateHandler(value) } }
        }
        inFlight = nil
        current.timer?.cancel()
        current.waiters.forEach { $0.resume(returning: value) }
    }

    private func expire(_ id: Int) {
        guard var current = inFlight, current.id == id, !current.overdue else { return }
        Self.log.notice("\(self.name, privacy: .public) timed out")
        current.overdue = true
        let waiters = current.waiters
        current.waiters = []
        inFlight = current
        waiters.forEach { $0.resume(returning: nil) }
    }
}
