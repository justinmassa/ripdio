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
