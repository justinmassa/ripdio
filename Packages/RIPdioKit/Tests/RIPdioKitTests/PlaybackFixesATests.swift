import Foundation
import Testing
@testable import RIPdioKit

/// Counts begin and end, and whether an activity is held now. Never touches ProcessInfo.
@MainActor
final class FakeActivity: PlaybackActivity {
    private(set) var begins = 0
    private(set) var ends = 0
    var held: Bool { begins > ends }
    func begin() { begins += 1 }
    func end() { ends += 1 }
}

extension LocalRig {
    @MainActor func make(activity: FakeActivity) -> PlaybackCoordinator {
        let clock = self.clock, nowBox = self.nowBox
        return PlaybackCoordinator(
            engine: engine, queueStore: QueueStore(directory: dir), playLog: PlayLog(directory: dir),
            settings: settings, localDeviceName: "RIPdio Mac",
            sleep: { await clock.sleep($0) }, now: { nowBox.value }, rng: SeededRNG(1), activity: activity)
    }
}

// MARK: - C1: a late read near the end of a song

@MainActor
@Suite struct LateReadTrackEndTests {
    /// The read before the song change came 10 s before the end, and the next one 15 s later
    /// (an App-Napped timer, a slow read): the elapsed time puts the song at its end, so the
    /// queue advances instead of handing control to Spotify.
    @Test func lateReadAfterTheEndStillAdvances() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        await rig.engine.setEndShapes([.nextTrack])
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 230)
        #expect(c.progressMs == 230_000)
        rig.nowBox.advance(15)
        await c.tick()
        #expect(!c.suspended)
        #expect(await rig.engine.plays == ["spotify:track:A1", "spotify:track:A2"])
    }

    /// Same late read, Spotify simply stopped (no song): still a natural end.
    @Test func lateReadIntoStoppedSpotifyAdvances() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        await rig.engine.setEndShapes([.stopped])
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 230)
        rig.nowBox.advance(14)
        await c.tick()
        #expect(await rig.engine.plays == ["spotify:track:A1", "spotify:track:A2"])
    }

    /// A song paused near its end doesn't count on: picking another song in Spotify minutes
    /// later is the user taking over, not an end.
    @Test func pausedNearEndThenOtherSongSuspends() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 230)
        c.togglePlay(); await c.actionTask?.value
        await rig.run(c, seconds: 600)
        await rig.engine.externalPick("spotify:track:Other")
        await rig.run(c, seconds: 1)
        #expect(c.suspended)
        #expect(await rig.engine.plays == ["spotify:track:A1"])
    }

    /// Mid-song, a change is still a takeover even with a late read.
    @Test func midSongChangeStillSuspends() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 60)
        await rig.engine.externalPick("spotify:track:Other")
        rig.nowBox.advance(10)
        await c.tick()
        #expect(c.suspended)
    }
}

// MARK: - C1: keep macOS from napping the poll while RIPdio drives playback

@MainActor
@Suite struct PlaybackActivityTests {
    @Test func heldWhilePlayingTheQueueOnly() async throws {
        let rig = LocalRig(); let activity = FakeActivity(); let c = rig.make(activity: activity)
        await rig.launch(c)
        #expect(!activity.held)
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        #expect(activity.held)
        await rig.run(c, seconds: 30)
        #expect(activity.begins == 1)   // one token for the whole stretch
        c.togglePlay(); await c.actionTask?.value
        #expect(!activity.held)
        c.togglePlay(); await c.actionTask?.value
        #expect(activity.held)
        // The user takes over in Spotify: RIPdio isn't driving any more.
        await rig.engine.externalPick("spotify:track:Other")
        await rig.run(c, seconds: 1)
        #expect(c.suspended)
        #expect(!activity.held)
    }

    @Test func endedByStopAndSignOut() async throws {
        let rig = LocalRig(); let activity = FakeActivity(); let c = rig.make(activity: activity)
        await rig.launch(c)
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        #expect(activity.held)
        c.stop()
        #expect(!activity.held)
        await rig.launch(c)
        c.play(album("B", 2), gesture: .plain); await c.actionTask?.value
        #expect(activity.held)
        c.forgetAccount()
        #expect(!activity.held)
    }

    /// The queue runs out: nothing left to drive.
    @Test func endedWhenTheQueueRunsOut() async throws {
        let rig = LocalRig(); let activity = FakeActivity(); let c = rig.make(activity: activity)
        await rig.launch(c)
        c.play(album("A", 1), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 245)
        #expect(!activity.held)
    }
}

// MARK: - I2: Spotify's own repeat

