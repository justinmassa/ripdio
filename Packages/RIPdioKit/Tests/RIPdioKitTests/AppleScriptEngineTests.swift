import Foundation
import Testing
@testable import RIPdioKit

/// Stands in for the real Apple Events runner: tests never send an Apple Event to Spotify.
/// Records every script source and every call in order; answers `SpotifyScript.state` with
/// the last URI sent by `playTrack` unless a test scripts the state output.
final class FakeScriptRunner: SpotifyScripting, @unchecked Sendable {
    private let lock = NSLock()
    private var _running: Bool
    /// After a launch, `isRunning()` turns true on this many-th check (models Spotify starting up).
    private var _runningAfterChecks: Int?
    private var _sources: [String] = []
    private var _events: [String] = []
    private var _permissionAsks: [Bool] = []
    private var _permissionAnswer: AutomationPermission = .granted
    /// The answer to the no-prompt question, when it differs (a first run: not asked yet).
    private var _silentAnswer: AutomationPermission?
    /// After a launch, this many readiness probes (scripts or `acceptsEvents`) fail first.
    private var _unreadyProbes = 0
    private var _lastPlayed: String?
    private var _stateOutput: (@Sendable (String?) -> String)?
    private var _error: (@Sendable (String) -> SpotifyScriptError?)?
    /// RIPdio is the active app (macOS can show the prompt).
    private var _active = true
    /// Asks with the prompt hang until `answerHeldAsks` (a prompt macOS never showed).
    private var _holdAsks = false
    private var _heldAsks: [CheckedContinuation<AutomationPermission, Never>] = []
    /// Checks without a prompt (and `acceptsEvents`) hang too: macOS's permission service stuck.
    private var _holdSilent = false
    private var _heldSilent: [CheckedContinuation<Void, Never>] = []

    init(running: Bool = true) { _running = running }

    var sources: [String] { lock.withLock { _sources } }
    /// Sources other than state reads: the commands sent.
    var commands: [String] { sources.filter { $0 != SpotifyScript.state } }
    var events: [String] { lock.withLock { _events } }
    var permissionAsks: [Bool] { lock.withLock { _permissionAsks } }
    var stateReads: Int { sources.filter { $0 == SpotifyScript.state }.count }

    func setRunning(_ on: Bool) { lock.withLock { _running = on } }
    func setPermission(_ p: AutomationPermission) { lock.withLock { _permissionAnswer = p } }
    func setSilentPermission(_ p: AutomationPermission) { lock.withLock { _silentAnswer = p } }
    func setStateOutput(_ f: @escaping @Sendable (String?) -> String) { lock.withLock { _stateOutput = f } }
    func setError(_ f: @escaping @Sendable (String) -> SpotifyScriptError?) { lock.withLock { _error = f } }
    func setActive(_ on: Bool) { lock.withLock { _active = on } }
    func holdAsks() { lock.withLock { _holdAsks = true } }
    var heldAskCount: Int { lock.withLock { _heldAsks.count } }
    /// The held prompts finally answer (and later asks answer at once). The check without a
    /// prompt keeps its own answer, so only the late answer itself can settle the engine.
    func answerHeldAsks(_ answer: AutomationPermission) {
        let held: [CheckedContinuation<AutomationPermission, Never>] = lock.withLock {
            _holdAsks = false; _permissionAnswer = answer
            defer { _heldAsks = [] }
            return _heldAsks
        }
        held.forEach { $0.resume(returning: answer) }
    }

