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