@Suite struct SpotifyRepeatScriptTests {
    /// RIPdio owns repeat: every song it starts over AppleScript turns Spotify's repeat off first,
    /// in a `try` so a Spotify that refuses it still plays the song.
    @Test func songPlayTurnsSpotifysRepeatOff() {
        let s = SpotifyScript.playTrack("spotify:track:a")
        let repeatAt = try! #require(s.range(of: "set repeating to false"))
        let playAt = try! #require(s.range(of: "play track \"spotify:track:a\""))
        #expect(repeatAt.lowerBound < playAt.lowerBound)
        #expect(s.contains("try"))
        #expect(s.contains("with timeout of 2 seconds"))
    }

    /// A whole playlist Spotify plays keeps the user's own repeat.
    @Test func playlistPlayLeavesRepeatAlone() {
        let s = SpotifyScript.playContext("spotify:playlist:p")
        #expect(s.contains("play track \"spotify:playlist:p\""))
        #expect(!s.contains("repeating"))
    }

    @Test func repeatOffScriptHasNoPlay() {
        #expect(SpotifyScript.repeatOff.contains("set repeating to false"))
        #expect(!SpotifyScript.repeatOff.contains("play track"))
        #expect(SpotifyScript.repeatOff.contains("with timeout of 2 seconds"))
    }

    @Test func appleScriptPlaylistUsesTheContextScript() async throws {
        let runner = FakeScriptRunner()
        try await scriptEngine(runner).playContext("spotify:playlist:p", shuffle: false)
        #expect(runner.commands.first == SpotifyScript.playContext("spotify:playlist:p"))
    }

    /// The Web API play doesn't touch repeat, so the song start also turns it off locally: one
    /// Apple Event, no extra request.
    @Test func webStartTurnsRepeatOffLocally() async throws {
        let runner = FakeScriptRunner()
        let mac = Device(id: "mac1", name: "Test MacBook", type: "Computer", isActive: true, volumePercent: nil)
        let api = FakePlayerAPI(deviceLists: [[mac]])
        let connect = ConnectEngine(api: api, launcher: FakeLauncher(), localDeviceName: "Test MacBook", sleep: { _ in })
        let e = SelectingEngine(local: scriptEngine(runner), connect: connect)
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        try await e.play(trackURIs: ["spotify:track:b"], startMs: 0)
        #expect(runner.commands == [SpotifyScript.repeatOff, SpotifyScript.repeatOff])
        #expect(await api.devicesCalls + api.playCalls.count == 3)   // unchanged: lookup + one per song
        // A playlist keeps the user's repeat.
        try await e.playContext("spotify:playlist:p", shuffle: false)
        #expect(runner.commands.filter { $0 == SpotifyScript.repeatOff }.count == 2)
    }

    /// Spotify refusing the repeat change never stops the song.
    @Test func refusedRepeatOffStillPlays() async throws {
        let runner = FakeScriptRunner()
        runner.setError { $0 == SpotifyScript.repeatOff ? .failed(code: -10000) : nil }
        let mac = Device(id: "mac1", name: "Test MacBook", type: "Computer", isActive: true, volumePercent: nil)
        let api = FakePlayerAPI(deviceLists: [[mac]])
        let connect = ConnectEngine(api: api, launcher: FakeLauncher(), localDeviceName: "Test MacBook", sleep: { _ in })
        let e = SelectingEngine(local: scriptEngine(runner), connect: connect)
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        #expect(await api.playCalls.count == 1)
        #expect(await e.kind() == .appleScript)
    }
}

@MainActor
@Suite struct RepeatFallbackTests {
    /// Repeat was on anyway (changed in Spotify mid-song): the same song at its end starting
    /// over counts as its end, and the album moves on.
    @Test func sameSongRestartingAtItsEndAdvances() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        await rig.engine.setEndShapes([.repeatOne])
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 242)
        #expect(await rig.engine.plays == ["spotify:track:A1", "spotify:track:A2"])
    }

    /// The same with a late read: the restart is seconds in by the time it is seen.
    @Test func lateReadOfARestartAdvances() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        await rig.engine.setEndShapes([.repeatOne])
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 230)
        rig.nowBox.advance(18)
        await c.tick()
        #expect(await rig.engine.plays == ["spotify:track:A1", "spotify:track:A2"])
    }

    /// Scrubbing back to the start near the end, in RIPdio, is not an end.
    @Test func seekToStartNearTheEndKeepsTheSong() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 238)
        c.seek(ms: 0); await c.actionTask?.value
        await rig.run(c, seconds: 2)
        #expect(await rig.engine.plays == ["spotify:track:A1"])
        #expect(!c.suspended)
    }
}