    func canAskForPermission() async -> Bool { lock.withLock { _active } }
    func holdSilentChecks() { lock.withLock { _holdSilent = true } }
    var heldSilentCount: Int { lock.withLock { _heldSilent.count } }
    func releaseSilentChecks() {
        let held: [CheckedContinuation<Void, Never>] = lock.withLock {
            _holdSilent = false
            defer { _heldSilent = [] }
            return _heldSilent
        }
        held.forEach { $0.resume() }
    }
    /// Suspends while silent checks are held.
    private func silentGate() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let now: Bool = lock.withLock {
                if _holdSilent { _heldSilent.append(c); return false }
                return true
            }
            if now { c.resume() }
        }
    }

    /// Called by `ScriptLauncher`.
    func launched(runningAfterChecks: Int, unreadyProbes: Int) {
        lock.withLock {
            _events.append("launch"); _runningAfterChecks = runningAfterChecks; _unreadyProbes = unreadyProbes
        }
    }

    func acceptsEvents() async -> Bool {
        await silentGate()
        return lock.withLock {
            _events.append("accepts?")
            if _unreadyProbes > 0 { _unreadyProbes -= 1; return false }
            return _running
        }
    }

    func isRunning() -> Bool {
        lock.withLock {
            if !_running, let n = _runningAfterChecks {
                if n <= 1 { _running = true; _runningAfterChecks = nil; _events.append("running") }
                else { _runningAfterChecks = n - 1 }
            }
            return _running
        }
    }

    func permission(askIfNeeded: Bool) async -> AutomationPermission {
        // Suspends like the real prompt, so a second caller can arrive while the first waits.
        for _ in 0..<5 { await Task.yield() }
        if !askIfNeeded { await silentGate() }
        let hold: Bool = lock.withLock {
            _permissionAsks.append(askIfNeeded)
            _events.append("permission \(askIfNeeded)")
            return askIfNeeded && _holdAsks
        }
        if hold {
            return await withCheckedContinuation { c in
                let resumeNow: AutomationPermission? = lock.withLock {
                    if _holdAsks { _heldAsks.append(c); return nil }
                    return _permissionAnswer
                }
                if let resumeNow { c.resume(returning: resumeNow) }
            }
        }
        return lock.withLock { askIfNeeded ? _permissionAnswer : (_silentAnswer ?? _permissionAnswer) }
    }

    func run(_ source: String) async throws -> String {
        let (error, output, last): (SpotifyScriptError?, (@Sendable (String?) -> String)?, String?) = lock.withLock {
            _sources.append(source)
            _events.append(source == SpotifyScript.state ? "state" : "run")
            if _unreadyProbes > 0 { _unreadyProbes -= 1; return (.notRunning, nil, nil) }
            let error = _error?(source)
            // A send that failed plays nothing.
            if error == nil, let uri = Self.playedURI(source) { _lastPlayed = uri }
            return (error, _stateOutput, _lastPlayed)
        }
        // Outside the lock: a test's state closure may read `commands`.
        if let error { throw error }
        guard source == SpotifyScript.state else { return "" }
        if let output { return output(last) }
        guard let uri = last else { return "stopped|0||||||" }
        return "playing|0|\(uri)|Song|Artist|Album|200000|"
    }

    private static func playedURI(_ source: String) -> String? {
        guard let start = source.range(of: "play track \"") else { return nil }
        let rest = source[start.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }
}

/// Launches nothing: tells the fake runner Spotify is starting.
final class ScriptLauncher: SpotifyAppLaunching, @unchecked Sendable {
    let runner: FakeScriptRunner
    let runningAfterChecks: Int
    let unreadyProbes: Int
    private let lock = NSLock()
    private var _count = 0
    private var _front = false
    private var _guards = 0
    var launchCount: Int { lock.withLock { _count } }
    /// Times the engine asked to keep Spotify out of the way after a play.
    var backgroundGuards: Int { lock.withLock { _guards } }
    func setFront(_ on: Bool) { lock.withLock { _front = on } }
    func spotifyIsFrontmost() -> Bool { lock.withLock { _front } }
    func keepInBackground(seconds: Double) { lock.withLock { _guards += 1 } }
    init(_ runner: FakeScriptRunner, runningAfterChecks: Int = 1, unreadyProbes: Int = 0) {
        self.runner = runner; self.runningAfterChecks = runningAfterChecks; self.unreadyProbes = unreadyProbes
    }
    func isInstalled() -> Bool { true }
    func launchHidden() async throws {
        lock.withLock { _count += 1 }
        runner.launched(runningAfterChecks: runningAfterChecks, unreadyProbes: unreadyProbes)
    }
}

func scriptEngine(_ runner: FakeScriptRunner, _ launcher: ScriptLauncher? = nil,
                  _ log: EngineSleepLog = EngineSleepLog(),
                  permissionTimeout: Duration = .seconds(30),
                  silentTimeout: Duration = .seconds(2)) -> AppleScriptEngine {
    AppleScriptEngine(runner: runner, launcher: launcher ?? ScriptLauncher(runner),
                      localDeviceName: "Test MacBook", sleep: { log.add($0) },
                      permissionTimeout: permissionTimeout, silentTimeout: silentTimeout)
}

