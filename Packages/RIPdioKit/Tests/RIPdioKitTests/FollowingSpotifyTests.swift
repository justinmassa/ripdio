import Foundation
import Testing
@testable import RIPdioKit

// MARK: - I5: telling the user RIPdio stopped following its queue

@MainActor
@Suite struct FollowingSpotifyTests {
    /// A song picked in the Spotify app mid-song: the coordinator says it now follows Spotify,
    /// and "Back to my queue" plays the interrupted queue song from where it was.
    @Test func takeoverShowsAndBackToQueueResumesTheSong() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        #expect(!c.isFollowingSpotify)
        await rig.run(c, seconds: 60)
        await rig.engine.externalPick("spotify:track:Other")
        await rig.run(c, seconds: 1)
        #expect(c.isFollowingSpotify)

        c.backToQueue(); await c.actionTask?.value
        #expect(!c.isFollowingSpotify)
        #expect(await rig.engine.plays == ["spotify:track:A1", "spotify:track:A1"])
        #expect(c.progressMs >= 59_000 && c.progressMs <= 61_000)
        // The queue drives again: the song's end moves the album on.
        await rig.run(c, seconds: 200)
        #expect(await rig.engine.plays.last == "spotify:track:A2")
    }

    /// A whole playlist Spotify plays is RIPdio's own choice, not a takeover: no strip.
    @Test func wholePlaylistIsNotATakeover() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        c.playContext(uri: "spotify:playlist:P", shuffle: false); await c.actionTask?.value
        await rig.run(c, seconds: 3)
        #expect(!c.isFollowingSpotify)
    }

    /// Next in RIPdio also takes the queue back, and sign-out clears the strip.
    @Test func nextAndSignOutClearIt() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 30)
        await rig.engine.externalPick("spotify:track:Other")
        await rig.run(c, seconds: 1)
        #expect(c.isFollowingSpotify)
        c.next(); await c.actionTask?.value
        #expect(!c.isFollowingSpotify)

        await rig.run(c, seconds: 10)
        await rig.engine.externalPick("spotify:track:Other2")
        await rig.run(c, seconds: 1)
        #expect(c.isFollowingSpotify)
        c.forgetAccount()
        #expect(!c.isFollowingSpotify)
    }

    /// Nothing to go back to: the button does nothing.
    @Test func backToQueueWithoutATakeoverSendsNothing() async throws {
        let rig = LocalRig(); let c = rig.make(activity: FakeActivity())
        c.backToQueue(); await c.actionTask?.value
        #expect(await rig.engine.plays.isEmpty)
    }
}
