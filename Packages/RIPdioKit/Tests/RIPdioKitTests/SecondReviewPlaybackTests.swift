import Foundation
import Testing
@testable import RIPdioKit

// Second review (2026-12-10), playback report.

// MARK: - I-1: Play after "Spotify isn't ready" starts the queue's song, never resumes the old one

@MainActor
@Suite struct PlayAfterNotReadyTests {
    /// The AppleScript start of the next song said "isn't ready" (Spotify stayed on the old song).
    /// Play starts the queue's song from the top; it never resumes what Spotify holds.
    @Test func playAfterAFailedStartPlaysTheQueuesSong() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 60_000)])
        rig.nowBox.advance(6); await c.tick()
        await rig.engine.setPlayErrors([PlaybackEngineError.spotifyNotReady])
        c.next(); await c.actionTask?.value
        #expect(c.lastError == UserFacingError(PlaybackEngineError.spotifyNotReady))
        #expect(c.queue.currentTrackURI == "spotify:track:A2")
        c.togglePlay(); await c.actionTask?.value
        let calls = await rig.engine.calls
        #expect(!calls.contains("resume"))
        let plays = await rig.engine.plays
        #expect(plays.last?.uris == ["spotify:track:A2"])
        #expect(plays.last?.startMs == 0)
        #expect(c.isPlaying)
        #expect(c.lastError == nil)
    }

    /// A Web API start judged "never landed" (Spotify stayed on the old song, whose position the
    /// polls reflected): Play sends the queue's song again from the top.
    @Test func playAfterALandingThatFailedPlaysTheQueuesSongFromTheTop() async throws {
        let rig = Rig(); let c = rig.make()
        try await rig.engine.setStates([state(uri: "spotify:track:old", playing: false, progress: 90_000)])
        await c.tick()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        for _ in 0..<8 { rig.nowBox.advance(1); await c.tick() }
        #expect(c.lastError == UserFacingError(PlaybackEngineError.spotifyNotReady))
        c.togglePlay(); await c.actionTask?.value
        #expect(!(await rig.engine.calls.contains("resume")))
        let plays = await rig.engine.plays
        #expect(plays.count == 2)
        #expect(plays.last?.uris == ["spotify:track:A1"])
        #expect(plays.last?.startMs == 0)
    }

    /// Plain pause and Play still resume in place.
    @Test func pauseThenPlayStillResumes() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        c.togglePlay(); await c.actionTask?.value
        c.togglePlay(); await c.actionTask?.value
        #expect(await rig.engine.calls == ["play", "pause", "resume"])
    }
}

// MARK: - I-2: a just-launched Spotify showing its restored song is "not ready", never a skip

@Suite struct ColdLaunchNotReadyTests {
    /// Spotify for Mac restores its last song, paused, at launch. A play that doesn't land is
    /// "isn't ready" (nothing skips), not "unplayable".
    @Test func restoredSongAfterALaunchIsNotReady() async throws {
        let runner = FakeScriptRunner(running: false)
        runner.setStateOutput { _ in "paused|30|spotify:track:restored|S|A|B|200000|" }
        await #expect(throws: PlaybackEngineError.spotifyNotReady) {
            try await scriptEngine(runner, ScriptLauncher(runner)).play(trackURIs: ["spotify:track:a"], startMs: 0)
        }
    }
}

// MARK: - I-4: Spotify quit mid-song; its next song isn't read as the end of RIPdio's

@MainActor
@Suite struct SpotifyQuitMidSongTests {
    /// Spotify quits a minute into the song; minutes later the user opens it and plays something.
    /// That is the user's pick, not the queue's song ending: RIPdio follows, sends nothing.
    @Test func aPickAfterSpotifyQuitMidSongIsATakeover() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 60)
        await rig.engine.externalQuit()
        await rig.run(c, seconds: 600)
        #expect(!c.isPlaying)
        await rig.engine.externalPick("spotify:track:Other")
        await rig.run(c, seconds: 1)
        #expect(await rig.engine.plays == ["spotify:track:A1"])
        #expect(c.queue.currentTrackURI == "spotify:track:A1")
    }

    /// Spotify comes back showing the queue's song at its start: not an end either.
    @Test func theRestoredSongAtItsStartIsNotAnEnd() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 60)
        await rig.engine.externalQuit()
        await rig.run(c, seconds: 600)
        await rig.engine.externalRestore("spotify:track:A1", at: 0)
        await rig.run(c, seconds: 5)
        #expect(await rig.engine.plays == ["spotify:track:A1"])
        #expect(c.queue.currentTrackURI == "spotify:track:A1")
    }
}

