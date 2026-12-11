import Foundation
import Testing
@testable import RIPdioKit

extension FakePlayerAPI {
    /// Every Web API call the fake has seen.
    var totalCalls: Int { devicesCalls + playCalls.count + transfers.count + calls.count }
}

@Suite struct SelectingEngineTests {
    private let mac = Device(id: "mac1", name: "Test MacBook", type: "Computer", isActive: true, volumePercent: nil)

    /// Both halves use fakes, a launcher that launches nothing and a sleep that doesn't wait.
    private func make(_ runner: FakeScriptRunner = FakeScriptRunner())
        -> (SelectingEngine, FakeScriptRunner, FakePlayerAPI) {
        let api = FakePlayerAPI(deviceLists: [[mac]])
        let connect = ConnectEngine(api: api, launcher: FakeLauncher(), localDeviceName: "Test MacBook",
                                    sleep: { _ in })
        return (SelectingEngine(local: scriptEngine(runner), connect: connect), runner, api)
    }

    /// Spotify's `play track` brings its window forward, so songs start with a Web API play on
    /// this Mac's Spotify: one device lookup, then one request per song, never `play track`.
    @Test func songsStartOverTheWebAPIWithoutRaisingSpotify() async throws {
        let (e, runner, api) = make()
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        try await e.play(trackURIs: ["spotify:track:b"], startMs: 5_000, expecting: nil)
        #expect(await api.devicesCalls == 1)
        #expect(await api.playCalls.map(\.uris) == [["spotify:track:a"], ["spotify:track:b"]])
        #expect(await api.playCalls.map(\.deviceID) == ["mac1", "mac1"])
        #expect(await api.playCalls.last?.positionMs == 5_000)
        #expect(!runner.sources.contains { $0.contains("play track") })
        #expect(await e.kind() == .appleScript)
    }

    /// A refused Web API play (the daily limit, say) still plays, over AppleScript.
    @Test func failedWebPlayFallsBackToAppleScript() async throws {
        let (e, runner, api) = make()
        await api.setPlayErrors([.rateLimited(retryAfter: 3_600, quotaExceeded: true)])
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        #expect(runner.sources.contains(SpotifyScript.playTrack("spotify:track:a")))
        try await e.play(trackURIs: ["spotify:track:b"], startMs: 0)
        #expect(await api.playCalls.count == 2)   // the next song tries the Web API again
    }

    /// This Mac's Spotify isn't visible over Connect (a freshly launched Spotify registers late):
    /// songs start over AppleScript for a minute, with no further lookups in that minute.
    @Test func noConnectDevicePausesWebStartsWithoutMoreLookups() async throws {
        let runner = FakeScriptRunner()
        let api = FakePlayerAPI(deviceLists: [[]])
        let connect = ConnectEngine(api: api, launcher: FakeLauncher(), localDeviceName: "Test MacBook", sleep: { _ in })
        let clock = NowBox()
        let e = SelectingEngine(local: scriptEngine(runner), connect: connect, now: { clock.value })
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        clock.advance(30)
        try await e.play(trackURIs: ["spotify:track:b"], startMs: 0)
        clock.advance(29)
        try await e.playContext("spotify:playlist:p", shuffle: false)
        #expect(await api.devicesCalls == 1)
        #expect(await api.playCalls.isEmpty)
        #expect(runner.sources.contains(SpotifyScript.playTrack("spotify:track:b")))
        #expect(runner.sources.contains(SpotifyScript.playContext("spotify:playlist:p")))
    }

    /// After the pause, the next song start tries Connect again (one lookup) and, once Spotify
    /// has registered, starts over the Web API without `play track`.
    @Test func songStartAfterThePauseTriesConnectAgain() async throws {
        let runner = FakeScriptRunner()
        let api = FakePlayerAPI(deviceLists: [[], [mac]])
        let connect = ConnectEngine(api: api, launcher: FakeLauncher(), localDeviceName: "Test MacBook", sleep: { _ in })
        let clock = NowBox()
        let e = SelectingEngine(local: scriptEngine(runner), connect: connect, now: { clock.value })
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        #expect(runner.sources.contains(SpotifyScript.playTrack("spotify:track:a")))
        clock.advance(SelectingEngine.connectRetryDelay)
        try await e.play(trackURIs: ["spotify:track:b"], startMs: 0)
        #expect(await api.devicesCalls == 2)
        #expect(await api.playCalls.map(\.uris) == [["spotify:track:b"]])
        #expect(!runner.sources.contains(SpotifyScript.playTrack("spotify:track:b")))
        // Found: later songs reuse the device, no more lookups.
        try await e.play(trackURIs: ["spotify:track:c"], startMs: 0)
        #expect(await api.devicesCalls == 2)
        #expect(await api.playCalls.count == 2)
    }

    /// Still not visible after the pause: one more lookup, then another minute's pause.
    @Test func secondMissPausesAgain() async throws {
        let runner = FakeScriptRunner()
        let api = FakePlayerAPI(deviceLists: [[]])
        let connect = ConnectEngine(api: api, launcher: FakeLauncher(), localDeviceName: "Test MacBook", sleep: { _ in })
        let clock = NowBox()
        let e = SelectingEngine(local: scriptEngine(runner), connect: connect, now: { clock.value })
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        clock.advance(61)
        try await e.play(trackURIs: ["spotify:track:b"], startMs: 0)
        #expect(await api.devicesCalls == 2)
        clock.advance(59)
        try await e.play(trackURIs: ["spotify:track:c"], startMs: 0)
        #expect(await api.devicesCalls == 2)
        #expect(runner.sources.contains(SpotifyScript.playTrack("spotify:track:c")))
    }

