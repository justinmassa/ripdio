import Foundation
import Testing
@testable import RIPdioKit

/// 2026-12-10 permission freeze: the "RIPdio wants to control Spotify" ask blocked the one
/// queue every script ran on, and macOS never showed the prompt (RIPdio was in the
/// background), so every Play did nothing, for good. An ask that never returns must not hold
/// up state reads or plays; plays go over Connect meanwhile; a later grant switches back.
@Suite(.timeLimit(.minutes(1))) struct PermissionFreezeTests {
    private let mac = Device(id: "mac1", name: "Test MacBook", type: "Computer", isActive: true, volumePercent: nil)

    /// A first run whose prompt never shows: the check without a prompt says "not yet" and
    /// the ask with the prompt hangs.
    private func hungRunner() -> FakeScriptRunner {
        let runner = FakeScriptRunner()
        runner.setSilentPermission(.notDetermined)
        runner.holdAsks()
        return runner
    }

    private func selecting(_ runner: FakeScriptRunner, timeout: Duration = .milliseconds(100),
                           silentTimeout: Duration = .seconds(2))
        -> (SelectingEngine, AppleScriptEngine, FakePlayerAPI) {
        let api = FakePlayerAPI(deviceLists: [[mac]])
        let connect = ConnectEngine(api: api, launcher: FakeLauncher(), localDeviceName: "Test MacBook",
                                    sleep: { _ in })
        let local = scriptEngine(runner, permissionTimeout: timeout, silentTimeout: silentTimeout)
        return (SelectingEngine(local: local, connect: connect), local, api)
    }

    /// Waits (bounded) for the engine to record an answer that lands on its own task.
    private func untilAnswered(_ engine: AppleScriptEngine) async {
        for _ in 0..<2_000 where await engine.isWaitingForPermission() {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    @Test func hungAskDoesNotBlockStateReads() async throws {
        let runner = hungRunner()
        let e = scriptEngine(runner, permissionTimeout: .seconds(30))
        // A play asks and waits for the answer (here, until its timeout)...
        let play = Task { try await e.prepare() }
        while runner.heldAskCount == 0 { await Task.yield() }
        // ...while a state read answers at once: "waiting", not stuck behind the ask.
        await #expect(throws: SpotifyScriptError.permissionPending) { _ = try await e.state() }
        await #expect(throws: SpotifyScriptError.permissionPending) { try await e.pause() }
        #expect(await e.isWaitingForPermission())
        play.cancel()
        runner.answerHeldAsks(.granted)
        _ = try await play.value
    }

    @Test func unansweredAskTimesOutAndPlaysDontAskAgain() async throws {
        let runner = hungRunner()
        let e = scriptEngine(runner, permissionTimeout: .milliseconds(50))
        await #expect(throws: SpotifyScriptError.permissionPending) {
            try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        }
        // Timed out: the next play doesn't wait out another prompt that may never show.
        await #expect(throws: SpotifyScriptError.permissionPending) {
            try await e.play(trackURIs: ["spotify:track:b"], startMs: 0)
        }
        #expect(runner.permissionAsks.filter { $0 }.count == 1)
        #expect(runner.commands.isEmpty)
        // The late answer still counts.
        runner.answerHeldAsks(.granted)
        await untilAnswered(e)
        #expect(!(await e.isWaitingForPermission()))
        try await e.play(trackURIs: ["spotify:track:c"], startMs: 0)
        #expect(runner.commands == [SpotifyScript.playTrack("spotify:track:c")])
        #expect(runner.permissionAsks.filter { $0 }.count == 1)
    }

    /// RIPdio in the background: no prompt is asked for (it may never show); RIPdio coming
    /// forward asks.
    @Test func backgroundAppDoesNotAskUntilItComesForward() async throws {
        let runner = FakeScriptRunner()
        runner.setSilentPermission(.notDetermined)
        runner.setActive(false)
        let e = scriptEngine(runner)
        let seen = Flags()
        await e.setPermissionObserver { seen.add($0) }
        await #expect(throws: SpotifyScriptError.permissionPending) {
            try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        }
        #expect(!runner.permissionAsks.contains(true))
        #expect(await e.isWaitingForPermission())
        // Coming forward while still in the background asks nothing either.
        await e.askForPermissionAgain()
        #expect(!runner.permissionAsks.contains(true))
        runner.setActive(true)
        await e.askForPermissionAgain()
        await untilAnswered(e)
        #expect(runner.permissionAsks.filter { $0 }.count == 1)
        #expect(seen.values == [false, true, false])
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        #expect(runner.commands == [SpotifyScript.playTrack("spotify:track:a")])
    }

    /// A first use that hasn't found the permission waiting doesn't prompt on activation.
    @Test func comingForwardWithoutAWaitAsksNothing() async {
        let runner = FakeScriptRunner()
        runner.setSilentPermission(.notDetermined)
        let e = scriptEngine(runner)
        await e.askForPermissionAgain()
        #expect(runner.permissionAsks.isEmpty)
    }

    @Test func playFallsBackToConnectAndALaterGrantSwitchesBack() async throws {
        let runner = hungRunner()
        let (e, local, api) = selecting(runner)
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        #expect(await api.playCalls.map(\.uris) == [["spotify:track:a"]])
        #expect(await api.playCalls.first?.deviceID == "mac1")
        #expect(!runner.sources.contains { $0.contains("play track") })
        // While waiting, polling is Connect's (its request budget), and nothing hangs.
        #expect(!(await e.stateIsLocal()))
        #expect(await e.preparedDeviceID() == "mac1")
        _ = try await e.state()
        try await e.pause()
        try await e.play(trackURIs: ["spotify:track:b"], startMs: 0)
        #expect(await api.playCalls.map(\.uris) == [["spotify:track:a"], ["spotify:track:b"]])
        #expect(runner.permissionAsks.filter { $0 }.count == 1)
        #expect(await e.kind() == .appleScript)

        // The person clicks Allow at last: the next call goes through the app again.
        runner.answerHeldAsks(.granted)
        await untilAnswered(local)
        _ = try await e.state()
        #expect(await e.stateIsLocal())
        #expect(await e.preparedDeviceID() == AppleScriptEngine.localDeviceID)
        try await e.pause()
        #expect(runner.commands.contains(SpotifyScript.pause))
    }

    /// Denied after the wait: Connect for the rest of the session, as before.
    @Test func lateDenialStaysOnConnect() async throws {
        let runner = hungRunner()
        let (e, local, api) = selecting(runner)
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        runner.answerHeldAsks(.denied)
        await untilAnswered(local)
        runner.setSilentPermission(.denied)
        try await e.play(trackURIs: ["spotify:track:b"], startMs: 0)
        #expect(await e.kind() == .connect)
        #expect(await api.playCalls.count == 2)
        #expect(runner.commands.isEmpty)
    }

    /// Seen live on the first fix: macOS's permission service hung even the check without a
    /// prompt. The play still starts, over Connect, within the 2 s check timeout; later calls
    /// don't wait again or pile up checks behind the stuck one; its late answer counts.
    @Test func stuckSilentCheckFallsBackToConnectWithinTwoSeconds() async throws {
        let runner = FakeScriptRunner()
        runner.holdSilentChecks()
        let (e, local, api) = selecting(runner)
        let clock = ContinuousClock()
        let started = clock.now
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        #expect(clock.now - started < .seconds(3))
        #expect(await api.playCalls.map(\.uris) == [["spotify:track:a"]])
        #expect(!runner.permissionAsks.contains(true))
        #expect(await local.isWaitingForPermission())   // the strip shows
        #expect(!(await e.stateIsLocal()))
        // Still stuck: the next calls answer at once and start no second check.
        let again = clock.now
        _ = try await e.state()
        try await e.play(trackURIs: ["spotify:track:b"], startMs: 0)
        #expect(clock.now - again < .seconds(1))
        #expect(runner.heldSilentCount == 1)
        #expect(await api.playCalls.count == 2)
        // The service recovers and says it's allowed: back to the app.
        runner.releaseSilentChecks()
        await untilAnswered(local)
        #expect(!(await local.isWaitingForPermission()))   // the stuck check's late answer counted
        _ = try await e.state()
        #expect(await e.stateIsLocal())
    }

    @Test func pendingHasItsOwnCopy() {
        let copy = UserFacingError(SpotifyScriptError.permissionPending)
        #expect(copy.message == UserFacingError.permissionWaitingMessage)
        // The question never shows while macOS's permission service is stuck (seen live): the
        // copy says what's happening and that a restart fixes it, not "click Allow".
        #expect(copy.message.contains("web connection"))
        #expect(copy.message.contains("Restarting your Mac"))
        #expect(!copy.message.contains("Bring RIPdio to the front"))
    }

    /// It mentions Spotify's daily limit in passing, but isn't a quota message: a lifted limit
    /// must not clear it.
    @Test func pendingCopyIsNotAQuotaMessage() {
        #expect(!UserFacingError(SpotifyScriptError.permissionPending).isQuotaMessage)
        #expect(UserFacingError(SpotifyError.rateLimited(retryAfter: 60, quotaExceeded: true)).isQuotaMessage)
        #expect(UserFacingError.quotaBlocked(.library, until: Date()).isQuotaMessage)
    }
}

/// Collects the observer's calls.
private final class Flags: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [Bool] = []
    var values: [Bool] { lock.withLock { _values } }
    func add(_ v: Bool) { lock.withLock { _values.append(v) } }
}