// MARK: - I1: a play that never lands is not an unplayable song

@Suite struct PlayThatNeverLandsTests {
    /// Spotify took the script but stayed on the song it had (not signed in, offline, still
    /// starting): "isn't ready", never "unplayable", so the coordinator doesn't skip.
    @Test func stillOnTheOldSongIsNotReady() async throws {
        let runner = FakeScriptRunner()
        runner.setStateOutput { _ in "playing|80|spotify:track:old|S|A|B|200000|" }
        await #expect(throws: PlaybackEngineError.spotifyNotReady) {
            try await scriptEngine(runner).play(trackURIs: ["spotify:track:a"], startMs: 0)
        }
    }

    @Test func stillStoppedIsNotReady() async throws {
        let runner = FakeScriptRunner()
        runner.setStateOutput { _ in "stopped|0||||||" }
        await #expect(throws: PlaybackEngineError.spotifyNotReady) {
            try await scriptEngine(runner).play(trackURIs: ["spotify:track:a"], startMs: 0)
        }
    }

    /// A just-launched Spotify that never plays: not ready either.
    @Test func justLaunchedAndStoppedIsNotReady() async throws {
        let runner = FakeScriptRunner(running: false)
        runner.setStateOutput { _ in "stopped|0||||||" }
        await #expect(throws: PlaybackEngineError.spotifyNotReady) {
            try await scriptEngine(runner, ScriptLauncher(runner)).play(trackURIs: ["spotify:track:a"], startMs: 0)
        }
    }

    /// Spotify moved on to something else: the song really is unplayable, skip it.
    @Test func movedToAnotherSongIsNotFound() async throws {
        let runner = FakeScriptRunner()
        runner.setStateOutput { _ in
            runner.commands.isEmpty ? "playing|80|spotify:track:old|S|A|B|200000|"
                : "playing|0|spotify:track:somethingElse|S|A|B|200000|"
        }
        await #expect(throws: SpotifyError.notFound) {
            try await scriptEngine(runner).play(trackURIs: ["spotify:track:a"], startMs: 0)
        }
    }

    /// An ad is playing (a free account): nothing is sent, and it isn't the song's fault.
    @Test func adPlayingSendsNothing() async throws {
        let runner = FakeScriptRunner()
        runner.setStateOutput { _ in "playing|5|spotify:ad:xyz|Advertisement||Spotify|30|" }
        await #expect(throws: PlaybackEngineError.adPlaying) {
            try await scriptEngine(runner).play(trackURIs: ["spotify:track:a"], startMs: 0)
        }
        #expect(!runner.commands.contains { $0.contains("play track") })
    }

    @Test func notReadyHasPlainCopy() {
        #expect(UserFacingError(PlaybackEngineError.spotifyNotReady).message
                == "Spotify isn\u{2019}t ready. Open Spotify and make sure you\u{2019}re signed in.")
    }
}

@MainActor
@Suite struct NotReadyCoordinatorTests {
    /// The engine says Spotify isn't ready: one try, the message, no skipping, queue in place.
    @Test func notReadyNeverSkips() async throws {
        let rig = Rig(); let c = rig.make()
        await rig.engine.setPlayErrors([PlaybackEngineError.spotifyNotReady])
        c.play(album("A", 5), gesture: .plain); await c.actionTask?.value
        #expect(await rig.engine.plays.count == 1)
        #expect(c.queue.currentTrackURI == "spotify:track:A1")
        #expect(c.lastError == UserFacingError(PlaybackEngineError.spotifyNotReady))
        #expect(!c.isPlaying)
    }

    /// A Web API start Spotify accepted but never played (it stayed stopped): after the grace
    /// window the message shows, and nothing skips.
    @Test func webStartThatNeverLandsShowsNotReady() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 5), gesture: .plain); await c.actionTask?.value
        await rig.engine.setStates([nil])
        for _ in 0..<8 { rig.nowBox.advance(1); await c.tick() }
        #expect(c.lastError == UserFacingError(PlaybackEngineError.spotifyNotReady))
        #expect(c.queue.currentTrackURI == "spotify:track:A1")
        #expect(await rig.engine.plays.count == 1)
    }

    /// Same, but Spotify stayed on the song it had before the play.
    @Test func webStartLeftOnTheOldSongShowsNotReady() async throws {
        let rig = Rig(); let c = rig.make()
        try await rig.engine.setStates([state(uri: "spotify:track:old", playing: true, progress: 10_000)])
        await c.tick()
        c.play(album("A", 5), gesture: .plain); await c.actionTask?.value
        for _ in 0..<8 { rig.nowBox.advance(1); await c.tick() }
        #expect(c.lastError == UserFacingError(PlaybackEngineError.spotifyNotReady))
        #expect(!c.suspended)
        #expect(await rig.engine.plays.count == 1)
        // The song shows up after all: the error clears and the queue carries on as normal.
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 1_000)])
        rig.nowBox.advance(1); await c.tick()
        #expect(c.lastError == nil)
        #expect(c.isPlaying)
    }
}

