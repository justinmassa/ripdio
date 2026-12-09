import Foundation
import Testing
@testable import RIPdioKit

// MARK: - Fakes

actor FakeEngine: PlaybackEngine {
    var plays: [(uris: [String], startMs: Int)] = []
    var states: [PlaybackState?] = []
    var playErrors: [Error] = []
    var calls: [String] = []
    var stateError: Error?
    func setStateError(_ e: Error?) { stateError = e }

    func setStates(_ s: [PlaybackState?]) { states = s }
    func setPlayErrors(_ e: [Error]) { playErrors = e }

    var transportErrors: [Error] = []
    func setTransportErrors(_ e: [Error]) { transportErrors = e }
    var stateCalls = 0
    var preparedID: String?
    func setPreparedID(_ id: String?) { preparedID = id }
    /// Whether each transport call ran with SpotifyAPI's no-wait rate-limit switch on.
    var failFastSeen: [Bool] = []
    private func transport(_ name: String) throws {
        calls.append(name)
        failFastSeen.append(SpotifyAPI.failFastOnRateLimit)
        if !transportErrors.isEmpty { throw transportErrors.removeFirst() }
    }
    func preparedDeviceID() async -> String? { preparedID }
    func sendToActiveDevice(_ command: ActiveDeviceCommand) async throws {
        switch command {
        case .pause: try transport("active pause")
        case .resume: try transport("active resume")
        case .seek(let ms): try transport("active seek:\(ms)")
        case .next: try transport("active next")
        case .previous: try transport("active previous")
        }
    }
    func playContext(_ uri: String, shuffle: Bool) async throws {
        try transport("context \(uri) shuffle:\(shuffle)")
    }

    func prepare() async throws -> Device { try device(name: "RIPdio Mac") }
    func play(trackURIs: [String], startMs: Int) async throws {
        calls.append("play")
        plays.append((trackURIs, startMs))
        if !playErrors.isEmpty { throw playErrors.removeFirst() }
    }
    func pause() async throws { try transport("pause") }
    func resume() async throws { try transport("resume") }
    func seek(ms: Int) async throws { try transport("seek:\(ms)") }
    func setVolume(_ percent: Int) async throws {}
    func state() async throws -> PlaybackState? {
        stateCalls += 1
        if let stateError { throw stateError }
        if states.count > 1 { return states.removeFirst() }
        return states.first ?? nil
    }
    func devices() async throws -> [Device] { [] }
    func transferHere() async throws { calls.append("transfer") }
}

/// Fake sleeper: every sleep suspends until `fire()` resumes them all.
actor ManualClock {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var durations: [Duration] = []
    func sleep(_ d: Duration) async {
        durations.append(d)
        await withCheckedContinuation { waiters.append($0) }
    }
    func fire() { let w = waiters; waiters = []; w.forEach { $0.resume() } }
}

private let decoder: JSONDecoder = {
    let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase; return d
}()

func device(name: String) throws -> Device {
    let json = #"{"id":"d-\#(name)","name":"\#(name)","type":"Computer","is_active":true,"volume_percent":50}"#
    return try decoder.decode(Device.self, from: Data(json.utf8))
}