@Suite struct AppleScriptEngineTests {
    private let local = Device(id: AppleScriptEngine.localDeviceID, name: "Test MacBook",
                               type: "Computer", isActive: true, volumePercent: nil)

    @Test func stateWhenNotRunningSendsNothing() async throws {
        let runner = FakeScriptRunner(running: false)
        let launcher = ScriptLauncher(runner)
        let s = try await scriptEngine(runner, launcher).state()
        #expect(s == nil)
        #expect(runner.sources.isEmpty)
        #expect(launcher.launchCount == 0)
        #expect(runner.permissionAsks.isEmpty)
    }

    @Test func pauseWhenNotRunningDoesNotLaunch() async throws {
        let runner = FakeScriptRunner(running: false)
        let launcher = ScriptLauncher(runner)
        try await scriptEngine(runner, launcher).pause()
        #expect(runner.sources.isEmpty)
        #expect(launcher.launchCount == 0)
    }

    @Test func playLaunchesHiddenThenPlays() async throws {
        let runner = FakeScriptRunner(running: false)
        let launcher = ScriptLauncher(runner)
        try await scriptEngine(runner, launcher).play(trackURIs: ["spotify:track:a"], startMs: 0)
        #expect(launcher.launchCount == 1)
        #expect(runner.commands.last == SpotifyScript.playTrack("spotify:track:a"))
    }

    /// Spotify's `play track` brings its window forward (2026-12-08): every play RIPdio sends
    /// while Spotify isn't the front app pushes it back, once per play.
    @Test func playKeepsSpotifyInTheBackground() async throws {
        let runner = FakeScriptRunner()
        let launcher = ScriptLauncher(runner)
        let e = scriptEngine(runner, launcher)
        try await e.play(trackURIs: ["spotify:track:A"], startMs: 0)
        try await e.playContext("spotify:playlist:P", shuffle: false)
        #expect(launcher.backgroundGuards == 2)
    }

    /// The person is using Spotify itself: leave it where it is.
    @Test func playLeavesAFrontSpotifyAlone() async throws {
        let runner = FakeScriptRunner()
        let launcher = ScriptLauncher(runner)
        launcher.setFront(true)
        try await scriptEngine(runner, launcher).play(trackURIs: ["spotify:track:A"], startMs: 0)
        #expect(launcher.backgroundGuards == 0)
    }

    @Test func playWithStartSeeks() async throws {
        let runner = FakeScriptRunner()
        try await scriptEngine(runner).play(trackURIs: ["spotify:track:a"], startMs: 90_000)
        #expect(runner.commands == [SpotifyScript.playTrack("spotify:track:a"), SpotifyScript.seek(seconds: 90)])
        // The seek waits for the song to land.
        #expect(runner.sources.last == SpotifyScript.seek(seconds: 90))
    }

    @Test func parsesStateLine() throws {
        let line = "playing|12.5|spotify:track:abc|Song|Artist|Album|245000|https://i.scdn.co/image/x"
        let s = try #require(SpotifyScript.parseState(line, device: local))
        #expect(s.isPlaying)
        #expect(s.progressMs == 12_500)
        #expect(s.item?.uri == "spotify:track:abc")
        #expect(s.item?.id == "abc")
        #expect(s.item?.name == "Song")
        #expect(s.item?.artists.first?.name == "Artist")
        #expect(s.item?.album?.name == "Album")
        #expect(s.item?.durationMs == 245_000)
        #expect(s.item?.album?.images.first?.url == "https://i.scdn.co/image/x")
        #expect(s.device?.id == AppleScriptEngine.localDeviceID)
    }

    @Test func parsesDurationInSeconds() throws {
        let s = try #require(SpotifyScript.parseState("paused|3|spotify:track:abc|S|A|B|245|", device: local))
        #expect(s.item?.durationMs == 245_000)
        #expect(!s.isPlaying)
        #expect(s.item?.album?.images.isEmpty == true)
    }

    /// Some locales write the position with a decimal comma.
    @Test func parsesCommaDecimalPosition() throws {
        let s = try #require(SpotifyScript.parseState("playing|12,25|spotify:track:abc|S|A|B|245000|", device: local))
        #expect(s.progressMs == 12_250)
    }

    @Test func stoppedWithNoTrackIsNil() {
        #expect(SpotifyScript.parseState("stopped|0||||||", device: local) == nil)
        #expect(SpotifyScript.parseState("", device: local) == nil)
    }