// MARK: - M-2, M-3, M-4, M-6: quitting during an ad, while following Spotify, mid-play

@MainActor
@Suite struct QuitPathTests {
    /// M-2: the user quits Spotify mid-ad. That isn't the ad ending: nothing is replayed (which
    /// would launch Spotify again).
    @Test func quittingSpotifyMidAdDoesNotReplay() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        await rig.engine.setAdBreak(seconds: 30)
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 245)
        #expect(c.nowPlaying?.uri == "spotify:ad:1")
        await rig.engine.externalQuit()
        await rig.run(c, seconds: 5)
        #expect(await rig.engine.plays == ["spotify:track:A1"])
        #expect(!c.isPlaying)
    }

    /// M-2: an ad that runs to its end and leaves Spotify stopped still moves the queue on.
    @Test func anAdThatEndsStillMovesOn() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        await rig.engine.setAdBreak(seconds: 30)
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 275)
        #expect(await rig.engine.plays == ["spotify:track:A1", "spotify:track:A2"])
    }

    /// M-3: quitting 20 s into an ad that came before the song: the song's resume spot is its top,
    /// not the ad's position.
    @Test func quitDuringAnAdSavesTheSongsTop() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        await rig.engine.setAdBreak(seconds: 30)
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 245)
        c.next(); await c.actionTask?.value          // refused: waits for the ad
        await rig.run(c, seconds: 10)
        #expect(c.progressMs > 0)
        c.flush()
        #expect(rig.settings.resumePoint?.uri == "spotify:track:A2")
        #expect(rig.settings.resumePoint?.ms == 0)
    }

    /// M-4: quitting while following the user's own pick keeps the queue song's spot.
    @Test func quitWhileFollowingSpotifyKeepsTheQueueSpot() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 150)
        await rig.engine.externalPick("spotify:track:Other")
        await rig.run(c, seconds: 1)
        #expect(c.isFollowingSpotify)
        c.flush()
        #expect(rig.settings.resumePoint?.uri == "spotify:track:A1")
        #expect((rig.settings.resumePoint?.ms ?? 0) >= 149_000)
    }

    /// M-6: Cmd-Q while a play is still on its way still pauses Spotify.
    @Test func quitWhileAPlayIsInFlightPauses() async throws {
        let engine = SlowPlayEngine()
        let rig = Rig()
        let clock = rig.clock, nowBox = rig.nowBox
        let c = PlaybackCoordinator(engine: engine, queueStore: QueueStore(directory: rig.dir),
                                    playLog: PlayLog(directory: rig.dir), settings: rig.settings,
                                    localDeviceName: "RIPdio Mac", sleep: { await clock.sleep($0) },
                                    now: { nowBox.value }, rng: SeededRNG(1))
        c.play(album("A", 3), gesture: .plain)
        for _ in 0..<2000 where await engine.playsStarted == 0 { await Task.yield() }
        #expect(!c.isPlaying)
        c.pauseForQuit(timeout: 2)
        #expect(await engine.pauses >= 1)
    }
}

/// A play that takes a long while to return (Spotify slow to confirm).
actor SlowPlayEngine: PlaybackEngine {
    var playsStarted = 0
    var pauses = 0
    func prepare() async throws -> Device { Device(id: "d", name: "RIPdio Mac", type: "Computer", isActive: true, volumePercent: nil) }
    func play(trackURIs: [String], startMs: Int) async throws {
        playsStarted += 1
        try? await Task.sleep(for: .seconds(5))
    }
    func pause() async throws { pauses += 1 }
    func resume() async throws {}
    func seek(ms: Int) async throws {}
    func setVolume(_ percent: Int) async throws {}
    func state() async throws -> PlaybackState? { nil }
    func devices() async throws -> [Device] { [] }
    func transferHere() async throws {}
    func stateIsLocal() async -> Bool { true }
}