func state(uri: String?, playing: Bool, progress: Int?, duration: Int = 200_000,
           device name: String = "RIPdio Mac", deviceID: String = "d") throws -> PlaybackState {
    let item = uri.map { #"{"id":"x","name":"T","uri":"\#($0)","duration_ms":\#(duration),"track_number":1,"explicit":false,"artists":[]}"# } ?? "null"
    let p = progress.map(String.init) ?? "null"
    let json = #"{"device":{"id":"\#(deviceID)","name":"\#(name)","type":"Computer","is_active":true,"volume_percent":50},"is_playing":\#(playing),"progress_ms":\#(p),"item":\#(item),"shuffle_state":false,"repeat_state":"off"}"#
    return try decoder.decode(PlaybackState.self, from: Data(json.utf8))
}

func album(_ name: String, _ n: Int) -> QueueItem {
    QueueItem(kind: .album(id: name), title: name, trackURIs: (1...n).map { "spotify:track:\(name)\($0)" })
}

final class NowBox: @unchecked Sendable {
    private let lock = NSLock(); private var t = Date(timeIntervalSince1970: 1_000)
    var value: Date { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ s: Double) { lock.lock(); t = t.addingTimeInterval(s); lock.unlock() }
}

/// Fires the fake clock until the pending debounced save has finished, however late its sleep registers.
@MainActor
func settleSave(_ rig: Rig, _ c: PlaybackCoordinator) async {
    guard let task = c.saveTask else { return }
    var finished = false
    Task { @MainActor in await task.value; finished = true }
    while !finished { await rig.clock.fire(); await Task.yield() }
}

struct Rig {
    let nowBox = NowBox()
    let engine = FakeEngine()
    let clock = ManualClock()
    let dir: URL
    let settings: Settings

    init(autoPlay: Bool = true) {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ripdio-pc-\(UUID().uuidString)")
        let suite = "ripdio-pc-\(UUID().uuidString)"
        settings = Settings(defaults: UserDefaults(suiteName: suite)!)
        var s = settings; s.autoPlay = autoPlay
    }

    @MainActor func make() -> PlaybackCoordinator {
        let clock = self.clock, nowBox = self.nowBox
        return PlaybackCoordinator(
            engine: engine, queueStore: QueueStore(directory: dir), playLog: PlayLog(directory: dir),
            settings: settings, localDeviceName: "RIPdio Mac",
            sleep: { await clock.sleep($0) },
            now: { nowBox.value },
            rng: SeededRNG(1))
    }
}

// MARK: - Tests

@MainActor
@Suite struct PlaybackCoordinatorTests {
    /// Spotify caps requests per day: one-second polls only while a play lands, then a poll
    /// just before the song should end (at most 15 seconds apart), 30 seconds when nothing plays.
    @Test func pollsSparinglyAndJustBeforeTheSongEnds() async throws {
        let rig = Rig(); let c = rig.make()
        #expect(c.pollInterval == .seconds(30))   // nothing playing
        c.play(album("A", 2), gesture: .plain)
        await c.actionTask?.value
        #expect(c.isPlaying)
        #expect(c.pollInterval == .seconds(1))    // the play is landing
        rig.nowBox.advance(10)
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 1_000)])
        await c.tick()
        #expect(c.pollInterval == .seconds(15))   // long way to the end
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true,
                                              progress: c.nowPlaying!.durationMs - 6_000)])
        await c.tick()
        #expect(c.pollInterval == .seconds(4))    // lands inside the last two seconds
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 5_000)])
        await c.tick()
        #expect(!c.isPlaying)
        #expect(c.pollInterval == .seconds(30))
    }

    /// A playlist RIPdio can't read plays whole in Spotify; skip and play/pause go to Spotify,
    /// and a play from RIPdio's own queue takes over again.
    @Test func wholePlaylistPlaybackSendsTransportToSpotify() async throws {
        let rig = Rig(); let c = rig.make()
        c.playContext(uri: "spotify:playlist:p1", shuffle: false)
        await c.actionTask?.value
        #expect(c.contextURI == "spotify:playlist:p1")
        #expect(c.isPlaying)
        c.next(); await c.actionTask?.value
        c.togglePlay(); await c.actionTask?.value
        #expect(!c.isPlaying)
        c.togglePlay(); await c.actionTask?.value
        #expect(c.isPlaying)
        let calls = await rig.engine.calls
        #expect(calls.contains("context spotify:playlist:p1 shuffle:false"))
        #expect(calls.contains("active next"))
        #expect(calls.contains("resume"))
        c.play(album("A", 2), gesture: .plain); await c.actionTask?.value
        #expect(c.contextURI == nil)
    }

    @Test func positionCountsOnBetweenPolls() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 2), gesture: .plain)
        await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 10_000)])
        await c.tick()
        #expect(c.displayProgressMs(at: c.progressStamp.addingTimeInterval(3)) == 13_000)
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 10_000)])
        await c.tick()
        #expect(c.displayProgressMs(at: c.progressStamp.addingTimeInterval(3)) == 10_000)
    }

    @Test func startLoopsTickThenInjectedSleep() async throws {
        let rig = Rig(); let c = rig.make()
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 1_000)])
        c.play(album("A", 2), gesture: .plain)
        await c.actionTask?.value
        c.start()
        for _ in 0..<5000 where await rig.clock.durations.isEmpty { await Task.yield() }
        #expect(await rig.clock.durations.first == .seconds(1))
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 1_000)])
        await rig.clock.fire()
        for _ in 0..<5000 where await rig.clock.durations.count < 2 { await Task.yield() }
        #expect(await rig.clock.durations.last == .seconds(1))   // still inside the play's grace window
        c.stop()
    }

    @Test func trackEndDetectedByStoppedAtZeroAfterNearEndProgress() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain)
        await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 199_000)])
        await c.tick()
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 0)])
        await c.tick()
        let plays = await rig.engine.plays.map(\.uris)
        #expect(plays == [["spotify:track:A1"], ["spotify:track:A2"]])
        #expect(c.queue.currentTrackURI == "spotify:track:A2")
    }

    @Test func pausedAtZeroWithoutNearEndProgressDoesNotAdvance() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain)
        await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 30_000)])
        await c.tick()
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 0)])
        await c.tick()
        #expect(await rig.engine.plays.count == 1)
    }

    @Test func differentTrackFromCurrentItemAtTrackEndAdvancesQueue() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain)
        await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 199_000)])
        await c.tick()
        try await rig.engine.setStates([state(uri: "spotify:track:A2", playing: true, progress: 100)])
        await c.tick()
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:A2"])
        #expect(c.queue.currentTrackURI == "spotify:track:A2")
    }

    @Test func foreignDeviceSwitchesToRemoteAndStopsAdvancing() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain)
        await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 199_000, device: "Kitchen Echo")])
        await c.tick()
        #expect(c.mode == .remote(deviceName: "Kitchen Echo"))
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 0, device: "Kitchen Echo")])
        await c.tick()
        #expect(await rig.engine.plays.count == 1)   // no play commands while remote
        #expect(c.queue.currentTrackURI == "spotify:track:A1")
    }

    @Test func playHereInsteadTransfersAndReplaysAtRemoteProgress() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain)
        await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 42_000, device: "Kitchen Echo")])
        await c.tick()
        await c.playHereInsteadNow()
        #expect(await rig.engine.calls.suffix(2) == ["transfer", "play"])
        let last = await rig.engine.plays.last
        #expect(last?.uris == ["spotify:track:A1"])
        #expect(last?.startMs == 42_000)
        #expect(c.mode == .local)
    }

    @Test func userPickingTrackInSpotifyAppPausesAutoAdvanceUntilUserActs() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain)
        await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 30_000)])
        await c.tick()
        let queueBefore = c.queue
        try await rig.engine.setStates([state(uri: "spotify:track:Z9", playing: true, progress: 1_000)])
        await c.tick()
        #expect(c.mode == .local)
        #expect(c.queue == queueBefore)
        // That foreign track ends: nothing advances.
        try await rig.engine.setStates([state(uri: "spotify:track:Z9", playing: true, progress: 199_000)])
        await c.tick()
        try await rig.engine.setStates([state(uri: "spotify:track:Z9", playing: false, progress: 0)])
        await c.tick()
        #expect(await rig.engine.plays.count == 1)
        // User acts in RIPdio: control returns.
        c.next()
        await c.actionTask?.value
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:A2"])
    }

    @Test func emptyQueueAtEndWithAutoPlayAsksProvider() async throws {
        let rig = Rig(autoPlay: true); let c = rig.make()
        let station = album("Auto", 2)
        c.autoPlayProvider = { station }
        c.play(album("A", 1), gesture: .plain)
        await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 199_000)])
        await c.tick()
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 0)])
        await c.tick()
        await c.autoPlayTask?.value
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:Auto1"])
        #expect(c.queue.current?.title == "Auto")
    }

    @Test func autoPlayOffLeavesQueueEnded() async throws {
        let rig = Rig(autoPlay: false); let c = rig.make()
        c.autoPlayProvider = { album("Auto", 2) }
        c.play(album("A", 1), gesture: .plain)
        await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 199_000)])
        await c.tick()
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 0)])
        await c.tick()
        #expect(await rig.engine.plays.count == 1)
        #expect(!c.isPlaying)
    }

    @Test func gesturesMapToQueueOperations() async throws {
        let rig = Rig(); let c = rig.make()
        let a = album("A", 2), b = album("B", 2), l = album("L", 1), t = album("T", 1)
        c.play(a, gesture: .plain); await c.actionTask?.value
        c.play(l, gesture: .later); await c.actionTask?.value
        c.play(t, gesture: .shift); await c.actionTask?.value
        #expect(c.queue.upNext == [t, l])
        #expect(await rig.engine.plays.count == 1)   // later/shift don't interrupt
        c.play(b, gesture: .command); await c.actionTask?.value
        #expect(c.queue.current == b)
        #expect(c.queue.upNext.first == a)           // interrupted item resumes next
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:B1"])
    }

    @Test func playLaterOnEmptyQueueStartsPlaying() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 1), gesture: .later)
        await c.actionTask?.value
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:A1"])
    }

    @Test func unplayableTracksAreSkippedThenGiveUpAfterFiveSkips() async throws {
        let rig = Rig(); let c = rig.make()
        await rig.engine.setPlayErrors(Array(repeating: SpotifyError.notFound, count: 20))
        var it = album("A", 12); it.title = "A"
        c.play(it, gesture: .plain)
        await c.actionTask?.value
        #expect(await rig.engine.plays.count == 6)   // first try + five skips
        #expect(c.lastError?.message == "Couldn't play the next few songs. Skipping ahead didn't help.")
        #expect(!c.isPlaying)
    }

    @Test func unplayableTrackSkipsToNextAndPlays() async throws {
        let rig = Rig(); let c = rig.make()
        await rig.engine.setPlayErrors([SpotifyError.notFound])
        c.play(album("A", 3), gesture: .plain)
        await c.actionTask?.value
        #expect(await rig.engine.plays.map(\.uris) == [["spotify:track:A1"], ["spotify:track:A2"]])
        #expect(c.lastError == nil)
    }

    @Test func repeatItemWithUnplayableTrackDoesNotLoopForever() async throws {
        let rig = Rig(); let c = rig.make()
        await rig.engine.setPlayErrors(Array(repeating: SpotifyError.notFound, count: 50))
        c.setRepeat(.item)
        c.play(album("A", 1), gesture: .plain)
        await c.actionTask?.value
        #expect(await rig.engine.plays.count <= 6)
        #expect(c.lastError != nil)
    }

    @Test func playErrorsBecomeUserFacingErrors() async throws {
        let rig = Rig(); let c = rig.make()
        await rig.engine.setPlayErrors([SpotifyError.premiumRequired])
        c.play(album("A", 2), gesture: .plain)
        await c.actionTask?.value
        #expect(c.lastError?.message == "Spotify Premium is required to play music.")
        #expect(c.lastError?.action == nil)
        #expect(!c.isPlaying)
    }

    @Test func errorMapping() {
        #expect(UserFacingError(SpotifyError.premiumRequired).message == "Spotify Premium is required to play music.")
        let f = UserFacingError(SpotifyError.forbidden(reason: nil))
        #expect(f.message == "Add your Spotify account under User Management in your Spotify developer app. The account that owns the app also needs Premium.")
        #expect(f.action == .spotifySetup)
        #expect(f.actionTitle != nil)
        let u = UserFacingError(SpotifyError.unauthorized)
        #expect(u.message == "Sign in to Spotify again.")
        #expect(u.action == .spotifySetup)
        let n = UserFacingError(PlaybackEngineError.spotifyNotInstalled)
        #expect(n.message == "Install Spotify for Mac, open it once and sign in.")
        #expect(n.action == .spotifySetup)
        let d = UserFacingError(PlaybackEngineError.deviceNotFound(waitedSeconds: 10))
        #expect(d.message == "Open Spotify once and sign in, then try again.")
        #expect(d.action == nil)
        let r = UserFacingError(SpotifyError.rateLimited(retryAfter: 3, quotaExceeded: false))
        #expect(r.message == "Spotify is busy. Trying again in a moment.")
        #expect(r.action == nil)
        let o = UserFacingError(SpotifyError.server(500))
        #expect(o.message == "Something went wrong talking to Spotify.")
        #expect(o.action == nil)
    }

    @Test func queueSaveIsDebouncedOneSecond() async throws {
        let rig = Rig(); let c = rig.make()
        let store = QueueStore(directory: rig.dir)
        c.play(album("A", 2), gesture: .plain)
        c.play(album("B", 2), gesture: .later)
        await c.actionTask?.value
        for _ in 0..<50 { await Task.yield() }
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        await settleSave(rig, c)
        let saved = try store.load()
        #expect(saved == c.queue)
        #expect(saved.upNext.count == 1)
        #expect(await rig.clock.durations.allSatisfy { $0 == .seconds(1) })
    }

    @Test func startingAnItemAppendsToPlayLog() async throws {
        let rig = Rig(); let c = rig.make()
        let a = album("A", 2)
        c.play(a, gesture: .plain)
        await c.actionTask?.value
        #expect(PlayLog(directory: rig.dir).recent(limit: 10) == [a])
    }

    @Test func nextAndPreviousMoveThroughTheItem() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        c.next(); await c.actionTask?.value
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:A2"])
        c.previous(); await c.actionTask?.value
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:A1"])
    }

    @Test func jumpToTrackPlaysItAndSavesTheQueue() async throws {
        let rig = Rig(); let c = rig.make()
        let store = QueueStore(directory: rig.dir)
        c.play(album("A", 4), gesture: .plain); await c.actionTask?.value
        await settleSave(rig, c)
        c.jump(toTrack: 2); await c.actionTask?.value
        #expect(c.queue.currentIndex == 2)
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:A3"])
        await settleSave(rig, c)
        #expect(try store.load().currentIndex == 2)
        c.next(); await c.actionTask?.value
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:A4"])
    }

    @Test func jumpIsIgnoredWhenAnotherItemBecameCurrentFirst() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 2), gesture: .plain); c.play(album("B", 3), gesture: .later)
        await c.actionTask?.value
        c.next(); c.next(); c.jump(toTrack: 1)   // the click was meant for A's second song
        await c.actionTask?.value
        #expect(c.queue.current?.title == "B")
        #expect(c.queue.currentIndex == 0)
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:B1"])
    }

    @Test func togglePlayPausesAndResumes() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        c.togglePlay(); await c.actionTask?.value
        #expect(!c.isPlaying)
        c.togglePlay(); await c.actionTask?.value
        #expect(c.isPlaying)
        #expect(await rig.engine.calls.suffix(2) == ["pause", "resume"])
    }

    @Test func pollErrorSurfacesAndClearsOnRecovery() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 2), gesture: .plain); await c.actionTask?.value
        await rig.engine.setStateError(SpotifyError.rateLimited(retryAfter: 1, quotaExceeded: false))
        await c.tick()
        #expect(c.lastError?.message == "Spotify is busy. Trying again in a moment.")
        await rig.engine.setStateError(nil)
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 1_000)])
        rig.nowBox.advance(1)   // polling waits out Retry-After (final fix wave, I6)
        await c.tick()
        #expect(c.lastError == nil)
    }

    // MARK: fix round 1

    @Test func spotifyAutoplayTrackAfterNearEndLetsRIPdioPlayItsNext() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 199_000)])
        await c.tick()
        try await rig.engine.setStates([state(uri: "spotify:track:RADIO1", playing: true, progress: 500)])
        await c.tick()
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:A2"])
        // and it keeps going: A2 ends, A3 is next (not suspended)
        try await rig.engine.setStates([state(uri: "spotify:track:A2", playing: true, progress: 199_000)])
        await c.tick()
        try await rig.engine.setStates([state(uri: "spotify:track:A2", playing: false, progress: 0)])
        await c.tick()
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:A3"])
    }

    @Test func midTrackForeignURISuspends() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 30_000)])
        await c.tick()
        try await rig.engine.setStates([state(uri: "spotify:track:Z9", playing: true, progress: 100)])
        await c.tick()
        #expect(await rig.engine.plays.count == 1)
        try await rig.engine.setStates([state(uri: "spotify:track:Z9", playing: false, progress: 0)])
        await c.tick()
        #expect(await rig.engine.plays.count == 1)
    }

    @Test func inItemJumpMidTrackSuspendsInsteadOfOverriding() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 30_000)])
        await c.tick()
        try await rig.engine.setStates([state(uri: "spotify:track:A3", playing: true, progress: 100)])
        await c.tick()
        #expect(await rig.engine.plays.count == 1)
        #expect(c.queue.currentTrackURI == "spotify:track:A1")
    }

    @Test func staleStateShowingPreviousURIRightAfterPlayDoesNotDoubleAdvanceOrSuspend() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 4), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 199_000)])
        await c.tick()
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 0)])
        await c.tick()                                   // advances to A2
        #expect(await rig.engine.plays.count == 2)
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 0)])
        await c.tick()                                   // stale: Spotify still shows A1
        #expect(await rig.engine.plays.count == 2)
        try await rig.engine.setStates([state(uri: "spotify:track:A2", playing: true, progress: 199_000)])
        await c.tick()
        try await rig.engine.setStates([state(uri: "spotify:track:A2", playing: false, progress: 0)])
        await c.tick()                                   // not suspended: A3 plays
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:A3"])
    }

    @Test func staleAutoplayStateWithinGraceAfterAdvanceDoesNotSuspend() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 4), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 199_000)])
        await c.tick()
        try await rig.engine.setStates([state(uri: "spotify:track:RADIO1", playing: true, progress: 500)])
        await c.tick()                                   // Autoplay seen: A2 sent
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:A2"])
        try await rig.engine.setStates([state(uri: "spotify:track:RADIO1", playing: true, progress: 1_500)])
        await c.tick()                                   // stale: Spotify still shows the radio track
        #expect(await rig.engine.plays.count == 2)
        try await rig.engine.setStates([state(uri: "spotify:track:A2", playing: true, progress: 199_000)])
        await c.tick()
        try await rig.engine.setStates([state(uri: "spotify:track:A2", playing: false, progress: 0)])
        await c.tick()
        #expect(await rig.engine.plays.last?.uris == ["spotify:track:A3"])   // not suspended
    }

    @Test func staleStatePastGraceWindowIsNoLongerIgnored() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 4), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 199_000)])
        await c.tick()
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 0)])
        await c.tick()                                   // A2 sent
        rig.nowBox.advance(6)
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 10)])
        await c.tick()                                   // now treated as a real takeover
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 0)])
        await c.tick()
        #expect(await rig.engine.plays.count == 2)
    }

    @Test func failedPlayAtTrackEndDoesNotAdvanceAgainOnNextPoll() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 4), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 199_000)])
        await c.tick()
        await rig.engine.setPlayErrors([SpotifyError.server(500)])
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 0)])
        await c.tick()
        #expect(c.lastError != nil)
        let before = await rig.engine.plays.count
        let current = c.queue.currentTrackURI
        for _ in 0..<3 { await c.tick() }
        #expect(await rig.engine.plays.count == before)
        #expect(c.queue.currentTrackURI == current)
    }

    @Test func rateLimitedAtTrackEndRetriesSameTrackThenGivesUpAfterThree() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 4), gesture: .plain); await c.actionTask?.value
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 199_000)])
        await c.tick()
        await rig.engine.setPlayErrors(Array(repeating: SpotifyError.rateLimited(retryAfter: 1, quotaExceeded: false), count: 10))
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 0)])
        await c.tick()                                   // A2 fails (429)
        for _ in 0..<6 { rig.nowBox.advance(1); await c.tick() }   // each retry waits out Retry-After
        let plays = await rig.engine.plays.map(\.uris)
        #expect(plays == [["spotify:track:A1"]] + Array(repeating: ["spotify:track:A2"], count: 4))
        #expect(c.queue.currentTrackURI == "spotify:track:A2")
        #expect(c.lastError?.message == "Spotify is busy. Trying again in a moment.")
        #expect(!c.isPlaying)
    }

    @Test func rateLimitedThenRecoversPlaysSameTrack() async throws {
        let rig = Rig(); let c = rig.make()
        await rig.engine.setPlayErrors([SpotifyError.rateLimited(retryAfter: 1, quotaExceeded: false)])
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        rig.nowBox.advance(1)   // the retry waits out Retry-After
        await c.tick()
        #expect(await rig.engine.plays.map(\.uris) == [["spotify:track:A1"], ["spotify:track:A1"]])
        #expect(c.isPlaying)
        #expect(c.lastError == nil)
    }

    @Test func queueMutationViaCoordinatorIsSavedAfterDebounce() async throws {
        let rig = Rig(); let c = rig.make()
        let store = QueueStore(directory: rig.dir)
        let a = album("A", 2), b = album("B", 2), l = album("L", 2)
        c.play(a, gesture: .plain); c.play(b, gesture: .later); c.play(l, gesture: .later)
        await c.actionTask?.value
        await settleSave(rig, c)
        c.moveToTop(id: l.id)
        c.remove(id: b.id)
        c.setRepeat(.item)
        c.setShuffle(true)
        await settleSave(rig, c)
        let saved = try store.load()
        #expect(saved.upNext == [l])
        #expect(saved.repeatMode == .item)
        #expect(saved.shuffle)
        #expect(saved == c.queue)
    }

    @Test func flushSavesImmediately() async throws {
        let rig = Rig(); let c = rig.make()
        let store = QueueStore(directory: rig.dir)
        c.play(album("A", 2), gesture: .plain)
        await c.actionTask?.value
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        c.flush()
        #expect(try store.load() == c.queue)
    }
}

