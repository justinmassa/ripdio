import Foundation
import Testing
@testable import RIPdioKit

/// F05: Play after a relaunch resumed the song from 0:00, because "what RIPdio sent" lived only
/// in memory. A relaunch is a second coordinator on the same queue file and the same Spotify.
@MainActor
@Suite struct ResumeAfterRelaunchTests {
    /// Plays A1 for 45 s, pauses, quits (flush), and returns a fresh coordinator over the same state.
    private func relaunched(_ rig: LocalRig) async -> PlaybackCoordinator {
        let first = rig.make()
        first.play(album("A", 3), gesture: .plain); await first.actionTask?.value
        await rig.run(first, seconds: 45)
        first.togglePlay(); await first.actionTask?.value
        first.flush()
        return rig.make()
    }

    @Test func playResumesTheSongSpotifyStillHoldsWhereItWas() async throws {
        let rig = LocalRig()
        let c = await relaunched(rig)
        #expect(c.queue.currentTrackURI == "spotify:track:A1")
        await c.tick()   // the first read: Spotify shows A1, paused at 0:45
        #expect(c.progressMs == 45_000)
        let playsBefore = await rig.engine.plays.count
        c.togglePlay(); await c.actionTask?.value
        #expect(c.isPlaying)
        #expect(await rig.engine.plays.count == playsBefore)   // nothing new started
        #expect(await rig.engine.calls.last == "resume")
        await rig.run(c, seconds: 5)
        #expect(c.progressMs >= 49_000)
    }

    @Test func theSongStillEndsAndTheAlbumMovesOnAfterAResume() async throws {
        let rig = LocalRig()
        await rig.engine.setEndShapes([.pausedAtZero])
        let c = await relaunched(rig)
        await c.tick()
        c.togglePlay(); await c.actionTask?.value
        await rig.run(c, seconds: 240 - 45 + 2)
        #expect(c.queue.currentTrackURI == "spotify:track:A2")
        #expect(await rig.engine.plays.last == "spotify:track:A2")
    }

    @Test func withSpotifyOnAnotherSongPlayStartsTheQueueSongAtTheSavedSpot() async throws {
        let rig = LocalRig()
        let c = await relaunched(rig)
        await rig.engine.externalPick("spotify:track:Other")
        await rig.engine.externalPause()
        await c.tick()
        c.togglePlay(); await c.actionTask?.value
        #expect(await rig.engine.plays.last == "spotify:track:A1")
        #expect(c.progressMs >= 45_000)
    }

    @Test func aSongPickedInSpotifyIsNotAdoptedAsTheQueuesSong() async throws {
        let rig = LocalRig()
        let first = rig.make()
        first.play(album("A", 3), gesture: .plain); await first.actionTask?.value
        await rig.run(first, seconds: 10)
        await rig.engine.externalPick("spotify:track:Other")
        await rig.run(first, seconds: 1)   // suspended: the user's own pick
        first.flush()
        await rig.engine.externalPause()
        let c = rig.make()
        await c.tick()
        c.togglePlay(); await c.actionTask?.value
        // Spotify holds a different song: A1 is never adopted from it. It starts where the user
        // took over, the spot "Back to my queue" would use (second review M-4).
        #expect(await rig.engine.plays.last == "spotify:track:A1")
        #expect(c.progressMs >= 9_000 && c.progressMs < 15_000)
    }

    @Test func aSessionThatPlaysNothingKeepsTheSavedSpot() async throws {
        let rig = LocalRig()
        let idle = await relaunched(rig)
        idle.flush()   // quit again without pressing Play
        await rig.engine.externalPick("spotify:track:Other")
        await rig.engine.externalPause()
        let c = rig.make()
        await c.tick()
        c.togglePlay(); await c.actionTask?.value
        #expect(await rig.engine.plays.last == "spotify:track:A1")
        #expect(c.progressMs >= 45_000)
    }
}
