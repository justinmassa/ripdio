import Foundation
import Testing
@testable import RIPdioKit

/// Records refill requests; `block` holds each one until `release()`.
actor RefillProbe {
    private(set) var requests: [(seed: StationSeed, exclude: Set<String>)] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var blocking = false
    var reply: [String] = []
    var error: Error?
    func setReply(_ r: [String]) { reply = r }
    func setError(_ e: Error?) { error = e }
    func setBlocking(_ b: Bool) { blocking = b }
    func release() { let w = waiters; waiters = []; w.forEach { $0.resume() } }

    func fetch(_ seed: StationSeed, _ exclude: Set<String>) async throws -> [String] {
        requests.append((seed, exclude))
        if blocking { await withCheckedContinuation { waiters.append($0) } }
        if let error { throw error }
        return reply
    }
}

private let youFM = StationSeed(kind: .youFM, adventurousness: 0.5)

private func station(_ n: Int, tag: String = "s") -> QueueItem {
    QueueItem(kind: .station(youFM), title: "You FM", subtitle: "Station",
              trackURIs: (1...n).map { "spotify:track:\(tag)\($0)" })
}

@MainActor
@Suite struct StationRefillTests {
    private func make(_ rig: Rig, _ probe: RefillProbe) -> PlaybackCoordinator {
        let c = rig.make()
        c.stationRefiller = { seed, exclude in try await probe.fetch(seed, exclude) }
        return c
    }

    /// Waits for every refill the coordinator has started, including its append.
    private func settle(_ c: PlaybackCoordinator) async {
        while let t = c.refillTasks.values.first { await t.value }
        await c.actionTask?.value
    }

    @Test func noRefillWhileMoreThanThreeTracksRemain() async {
        let rig = Rig(); let probe = RefillProbe(); let c = make(rig, probe)
        c.play(station(5), gesture: .plain)          // 4 remaining
        await c.actionTask?.value
        await settle(c)
        #expect(await probe.requests.isEmpty)
    }

    @Test func refillsWhenThreeRemainAndAppendsInOrder() async {
        let rig = Rig(); let probe = RefillProbe(); let c = make(rig, probe)
        await probe.setReply(["spotify:track:n1", "spotify:track:n2"])
        c.play(station(5), gesture: .plain)
        await c.actionTask?.value
        c.next()                                      // track 2 playing, 3 remaining
        await c.actionTask?.value
        await settle(c)
        let requests = await probe.requests
        #expect(requests.count == 1)
        #expect(requests.first?.seed == youFM)
        #expect(requests.first?.exclude == Set((1...5).map { "spotify:track:s\($0)" }))
        #expect(c.queue.current?.trackURIs.suffix(2) == ["spotify:track:n1", "spotify:track:n2"])
        #expect(c.queue.currentTrackURI == "spotify:track:s2")   // playback undisturbed
        #expect(await rig.engine.plays.count == 2)
    }

    @Test func aRefillInFlightIsNotStartedAgain() async {
        let rig = Rig(); let probe = RefillProbe(); let c = make(rig, probe)
        await probe.setBlocking(true)
        await probe.setReply(["spotify:track:n1"])
        c.play(station(3), gesture: .plain)           // 2 remaining: needs a refill at once
        await c.actionTask?.value
        c.next(); await c.actionTask?.value
        c.next(); await c.actionTask?.value
        c.refillStationsIfNeeded()
        while await probe.requests.isEmpty { await Task.yield() }
        #expect(await probe.requests.count == 1)
        await probe.release()
        await settle(c)
        #expect(await probe.requests.count == 1)
        #expect(c.queue.current?.trackURIs.contains("spotify:track:n1") == true)
    }

    @Test func playbackKeepsGoingWhileTheRefillIsSlow() async {
        let rig = Rig(); let probe = RefillProbe(); let c = make(rig, probe)
        await probe.setBlocking(true)
        c.play(station(4), gesture: .plain)
        await c.actionTask?.value
        c.next()
        await c.actionTask?.value                     // returns although the refill is still blocked
        #expect(c.queue.currentTrackURI == "spotify:track:s2")
        await probe.release()
        await settle(c)
    }

    @Test func appendingToAStationRemovedMeanwhileChangesNothing() async {
        let rig = Rig(); let probe = RefillProbe(); let c = make(rig, probe)
        await probe.setBlocking(true)
        await probe.setReply(["spotify:track:n1"])
        c.play(album("A", 2), gesture: .plain)
        let queued = station(2)
        c.play(queued, gesture: .later)               // queued station with 2 tracks: refill starts
        await c.actionTask?.value
        while await probe.requests.isEmpty { await Task.yield() }
        c.remove(id: queued.id)
        await probe.release()
        await settle(c)
        #expect(c.queue.upNext.isEmpty)
        #expect(c.queue.current?.title == "A")
    }

    @Test func aFailedRefillLeavesTheStationAloneAndCanBeRetried() async {
        let rig = Rig(); let probe = RefillProbe(); let c = make(rig, probe)
        await probe.setError(URLError(.notConnectedToInternet))
        c.play(station(3), gesture: .plain)
        await c.actionTask?.value
        await settle(c)
        #expect(c.queue.current?.trackURIs.count == 3)
        #expect(c.refillTasks.isEmpty)
        await probe.setError(nil)
        await probe.setReply(["spotify:track:n1"])
        c.refillStationsIfNeeded()
        await settle(c)
        #expect(await probe.requests.count == 2)
        #expect(c.queue.current?.trackURIs.count == 4)
    }