@Suite struct PlayLogTests {
    private func dir() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("ripdio-pl-\(UUID().uuidString)") }

    @Test func recentIsMostRecentFirstAndDistinctByContent() {
        let log = PlayLog(directory: dir())
        let a = album("A", 2), b = album("B", 2)
        var a2 = a; a2.id = UUID()   // same content, new id
        log.append(a, at: Date(timeIntervalSince1970: 1))
        log.append(b, at: Date(timeIntervalSince1970: 2))
        log.append(a2, at: Date(timeIntervalSince1970: 3))
        let r = log.recent(limit: 10)
        #expect(r.count == 2)
        #expect(r[0].title == "A")
        #expect(r[1].title == "B")
        #expect(log.recent(limit: 1).count == 1)
    }

    @Test func cappedAtFiveHundred() throws {
        let d = dir(); let log = PlayLog(directory: d)
        for i in 0..<520 {
            log.append(QueueItem(kind: .track(id: "\(i)"), title: "T\(i)", trackURIs: ["spotify:track:\(i)"]),
                       at: Date(timeIntervalSince1970: Double(i)))
        }
        #expect(log.recent(limit: 1000).count == 500)
        #expect(log.recent(limit: 1).first?.title == "T519")
        #expect(PlayLog(directory: d).recent(limit: 1).first?.title == "T519")  // persisted
    }

    @Test func missingFileIsEmpty() {
        #expect(PlayLog(directory: dir()).recent(limit: 5).isEmpty)
    }
}
