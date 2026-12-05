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

    func prepare() async throws -> Device { try device(name: "RIPdio Mac") }
    func play(trackURIs: [String], startMs: Int) async throws {
        calls.append("play")
        plays.append((trackURIs, startMs))
        if !playErrors.isEmpty { throw playErrors.removeFirst() }
    }
    func pause() async throws { calls.append("pause") }
    func resume() async throws { calls.append("resume") }
    func seek(ms: Int) async throws { calls.append("seek:\(ms)") }
    func setVolume(_ percent: Int) async throws {}
    func state() async throws -> PlaybackState? {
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
           device name: String = "RIPdio Mac") throws -> PlaybackState {
    let item = uri.map { #"{"id":"x","name":"T","uri":"\#($0)","duration_ms":\#(duration),"track_number":1,"explicit":false,"artists":[]}"# } ?? "null"
    let p = progress.map(String.init) ?? "null"
    let json = #"{"device":{"id":"d","name":"\#(name)","type":"Computer","is_active":true,"volume_percent":50},"is_playing":\#(playing),"progress_ms":\#(p),"item":\#(item),"shuffle_state":false,"repeat_state":"off"}"#
    return try decoder.decode(PlaybackState.self, from: Data(json.utf8))
}

func album(_ name: String, _ n: Int) -> QueueItem {
    QueueItem(kind: .album(id: name), title: name, trackURIs: (1...n).map { "spotify:track:\(name)\($0)" })
}

struct Rig {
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
        let clock = self.clock
        return PlaybackCoordinator(
            engine: engine, queueStore: QueueStore(directory: dir), playLog: PlayLog(directory: dir),
            settings: settings, localDeviceName: "RIPdio Mac",
            sleep: { await clock.sleep($0) },
            now: { Date(timeIntervalSince1970: 1_000) },
            rng: SeededRNG(1))
    }
}

// MARK: - Tests

@MainActor
@Suite struct PlaybackCoordinatorTests {
    @Test func playingPollsEveryOneSecondPausedEveryFive() async throws {
        let rig = Rig(); let c = rig.make()
        #expect(c.pollInterval == .seconds(5))   // nothing playing
        c.play(album("A", 2), gesture: .plain)
        await c.actionTask?.value
        #expect(c.isPlaying)
        #expect(c.pollInterval == .seconds(1))
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 5_000)])
        await c.tick()
        #expect(!c.isPlaying)
        #expect(c.pollInterval == .seconds(5))
    }

    @Test func startLoopsTickThenInjectedSleep() async throws {
        let rig = Rig(); let c = rig.make()
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: true, progress: 1_000)])
        c.play(album("A", 2), gesture: .plain)
        await c.actionTask?.value
        c.start()
        for _ in 0..<200 where await rig.clock.durations.isEmpty { await Task.yield() }
        #expect(await rig.clock.durations.first == .seconds(1))
        try await rig.engine.setStates([state(uri: "spotify:track:A1", playing: false, progress: 1_000)])
        await rig.clock.fire()
        for _ in 0..<200 where await rig.clock.durations.count < 2 { await Task.yield() }
        #expect(await rig.clock.durations.last == .seconds(5))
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

    @Test func differentTrackFromCurrentItemAdvancesQueue() async throws {
        let rig = Rig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain)
        await c.actionTask?.value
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
        c.queue.repeatMode = .item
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
        #expect(f.message == "Add your Spotify account under User Management in your Spotify developer app.")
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
        await rig.clock.fire()
        await c.saveTask?.value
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
        await c.tick()
        #expect(c.lastError == nil)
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