// MARK: - M-1: a Web API start into a just-launched Spotify showing its restored song

@MainActor
@Suite struct JustLaunchedWebStartTests {
    /// Spotify was closed (no read before the play), launched, and shows its restored song paused
    /// past the grace window: Spotify didn't move, so it isn't the user taking over.
    @Test func theRestoredSongIsNotATakeover() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 5), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:restored", playing: false, progress: 30_000)])
        for _ in 0..<8 { rig.nowBox.advance(1); await c.tick() }
        #expect(!c.isFollowingSpotify)
        #expect(c.lastError == UserFacingError(PlaybackEngineError.spotifyNotReady))
        // The song lands late after all: RIPdio drives again, so the album carries on.
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 1_000)])
        rig.nowBox.advance(1); await c.tick()
        #expect(!c.isFollowingSpotify)
        #expect(c.lastError == nil)
        #expect(c.isPlaying)
    }

    /// A song playing that RIPdio didn't send, after the window, is still the user's pick.
    @Test func aPlayingOtherSongIsStillATakeover() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 5), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 1_000)])
        rig.nowBox.advance(1); await c.tick()
        try await rig.engine.setStates([state(uri: "spotify:track:mine", playing: true, progress: 5_000)])
        for _ in 0..<3 { rig.nowBox.advance(1); await c.tick() }
        #expect(c.isFollowingSpotify)
    }
}

// MARK: - M-5: the nap guard doesn't hold idle system sleep off

@Suite struct PlaybackActivityOptionsTests {
    @Test func napGuardAllowsIdleSystemSleep() {
        let options = ProcessPlaybackActivity.options
        #expect(!options.contains(.idleSystemSleepDisabled))
        #expect(options.contains(.userInitiatedAllowingIdleSystemSleep))
    }
}

// MARK: - M-8: a free account's refused Web API start isn't tried again each song

@Suite struct FreeAccountWebStartTests {
    @Test func premiumRefusalStartsSongsOverAppleScriptForTheSession() async throws {
        let runner = FakeScriptRunner()
        let mac = Device(id: "mac1", name: "Test MacBook", type: "Computer", isActive: true, volumePercent: nil)
        let api = FakePlayerAPI(deviceLists: [[mac]])
        await api.setPlayErrors([.premiumRequired])
        let connect = ConnectEngine(api: api, launcher: FakeLauncher(), localDeviceName: "Test MacBook", sleep: { _ in })
        let e = SelectingEngine(local: scriptEngine(runner), connect: connect)
        try? await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        try? await e.play(trackURIs: ["spotify:track:b"], startMs: 0)
        #expect(await api.playCalls.count == 1)
    }
}

/// M-2 only trusts a believable ad length: the AppleScript ad line's duration unit can't be
/// settled (no catalog length), so a misread one must not halt the queue at every ad's end.
@Suite struct AdLengthTrustTests {
    @Test func onlyBelievableAdLengthsCount() {
        let r = PlaybackCoordinator.plausibleAdMs
        #expect(r.contains(30_000))
        #expect(!r.contains(30))            // "30" read as ms
        #expect(!r.contains(30_000_000))    // "30000" (ms) read as seconds
    }

    /// The fixture's ad line parses to a length the coordinator either trusts or ignores, never
    /// one that makes an ended ad look cut short.
    @Test func theScriptAdLineParsesToAUsableOrIgnoredLength() {
        let s = SpotifyScript.parseState("playing|5|spotify:ad:xyz|Advertisement||Spotify|30|",
                                         device: Device(id: "l", name: "Mac", type: "Computer", isActive: true, volumePercent: nil))
        let ms = s?.item?.durationMs ?? 0
        #expect(ms == 30_000)
        #expect(PlaybackCoordinator.plausibleAdMs.contains(ms))
    }
}