    @Test func nonStationItemsAreNeverRefilled() async {
        let rig = Rig(); let probe = RefillProbe(); let c = make(rig, probe)
        c.play(album("A", 2), gesture: .plain)
        await c.actionTask?.value
        await settle(c)
        #expect(await probe.requests.isEmpty)
    }

    @Test func recentStationsAreOnePerSeedMostRecentFirstWithAutoPlayCountingAsItsArtist() async {
        let rig = Rig(); let c = rig.make()
        func item(_ kind: StationKind, _ tag: String) -> QueueItem {
            QueueItem.station(StationSeed(kind: kind, adventurousness: 0.5), trackURIs: ["spotify:track:\(tag)1"])
        }
        c.play(item(.artist(name: "Beck"), "a"), gesture: .plain); await c.actionTask?.value
        c.play(item(.youFM, "b"), gesture: .plain); await c.actionTask?.value
        c.play(album("Not a station", 1), gesture: .plain); await c.actionTask?.value
        c.play(item(.autoPlay(fromArtist: "Beck"), "c"), gesture: .plain); await c.actionTask?.value
        let recent = c.recentStations(limit: 12).map(\.kind)
        #expect(recent == [.artist(name: "Beck"), .youFM])
        #expect(c.recentStations(limit: 1).count == 1)
    }

    // MARK: AutoPlay runs off the action chain

    private func autoPlayRig(_ probe: RefillProbe, autoPlay: Bool = true) -> (Rig, PlaybackCoordinator) {
        let rig = Rig(autoPlay: autoPlay); let c = rig.make()
        c.autoPlayProvider = {
            guard let uris = try? await probe.fetch(youFM, []), !uris.isEmpty else { return nil }
            return QueueItem.station(youFM, trackURIs: uris)
        }
        return (rig, c)
    }

    /// Plays a one-song album and presses Next, so the queue runs out and AutoPlay starts building.
    private func endQueue(_ c: PlaybackCoordinator, _ probe: RefillProbe) async {
        c.play(album("A", 1), gesture: .plain)
        await c.actionTask?.value
        await probe.setBlocking(true)
        await probe.setReply(["spotify:track:auto1", "spotify:track:auto2"])
        c.next()
        await c.actionTask?.value                     // returns although the build is still blocked
        while await probe.requests.isEmpty { await Task.yield() }
    }

    @Test func otherActionsAreNotHeldUpWhileAutoPlayBuilds() async {
        let probe = RefillProbe(); let (rig, c) = autoPlayRig(probe)
        await endQueue(c, probe)
        #expect(!c.isPlaying)
        c.togglePlay()
        await c.actionTask?.value                     // would hang if the build sat on the chain
        _ = rig
        await probe.release()
        await c.autoPlayTask?.value
    }

    @Test func aUserPlayDuringTheBuildWinsAndTheStationIsNeverPlayedOrLogged() async {
        let probe = RefillProbe(); let (rig, c) = autoPlayRig(probe)
        await endQueue(c, probe)
        c.play(album("B", 2), gesture: .plain)
        await c.actionTask?.value
        await probe.release()
        await c.autoPlayTask?.value
        await c.actionTask?.value
        #expect(c.queue.current?.title == "B")
        let plays = await rig.engine.plays
        #expect(plays.map { $0.uris } == [["spotify:track:A1"], ["spotify:track:B1"]])
        #expect(c.recentStations(limit: 12).isEmpty)
    }

    @Test func aFinishedBuildWithAnEmptyQueuePlaysTheStation() async {
        let probe = RefillProbe(); let (rig, c) = autoPlayRig(probe)
        await endQueue(c, probe)
        await probe.release()
        await c.autoPlayTask?.value
        #expect(c.queue.current?.title == "You FM")
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:auto1"])
        #expect(c.isPlaying)
        #expect(c.recentStations(limit: 12).count == 1)
    }

    @Test func aCancelledBuildPlaysNothing() async {
        let probe = RefillProbe(); let (rig, c) = autoPlayRig(probe)
        await endQueue(c, probe)
        c.previous()                                  // any user action cancels the pending build
        await c.actionTask?.value
        await probe.release()
        await c.autoPlayTask?.value
        await c.actionTask?.value
        #expect(c.queue.current?.title != "You FM")
        #expect(await rig.engine.plays.count == 1)
    }

    @Test func autoPlayOffNeverStartsABuild() async {
        let probe = RefillProbe(); let (_, c) = autoPlayRig(probe, autoPlay: false)
        c.play(album("A", 1), gesture: .plain); await c.actionTask?.value
        c.next(); await c.actionTask?.value
        #expect(c.autoPlayTask == nil)
        #expect(await probe.requests.isEmpty)
    }

    @Test func autoPlayExcludesTheItemThatJustEnded() async {
        let probe = RefillProbe(); let (_, c) = autoPlayRig(probe)
        #expect(c.autoPlayExclusions.isEmpty)
        c.play(album("A", 2), gesture: .plain); await c.actionTask?.value
        c.next(); await c.actionTask?.value
        c.next(); await c.actionTask?.value
        await c.autoPlayTask?.value
        #expect(c.queue.history.first?.title == "A")
        #expect(c.autoPlayExclusions == ["spotify:track:A1", "spotify:track:A2"])
    }
}