    /// A whole playlist starts over the Web API too; shuffle is set in the app.
    @Test func playlistStartsOverTheWebAPI() async throws {
        let (e, runner, api) = make()
        try await e.playContext("spotify:playlist:p", shuffle: true)
        #expect(await api.playCalls.first?.contextURI == "spotify:playlist:p")
        #expect(runner.sources.contains(SpotifyScript.shuffle(true)))
        #expect(runner.sources.contains(SpotifyScript.next))
        #expect(!runner.sources.contains(SpotifyScript.playContext("spotify:playlist:p")))
    }

    @Test func transportUsesNoWebAPI() async throws {
        let (e, runner, api) = make()
        runner.setStateOutput { _ in "paused|10|spotify:track:a|Song|Artist|Album|200000|" }
        try await e.pause()
        try await e.resume()
        try await e.seek(ms: 1_000)
        _ = try await e.state()
        try await e.nextTrack()
        #expect(await api.totalCalls == 0)
        #expect(!runner.commands.isEmpty)
        #expect(await e.kind() == .appleScript)
    }

    @Test func deniedFallsBackToConnectAndRetries() async throws {
        let runner = FakeScriptRunner()
        runner.setError { _ in .notPermitted }
        let (e, _, api) = make(runner)
        // The play itself goes over the Web API; the first script refused switches to Connect.
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        #expect(await api.playCalls.count == 1)
        #expect(await api.playCalls.first?.uris == ["spotify:track:a"])
        try await e.pause()
        #expect(await e.kind() == .connect)
        let sent = runner.sources.count
        _ = try await e.state()
        try await e.play(trackURIs: ["spotify:track:b"], startMs: 0)
        #expect(runner.sources.count == sent)
        #expect(await api.calls == ["pause @mac1", "state"])
        #expect(await api.playCalls.count == 2)
    }

    @Test func permissionDeniedUpFrontUsesConnect() async throws {
        let runner = FakeScriptRunner()
        runner.setPermission(.denied)
        let (e, _, api) = make(runner)
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        #expect(runner.sources.isEmpty)
        #expect(await api.playCalls.count == 1)
        #expect(await e.kind() == .connect)
    }

    @Test func remoteCallsGoToConnect() async throws {
        let (e, runner, api) = make()
        _ = try await e.devices()
        try await e.transferHere()
        try await e.sendToActiveDevice(.pause)
        _ = try await e.remoteState()
        #expect(runner.events.isEmpty)
        #expect(await api.transfers.count == 1)
        #expect(await api.calls == ["pause", "state"])
        #expect(await e.kind() == .appleScript)
    }

    /// A play from RIPdio while a phone is in charge transfers first: on an engine whose Connect
    /// half was never prepared (AppleScript plays), that is one device lookup and the transfer.
    @Test func transferHereFromAppleScriptModeCostsTwoRequests() async throws {
        let (e, runner, api) = make()
        try await e.transferHere()
        #expect(await api.devicesCalls == 1)
        #expect(await api.transfers.count == 1)
        #expect(await api.totalCalls == 2)
        #expect(runner.events.isEmpty)
        // A second transfer reuses the device it found.
        try await e.transferHere()
        #expect(await api.totalCalls == 3)
    }

    @Test func isLocalDeviceRecognisesBothIDs() async throws {
        let (e, _, _) = make()
        let script = Device(id: AppleScriptEngine.localDeviceID, name: "x", type: "Computer", isActive: true, volumePercent: nil)
        let byName = Device(id: "someid", name: "Test MacBook", type: "Computer", isActive: false, volumePercent: nil)
        let phone = Device(id: "ph", name: "Justin’s iPhone", type: "Smartphone", isActive: true, volumePercent: nil)
        #expect(await e.isLocalDevice(script))
        #expect(await e.isLocalDevice(byName))
        #expect(await !e.isLocalDevice(phone))
    }

    @Test func stateIsLocalFollowsKind() async throws {
        let runner = FakeScriptRunner()
        let (e, _, _) = make(runner)
        #expect(await e.stateIsLocal())
        #expect(await e.preparedDeviceID() == AppleScriptEngine.localDeviceID)
        runner.setError { _ in .notPermitted }
        try await e.pause()
        #expect(await !e.stateIsLocal())
        #expect(await e.preparedDeviceID() == "mac1")
    }

    @Test func timeoutIsNotDenial() async throws {
        let runner = FakeScriptRunner()
        runner.setError { _ in .timedOut }
        let (e, _, api) = make(runner)
        await #expect(throws: SpotifyScriptError.timedOut) { try await e.pause() }
        #expect(await e.kind() == .appleScript)
        #expect(await api.totalCalls == 0)
    }

    /// Revoked mid-session (System Settings): the next action still works, over Connect.
    @Test func revokedLaterFallsBackOnTheNextAction() async throws {
        let runner = FakeScriptRunner()
        let (e, _, api) = make(runner)
        try await e.pause()
        runner.setError { _ in .notPermitted }
        try await e.seek(ms: 5_000)
        #expect(await e.kind() == .connect)
        #expect(await api.calls == ["seek 5000 @mac1"])
    }
}