    @Test func everyScriptHasATwoSecondTimeout() {
        for s in [SpotifyScript.state, SpotifyScript.play, SpotifyScript.pause, SpotifyScript.next,
                  SpotifyScript.previous, SpotifyScript.playTrack("spotify:track:a"),
                  SpotifyScript.seek(seconds: 1), SpotifyScript.volume(5), SpotifyScript.shuffle(true),
                  SpotifyScript.playContext("spotify:playlist:p"), SpotifyScript.repeatOff] {
            #expect(s.contains("with timeout of 2 seconds"))
            #expect(s.contains("end timeout"))
        }
    }

    /// A URI never breaks out of its string literal.
    @Test func playTrackEscapesTheURI() {
        let s = SpotifyScript.playTrack("spotify:track:a\" & (do shell script \"x\") & \"")
        #expect(!s.contains("do shell script \"x\""))
    }

    @Test func volumeIsClamped() {
        #expect(SpotifyScript.volume(140) == SpotifyScript.volume(100))
        #expect(SpotifyScript.volume(-3) == SpotifyScript.volume(0))
    }

    @Test func seekVolumeShuffleScripts() async throws {
        let runner = FakeScriptRunner()
        let e = scriptEngine(runner)
        try await e.seek(ms: 61_500)
        #expect(runner.commands.last == SpotifyScript.seek(seconds: 61.5))
        try await e.setVolume(40)
        #expect(runner.commands.last == SpotifyScript.volume(40))
        let before = runner.commands.count
        try await e.playContext("spotify:playlist:p", shuffle: true)
        #expect(Array(runner.commands.dropFirst(before)) ==
                [SpotifyScript.playContext("spotify:playlist:p"), SpotifyScript.shuffle(true), SpotifyScript.next])
    }

    @Test func nextAndPreviousTrack() async throws {
        let runner = FakeScriptRunner()
        let e = scriptEngine(runner)
        try await e.nextTrack()
        try await e.previousTrack()
        #expect(runner.commands == [SpotifyScript.next, SpotifyScript.previous])
    }

    /// Checked without a prompt first; asked (with the prompt) only when that says not yet,
    /// once, at first use.
    @Test func permissionAskedOnFirstUseNotAtInit() async throws {
        let runner = FakeScriptRunner()
        runner.setSilentPermission(.notDetermined)
        let e = scriptEngine(runner)
        #expect(runner.events.isEmpty)
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        try await e.pause()
        #expect(runner.permissionAsks == [false, true])
    }

    /// Already allowed: the check without a prompt settles it, no prompt is asked for.
    @Test func grantedPermissionNeverPrompts() async throws {
        let runner = FakeScriptRunner()
        let e = scriptEngine(runner)
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        try await e.pause()
        #expect(runner.permissionAsks == [false])
    }

    /// Two plays racing on a fresh engine share one permission question.
    @Test func concurrentFirstCallsAskOnce() async throws {
        let runner = FakeScriptRunner()
        runner.setSilentPermission(.notDetermined)
        let e = scriptEngine(runner)
        async let a = e.prepare()
        async let b = e.prepare()
        _ = try await (a, b)
        #expect(runner.permissionAsks.filter { $0 }.count == 1)
    }

    @Test func permissionAskedAfterSpotifyRunning() async throws {
        let runner = FakeScriptRunner(running: false)
        let launcher = ScriptLauncher(runner, runningAfterChecks: 3)
        let log = EngineSleepLog()
        try await scriptEngine(runner, launcher, log).play(trackURIs: ["spotify:track:a"], startMs: 0)
        // The state read before the send (what Spotify shows, even just launched) comes after
        // the permission (second review I-2).
        #expect(Array(runner.events.prefix(7)) ==
                ["launch", "running", "permission false", "state", "permission false", "state", "run"])
        #expect(runner.commands.first == SpotifyScript.playTrack("spotify:track:a"))
        // The permission question is its own call, never inside a timed script.
        #expect(!runner.sources.contains { $0.localizedCaseInsensitiveContains("permission") })
    }

    @Test func playThrowsWhenSpotifyNeverStarts() async throws {
        let runner = FakeScriptRunner(running: false)
        let launcher = ScriptLauncher(runner, runningAfterChecks: 1_000)
        await #expect(throws: PlaybackEngineError.deviceNotFound(waitedSeconds: 10)) {
            try await scriptEngine(runner, launcher).play(trackURIs: ["spotify:track:a"], startMs: 0)
        }
        #expect(runner.sources.isEmpty)
    }

    @Test func resumeWhenNotRunningThrowsNoActiveDevice() async throws {
        let runner = FakeScriptRunner(running: false)
        let launcher = ScriptLauncher(runner)
        await #expect(throws: SpotifyError.noActiveDevice) { try await scriptEngine(runner, launcher).resume() }
        #expect(launcher.launchCount == 0)

        let idle = FakeScriptRunner()
        idle.setStateOutput { _ in "stopped|0||||||" }
        await #expect(throws: SpotifyError.noActiveDevice) { try await scriptEngine(idle).resume() }
        #expect(idle.commands.isEmpty)
    }

    @Test func resumeSendsPlayWhenATrackIsLoaded() async throws {
        let runner = FakeScriptRunner()
        runner.setStateOutput { _ in "paused|30|spotify:track:z|S|A|B|200000|" }
        try await scriptEngine(runner).resume()
        #expect(runner.commands == [SpotifyScript.play])
    }

    @Test func playConfirmsSentURI() async throws {
        let runner = FakeScriptRunner()
        let reads = Counter()
        // The new song shows up on the third read.
        runner.setStateOutput { played in
            reads.next() >= 3 ? "playing|0|\(played ?? "")|S|A|B|200000|" : "playing|80|spotify:track:old|S|A|B|200000|"
        }
        let log = EngineSleepLog()
        try await scriptEngine(runner, nil, log).play(trackURIs: ["spotify:track:a"], startMs: 0)
        // The first read is before the send (what Spotify showed), then two confirm reads.
        #expect(runner.stateReads == 3)
        #expect(log.durations == Array(repeating: .milliseconds(250), count: 2))
        #expect(runner.commands == [SpotifyScript.playTrack("spotify:track:a")])
    }

    @Test func playThatNeverLandsRetriesOnce() async throws {
        let runner = FakeScriptRunner()
        runner.setStateOutput { played in
            // Only the second `play track` lands.
            runner.commands.count >= 2 ? "playing|0|\(played ?? "")|S|A|B|200000|" : "playing|80|spotify:track:old|S|A|B|200000|"
        }
        let log = EngineSleepLog()
        try await scriptEngine(runner, nil, log).play(trackURIs: ["spotify:track:a"], startMs: 0)
        #expect(runner.commands == [SpotifyScript.playTrack("spotify:track:a"), SpotifyScript.playTrack("spotify:track:a")])
        // Three seconds of quarter-second reads before the retry.
        #expect(log.durations.count == 13)
    }

    /// Spotify stayed on the song it had through both sends: it isn't ready (signed out,
    /// offline), which is not the song's fault (before 2026-12-08 this was `notFound` and the
    /// coordinator skipped five songs).
    @Test func playThatNeverLandsOnTheOldSongIsNotReady() async throws {
        let runner = FakeScriptRunner()
        runner.setStateOutput { _ in "playing|80|spotify:track:old|S|A|B|200000|" }
        let log = EngineSleepLog()
        await #expect(throws: PlaybackEngineError.spotifyNotReady) {
            try await scriptEngine(runner, nil, log).play(trackURIs: ["spotify:track:a"], startMs: 90_000)
        }
        #expect(runner.commands == [SpotifyScript.playTrack("spotify:track:a"), SpotifyScript.playTrack("spotify:track:a")])
        #expect(log.durations.count == 24)
    }

    @Test func deniedPermissionThrowsNotPermittedWithoutScripts() async throws {
        let runner = FakeScriptRunner()
        runner.setPermission(.denied)
        await #expect(throws: SpotifyScriptError.notPermitted) {
            try await scriptEngine(runner).play(trackURIs: ["spotify:track:a"], startMs: 0)
        }
        #expect(runner.sources.isEmpty)
    }

    @Test func stateReportsTheLocalDevice() async throws {
        let runner = FakeScriptRunner()
        runner.setStateOutput { _ in "playing|1|spotify:track:z|S|A|B|200|" }
        let e = scriptEngine(runner)
        let s = try #require(try await e.state())
        #expect(await e.isLocalDevice(try #require(s.device)))
        #expect(await e.preparedDeviceID() == AppleScriptEngine.localDeviceID)
        #expect(await e.stateIsLocal())
    }
}
