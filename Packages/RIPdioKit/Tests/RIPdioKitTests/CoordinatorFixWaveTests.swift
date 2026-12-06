import Foundation
import Testing
@testable import RIPdioKit

/// The final whole-branch review's coordinator items: I1 (resume after idle), I2 (revoked sign-in),
/// I4 (local device by ID), I6 (rate limits never freeze the controls), T7 (204 at a track end),
/// I5 (a corrupt queue file is kept) and sign-out clearing the queue and play log.
@MainActor
@Suite struct CoordinatorFixWaveTests {
    // MARK: I1

    @Test func resumeAfterIdleFallsBackToPlayAtProgress() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 30_000)])
        await c.tick()
        #expect(!c.isPlaying)
        // Spotify went idle: the engine's own re-prepare and retry also failed.
        await rig.engine.setTransportErrors([SpotifyError.noActiveDevice])
        c.togglePlay(); await c.actionTask?.value
        let last = await rig.engine.plays.last
        #expect(last?.uris == ["spotify:track:A1"])
        #expect(last?.startMs == 30_000)
        #expect(c.isPlaying)
        #expect(c.lastError == nil)
    }

    @Test func failedResumeLeavesPlayButtonOff() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 1_000)])
        await c.tick()
        await rig.engine.setTransportErrors([SpotifyError.server(500)])
        c.togglePlay(); await c.actionTask?.value
        #expect(!c.isPlaying)
        #expect(c.lastError != nil)
        #expect(await rig.engine.plays.count == 1)
    }

    @Test func failedPauseLeavesPlayButtonOn() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.engine.setTransportErrors([SpotifyError.server(502)])
        c.togglePlay(); await c.actionTask?.value
        #expect(c.isPlaying)
        #expect(c.lastError != nil)
    }

    @Test func remoteModePauseAndResumeDriveTheActiveDevice() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 1_000,
                                              device: "Phone", deviceID: "phone")])
        await c.tick()
        #expect(c.mode == .remote(deviceName: "Phone"))
        c.togglePlay(); await c.actionTask?.value
        c.togglePlay(); await c.actionTask?.value
        c.seek(ms: 7); await c.actionTask?.value
        #expect(await rig.engine.calls.suffix(3) == ["active pause", "active resume", "active seek:7"])
        #expect(await rig.engine.plays.count == 1)
    }

    @Test func noActiveDeviceCopyAsksToOpenSpotify() {
        #expect(UserFacingError(SpotifyError.noActiveDevice).message == "Open Spotify once and sign in, then try again.")
    }

    // MARK: I2

    @Test(arguments: [400, 401])
    func revokedSignInShowsSignInAgainAndStopsPolling(status: Int) async throws {
        let rig = Rig(); let c = rig.make()
        await rig.engine.setStateError(SpotifyAuthError.refreshFailed(status: status))
        c.start()
        for _ in 0..<200 where c.pollTask != nil { await Task.yield(); await rig.clock.fire() }
        #expect(c.pollTask == nil)
        #expect(c.lastError?.message == "Sign in to Spotify again.")
        #expect(c.lastError?.action == .spotifySetup)
        let polls = await rig.engine.stateCalls
        #expect(polls == 1)
        for _ in 0..<5 { await rig.clock.fire(); await Task.yield() }
        #expect(await rig.engine.stateCalls == polls)
    }

    @Test func signedOutStopsPollingToo() async throws {
        let rig = Rig(); let c = rig.make()
        await rig.engine.setStateError(SpotifyAuthError.notSignedIn)
        c.start()
        for _ in 0..<200 where c.pollTask != nil { await Task.yield(); await rig.clock.fire() }
        #expect(c.pollTask == nil)
        #expect(c.lastError?.message == "Sign in to Spotify again.")
    }

    @Test func tokenServerTroubleKeepsPolling() async throws {
        let rig = Rig(); let c = rig.make()
        await rig.engine.setStateError(SpotifyAuthError.refreshFailed(status: 503))
        await c.tick()
        #expect(c.lastError?.message != "Sign in to Spotify again.")
        c.start()
        for _ in 0..<20 { await Task.yield(); await rig.clock.fire() }
        #expect(c.pollTask != nil)
        #expect(await rig.engine.stateCalls >= 2)
        c.stop()
    }

    // MARK: I4

    @Test func preparedDeviceCountsAsLocalWhateverItsName() async throws {
        let rig = Rig(); let c = rig.make()
        await rig.engine.setPreparedID("mbp")
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 199_000,
                                              device: "MacBook Pro (2)", deviceID: "mbp")])
        await c.tick()
        #expect(c.mode == .local)
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 0,
                                              device: "MacBook Pro (2)", deviceID: "mbp")])
        await c.tick()
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:A2"])
    }

    @Test func sameNameOtherMacIsRemoteOncePrepared() async throws {
        let rig = Rig(); let c = rig.make()
        await rig.engine.setPreparedID("this-mac")
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 5_000,
                                              device: "RIPdio Mac", deviceID: "other-mac")])
        await c.tick()
        #expect(c.mode == .remote(deviceName: "RIPdio Mac"))
    }

    // MARK: I6

    @Test func userControlsAndPollsNeverWaitOnRetryAfter() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        c.togglePlay(); await c.actionTask?.value
        c.seek(ms: 10); await c.actionTask?.value
        #expect(await rig.engine.failFastSeen == [true, true])
        #expect(SpotifyAPI.failFastOnRateLimit == false)
    }

    @Test func rateLimitedPauseFailsFastWithBusyCopy() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.engine.setTransportErrors([SpotifyError.rateLimited(retryAfter: 20, quotaExceeded: false)])
        c.togglePlay(); await c.actionTask?.value
        #expect(c.lastError?.message == "Spotify is busy. Trying again in a moment.")
        #expect(c.isPlaying)
    }

    @Test func rateLimitedPollBacksOffForRetryAfter() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.engine.setStateError(SpotifyError.rateLimited(retryAfter: 7, quotaExceeded: false))
        await c.tick()
        #expect(c.lastError?.message == "Spotify is busy. Trying again in a moment.")
        #expect(c.pollInterval == .seconds(7))
        await rig.engine.setStateError(nil)
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 1_000)])
        await c.tick()
        #expect(await rig.engine.stateCalls == 1)   // still backing off
        rig.nowBox.advance(7)
        await c.tick()
        #expect(await rig.engine.stateCalls == 2)
        #expect(c.lastError == nil)
        #expect(c.pollInterval == .seconds(15))   // playing, far from the end
    }

    // MARK: T7 (204 right after a track end)

    @Test func emptyStateAtTrackEndAdvances() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 199_000)])
        await c.tick()
        await rig.engine.setStates([nil])
        await c.tick()
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:A2"])
    }

    @Test func emptyStateMidTrackDoesNotAdvance() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 50_000)])
        await c.tick()
        await rig.engine.setStates([nil])
        await c.tick()
        #expect(await rig.engine.plays.count == 1)
        #expect(!c.isPlaying)
    }

    // MARK: Sign-out

    @Test func forgetAccountClearsQueueAndPlayLogOnDisk() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await settleSave(rig, c)
        let store = QueueStore(directory: rig.dir), log = PlayLog(directory: rig.dir)
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: log.fileURL.path))
        c.forgetAccount()
        #expect(c.queue.current == nil)
        #expect(c.nowPlaying == nil)
        #expect(!c.isPlaying)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(!FileManager.default.fileExists(atPath: log.fileURL.path))
        c.flush()   // quitting afterwards never writes the old account's queue back
        #expect(try store.load().current == nil)
    }

    // MARK: I5

    @Test func corruptQueueFileIsKeptAndReported() throws {
        let rig = Rig()
        try FileManager.default.createDirectory(at: rig.dir, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: QueueStore(directory: rig.dir).fileURL)
        let c = rig.make()
        #expect(c.queue.current == nil)
        #expect(c.lastError?.message.contains("queue") == true)
        let names = try FileManager.default.contentsOfDirectory(atPath: rig.dir.path)
        #expect(names.contains { $0.hasPrefix("queue.corrupt-") && $0.hasSuffix(".json") })
        #expect(!names.contains("queue.json"))
    }

    // MARK: Follow-ups (advisor review of this wave)

    @Test func rateLimitedPlayRetryWaitsOutRetryAfter() async throws {
        let rig = Rig(); let c = rig.make()
        await rig.engine.setPlayErrors([SpotifyError.rateLimited(retryAfter: 4, quotaExceeded: false)])
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await c.tick()
        rig.nowBox.advance(3)
        await c.tick()
        #expect(await rig.engine.plays.count == 1)
        rig.nowBox.advance(1)
        await c.tick()
        #expect(await rig.engine.plays.count == 2)
        #expect(c.isPlaying)
    }

    @Test func autoPlayBuildAndStationRefillDoNotInheritFailFast() async throws {
        final class Seen: @unchecked Sendable {
            private let lock = NSLock(); private var v: [Bool] = []
            func add(_ b: Bool) { lock.withLock { v.append(b) } }
            var values: [Bool] { lock.withLock { v } }
        }
        let seen = Seen()
        let rig = Rig(); let c = rig.make()
        c.autoPlayProvider = { seen.add(SpotifyAPI.failFastOnRateLimit); return nil }
        c.stationRefiller = { _, _ in seen.add(SpotifyAPI.failFastOnRateLimit); return [] }
        c.play(album("A", 1), gesture: .plain); await c.actionTask?.value
        c.next(); await c.actionTask?.value   // queue runs out inside the chain: AutoPlay builds
        await c.autoPlayTask?.value
        let station = QueueItem.station(StationSeed(kind: .artist(name: "X"), adventurousness: 0.5),
                                        trackURIs: ["spotify:track:s1"])
        c.play(station, gesture: .plain); await c.actionTask?.value
        for task in c.refillTasks.values { await task.value }
        #expect(seen.values.count == 2)
        #expect(seen.values.allSatisfy { $0 == false })
    }

    @Test func userPauseNearTheEndThenIdleDoesNotStartTheNextTrack() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 199_000)])
        await c.tick()
        c.togglePlay(); await c.actionTask?.value
        #expect(!c.isPlaying)
        await rig.engine.setStates([nil])
        await c.tick()
        #expect(await rig.engine.plays.count == 1)
    }
}