// MARK: - I3: ads on a free account

@MainActor
@Suite struct AdBreakTests {
    /// An ad at a song's end: RIPdio waits it out (no send, no skip), then plays the next song.
    @Test func adBetweenSongsWaitsThenContinues() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        await rig.engine.setAdBreak(seconds: 30)
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 241)
        #expect(c.nowPlaying?.uri == "spotify:ad:1")
        await rig.run(c, seconds: 20)
        #expect(await rig.engine.plays == ["spotify:track:A1"])
        #expect(await rig.engine.refusedPlays.isEmpty)
        #expect(!c.suspended)
        #expect(c.queue.currentTrackURI == "spotify:track:A1")
        await rig.run(c, seconds: 15)
        #expect(await rig.engine.plays == ["spotify:track:A1", "spotify:track:A2"])
        #expect(c.queue.currentTrackURI == "spotify:track:A2")
        #expect(c.lastError == nil)
    }

    /// Next during an ad: the queue moves exactly one, nothing is skipped as unplayable, and the
    /// song plays once the ad is over.
    @Test func nextDuringAnAdPlaysAfterIt() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        await rig.engine.setAdBreak(seconds: 30)
        c.play(album("A", 4), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 245)
        c.next(); await c.actionTask?.value
        #expect(c.queue.currentTrackURI == "spotify:track:A2")
        #expect(await rig.engine.refusedPlays == ["spotify:track:A2"])
        #expect(c.lastError == nil)
        await rig.run(c, seconds: 40)
        #expect(await rig.engine.plays == ["spotify:track:A1", "spotify:track:A2"])
        #expect(c.queue.currentTrackURI == "spotify:track:A2")
        #expect(!c.suspended)
    }
}

// MARK: - I4: quitting pauses what RIPdio started

/// Pause takes far longer than quit may wait.
actor SlowPauseEngine: PlaybackEngine {
    var pauses = 0
    func prepare() async throws -> Device { Device(id: "d", name: "RIPdio Mac", type: "Computer", isActive: true, volumePercent: nil) }
    func play(trackURIs: [String], startMs: Int) async throws {}
    func pause() async throws { pauses += 1; try await Task.sleep(for: .seconds(30)) }
    func resume() async throws {}
    func seek(ms: Int) async throws {}
    func setVolume(_ percent: Int) async throws {}
    func state() async throws -> PlaybackState? { nil }
    func devices() async throws -> [Device] { [] }
    func transferHere() async throws {}
    func stateIsLocal() async -> Bool { true }
}

@MainActor
@Suite struct PauseOnQuitTests {
    @Test func quitPausesTheQueueSongRIPdioStarted() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 10)
        c.pauseForQuit()
        #expect(await rig.engine.calls == ["play", "pause"])
        #expect(await rig.engine.otherWebCalls == 0)
    }

    /// The user picked something else in Spotify: that's theirs, keep it playing.
    @Test func quitLeavesTheUsersOwnPickPlaying() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 10)
        await rig.engine.externalPick("spotify:track:Other")
        await rig.run(c, seconds: 1)
        #expect(c.suspended)
        c.pauseForQuit()
        #expect(!(await rig.engine.calls.contains("pause")))
    }

    @Test func quitWhilePausedSendsNothing() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        c.togglePlay(); await c.actionTask?.value
        c.pauseForQuit()
        #expect(await rig.engine.calls == ["play", "pause"])   // only the user's own pause
    }

    @Test func quitWithNothingSentSendsNothing() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        c.pauseForQuit()
        #expect(await rig.engine.calls.isEmpty)
    }

    /// A Spotify that doesn't answer never holds quit for long.
    @Test func quitWaitsAtMostTheTimeout() async throws {
        let engine = SlowPauseEngine()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ripdio-q-\(UUID().uuidString)")
        let c = PlaybackCoordinator(engine: engine, queueStore: QueueStore(directory: dir), playLog: PlayLog(directory: dir),
                                    localDeviceName: "RIPdio Mac", activity: FakeActivity())
        c.sentURI = "spotify:track:A1"
        c.isPlaying = true
        let started = Date()
        c.pauseForQuit(timeout: 0.3)
        let waited = Date().timeIntervalSince(started)
        #expect(waited >= 0.25 && waited < 2)
    }
}
