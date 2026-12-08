import Foundation
import Testing
@testable import RIPdioKit

// MARK: - Fakes

/// How a song ends in the fake Spotify app.
enum LocalEndShape: Sendable, CaseIterable {
    /// Paused at 0 on the same song (a single-track play ending).
    case pausedAtZero
    /// Spotify's own Autoplay starts another song.
    case nextTrack
    /// Spotify stops with no song (the state script answers "stopped|0||||||", read as nil).
    case stopped
}

/// Stands in for the AppleScript engine: `state()` is read locally (free) and computed from the
/// last song played and the clock, so a test can run a whole day of songs. Every other-device
/// call is counted as a Web API request. Sends no Apple Event and no request.
actor LocalScriptEngine: PlaybackEngine {
    static let localID = AppleScriptEngine.localDeviceID
    let nowBox: NowBox
    init(nowBox: NowBox) { self.nowBox = nowBox }

    private var uri: String?
    private var playing = false
    private var base = 0
    private var anchor = Date.distantPast
    var endShapes: [LocalEndShape] = [.pausedAtZero]
    private var songsEnded = 0
    var relinks: [String: String] = [:]
    var names: [String: String] = [:]
    var remote: PlaybackState?

    var plays: [String] = []
    var expectations: [ExpectedTrack?] = []
    var calls: [String] = []
    var stateReads = 0
    var remoteReads = 0
    /// Web API requests other than `remoteState()`.
    var otherWebCalls = 0

    func setEndShapes(_ s: [LocalEndShape]) { endShapes = s }
    func setRelink(_ from: String, to: String, name: String) { relinks[from] = to; names[to] = name }
    func setRemote(_ s: PlaybackState?) { remote = s }
    /// The user pauses in the Spotify app (or moves playback to a phone).
    func externalPause() { base = position(); playing = false }
    /// The user picks another song in the Spotify app.
    func externalPick(_ u: String) { uri = u; base = 0; anchor = nowBox.value; playing = true }

    private var localDevice: Device {
        Device(id: Self.localID, name: "RIPdio Mac", type: "Computer", isActive: true, volumePercent: nil)
    }
    private func position() -> Int {
        playing ? base + Int((nowBox.value.timeIntervalSince(anchor) * 1000).rounded()) : base
    }
    private func duration(_ u: String) -> Int { 240_000 }
    private func track(_ u: String) -> Track {
        Track(id: u, name: names[u] ?? "Song \(u)", uri: u, durationMs: duration(u), trackNumber: 0,
              explicit: false, artists: [ArtistRef(id: "", name: "Artist", uri: "")],
              album: AlbumRef(id: "", name: "Album", uri: "", images: []), isPlayable: nil)
    }

    // MARK: PlaybackEngine

    func stateIsLocal() async -> Bool { true }
    func state() async throws -> PlaybackState? {
        stateReads += 1
        guard let current = uri else { return nil }
        if position() >= duration(current) {
            let shape = endShapes[songsEnded % endShapes.count]
            songsEnded += 1
            switch shape {
            case .pausedAtZero:
                playing = false; base = 0
            case .stopped:
                uri = nil; playing = false; base = 0
                return nil
            case .nextTrack:
                uri = "spotify:track:autoplay-\(songsEnded)"; base = 0; anchor = nowBox.value; playing = true
            }
        }
        return PlaybackState(device: localDevice, isPlaying: playing, progressMs: position(), item: track(uri!),
                             context: nil, shuffle: false, repeatMode: .off)
    }
    func remoteState() async throws -> PlaybackState? { remoteReads += 1; return remote }
    func isLocalDevice(_ device: Device) async -> Bool { device.id == Self.localID || device.name == "RIPdio Mac" }
    func preparedDeviceID() async -> String? { Self.localID }

    func prepare() async throws -> Device { localDevice }
    func play(trackURIs: [String], startMs: Int) async throws {
        try await play(trackURIs: trackURIs, startMs: startMs, expecting: nil)
    }
    func play(trackURIs: [String], startMs: Int, expecting: ExpectedTrack?) async throws {
        guard let u = trackURIs.first else { return }
        calls.append("play"); plays.append(u); expectations.append(expecting)
        uri = relinks[u] ?? u; playing = true; base = startMs; anchor = nowBox.value
    }
    func pause() async throws { calls.append("pause"); base = position(); playing = false }
    func resume() async throws { calls.append("resume"); playing = true; anchor = nowBox.value }
    func seek(ms: Int) async throws { calls.append("seek"); base = ms; anchor = nowBox.value }
    func setVolume(_ percent: Int) async throws {}
    func playContext(_ u: String, shuffle: Bool) async throws {
        calls.append("context"); uri = "spotify:track:ctx1"; playing = true; base = 0; anchor = nowBox.value
    }
    func nextTrack() async throws { calls.append("nextTrack") }
    func previousTrack() async throws { calls.append("previousTrack") }
    func devices() async throws -> [Device] { otherWebCalls += 1; return [] }
    /// When set, `transferHere()` fails with it (after counting the request).
    var transferError: Error?
    func setTransferError(_ e: Error?) { transferError = e }
    func transferHere() async throws {
        otherWebCalls += 1; calls.append("transfer")
        if let transferError { throw transferError }
    }
    func sendToActiveDevice(_ command: ActiveDeviceCommand) async throws {
        otherWebCalls += 1; calls.append("active \(command)")
    }
}

struct LocalRig {
    let nowBox = NowBox()
    let engine: LocalScriptEngine
    let clock = ManualClock()
    let dir: URL
    let settings: Settings

    init() {
        engine = LocalScriptEngine(nowBox: nowBox)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ripdio-lp-\(UUID().uuidString)")
        settings = Settings(defaults: UserDefaults(suiteName: "ripdio-lp-\(UUID().uuidString)")!)
        var s = settings; s.autoPlay = false
    }

    @MainActor func make() -> PlaybackCoordinator {
        let clock = self.clock, nowBox = self.nowBox
        return PlaybackCoordinator(
            engine: engine, queueStore: QueueStore(directory: dir), playLog: PlayLog(directory: dir),
            settings: settings, localDeviceName: "RIPdio Mac",
            sleep: { await clock.sleep($0) }, now: { nowBox.value }, rng: SeededRNG(1))
    }

    /// Moves the clock on by the coordinator's own poll interval and polls, until `seconds` have passed.
    @MainActor func run(_ c: PlaybackCoordinator, seconds: Double) async {
        var left = seconds
        while left > 0 {
            let step = min(Double(c.pollInterval.components.seconds), left)
            nowBox.advance(step)
            left -= step
            await c.tick()
        }
    }

    /// `start()` (the launch probe), then waits until the poll loop has parked on the fake clock.
    @MainActor func launch(_ c: PlaybackCoordinator) async {
        c.start()
        for _ in 0..<5000 where await clock.durations.isEmpty { await Task.yield() }
    }
}

private func phone(playing: Bool = true) -> PlaybackState {
    PlaybackState(device: Device(id: "phone", name: "Phone", type: "Smartphone", isActive: true, volumePercent: 50),
                  isPlaying: playing, progressMs: 42_000,
                  item: Track(id: "p", name: "Phone song", uri: "spotify:track:P1", durationMs: 200_000, trackNumber: 1,
                              explicit: false, artists: [], album: nil, isPlayable: nil),
                  context: nil, shuffle: false, repeatMode: .off)
}

private func fullTrack(_ uri: String) -> Track {
    Track(id: uri, name: "Song \(uri)", uri: uri, durationMs: 240_000, trackNumber: 1, explicit: false,
          artists: [ArtistRef(id: "ar", name: "Artist", uri: "")],
          album: AlbumRef(id: "alb", name: "Album", uri: "spotify:album:alb", images: []), isPlayable: nil)
}

// MARK: - Tests

@MainActor
@Suite struct CoordinatorLocalPollingTests {
    @Test func localPlayingPollsEverySecond() async throws {
        let rig = LocalRig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 10)
        #expect(c.isPlaying)
        #expect(c.pollInterval == .seconds(1))
        c.togglePlay(); await c.actionTask?.value
        await c.tick()
        #expect(!c.isPlaying)
        #expect(c.pollInterval == .seconds(5))
    }

    @Test func backoffDoesNotStallLocalPolling() async throws {
        let rig = LocalRig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 3)
        c.pollBackoffUntil = rig.nowBox.value.addingTimeInterval(60)
        #expect(c.pollInterval == .seconds(1))
        let before = await rig.engine.stateReads
        await c.pollOnce()
        #expect(await rig.engine.stateReads == before + 1)
    }

    @Test func trackEndAdvancesWithLocalState() async throws {
        let rig = LocalRig(); let c = rig.make()
        await rig.engine.setEndShapes([.nextTrack])
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 239)
        #expect(c.progressMs == 239_000)   // durationMs - 1_000
        await rig.run(c, seconds: 1)
        #expect(await rig.engine.plays == ["spotify:track:A1", "spotify:track:A2"])
        #expect(c.queue.currentTrackURI == "spotify:track:A2")
        #expect(await rig.engine.remoteReads == 0)
    }

    @Test func takeoverInSpotifyAppSuspends() async throws {
        let rig = LocalRig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 30)
        let queueBefore = c.queue
        await rig.engine.externalPick("spotify:track:Other")
        await rig.run(c, seconds: 1)
        #expect(c.suspended)
        #expect(c.queue == queueBefore)
        #expect(await rig.engine.plays.count == 1)
    }

    @Test func unexpectedLocalStopProbesRemote() async throws {
        let rig = LocalRig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 10)
        await rig.engine.externalPause()
        await rig.run(c, seconds: 1)
        #expect(!c.isPlaying)
        #expect(await rig.engine.remoteReads == 0)
        #expect(c.pollInterval == .seconds(3))   // wakes for the probe, not the 5 s idle poll
        await rig.engine.setRemote(phone())
        await rig.run(c, seconds: 3)
        #expect(await rig.engine.remoteReads == 1)
        #expect(c.mode == .remote(deviceName: "Phone"))
        #expect(c.nowPlaying?.uri == "spotify:track:P1")
    }

    @Test func unexpectedStopProbesOnceOnly() async throws {
        let rig = LocalRig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 10)
        await rig.engine.externalPause()
        await rig.run(c, seconds: 600)
        #expect(await rig.engine.remoteReads == 1)
        #expect(c.mode == .local)
    }

    @Test func ownPauseDoesNotProbe() async throws {
        let rig = LocalRig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 10)
        c.togglePlay(); await c.actionTask?.value
        await rig.run(c, seconds: 30)
        #expect(!c.isPlaying)
        #expect(await rig.engine.remoteReads == 0)
    }

    @Test(arguments: [LocalEndShape.pausedAtZero, .stopped])
    func trackEndIsNotUnexpectedStop(_ shape: LocalEndShape) async throws {
        let rig = LocalRig(); let c = rig.make()
        await rig.engine.setEndShapes([shape])
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 245)
        #expect(await rig.engine.plays == ["spotify:track:A1", "spotify:track:A2"])
        #expect(await rig.engine.remoteReads == 0)
    }

    @Test func remotePollsOnlyWhileActive() async throws {
        let rig = LocalRig(); let c = rig.make()
        await rig.engine.setRemote(phone())
        await rig.launch(c)
        #expect(await rig.engine.remoteReads == 1)   // the launch probe
        #expect(c.mode == .remote(deviceName: "Phone"))
        c.setAppActive(false)
        await rig.run(c, seconds: 600)
        #expect(await rig.engine.remoteReads == 1)
        c.setAppActive(true); await c.actionTask?.value
        #expect(await rig.engine.remoteReads == 2)
        await rig.run(c, seconds: 60)
        #expect(await rig.engine.remoteReads == 3)
        await rig.run(c, seconds: 60)
        #expect(await rig.engine.remoteReads == 4)
        c.stop()
    }

    /// The "1 h phone in charge" budget: about 60 requests an hour with RIPdio in front, none
    /// with it in the background.
    @Test func hourOfPhoneInChargeCostsSixtyActiveNoneInBackground() async throws {
        let rig = LocalRig(); let c = rig.make()
        await rig.engine.setRemote(phone())
        await rig.launch(c)
        await rig.run(c, seconds: 3_600)
        let activeHour = await rig.engine.remoteReads
        #expect(activeHour == 61)   // the launch probe, then one a minute
        c.setAppActive(false)
        await rig.run(c, seconds: 3_600)
        #expect(await rig.engine.remoteReads == activeHour)
        #expect(await rig.engine.otherWebCalls == 0)
        c.stop()
    }

    @Test func phoneStoppingReturnsToLocal() async throws {
        let rig = LocalRig(); let c = rig.make()
        await rig.engine.setRemote(phone())
        await rig.launch(c)
        #expect(c.mode == .remote(deviceName: "Phone"))
        await rig.engine.setRemote(nil)
        await rig.run(c, seconds: 60)
        #expect(c.mode == .local)
        c.stop()
    }

    @Test func activationWhileLocalPlayingSendsNothing() async throws {
        let rig = LocalRig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 5)
        c.setAppActive(false)
        c.setAppActive(true); await c.actionTask?.value
        #expect(await rig.engine.remoteReads == 0)
    }

    /// A probe naming this Mac (Spotify's device for it, by name) keeps RIPdio local.
    @Test func launchProbeRecognisesThisMac() async throws {
        let rig = LocalRig(); let c = rig.make()
        await rig.engine.setRemote(PlaybackState(
            device: Device(id: "connect-mac", name: "RIPdio Mac", type: "Computer", isActive: true, volumePercent: 50),
            isPlaying: true, progressMs: 1_000, item: nil, context: nil, shuffle: false, repeatMode: .off))
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.launch(c)
        await rig.run(c, seconds: 10)
        #expect(await rig.engine.remoteReads == 1)
        #expect(c.mode == .local)
        #expect(c.isPlaying)
        c.stop()
    }

    /// Reference day: 150 songs of 4 minutes (10 hours), both track-end shapes. One Web API
    /// request in all, the launch probe.
    @Test func simulatedDayOfLocalPlayMakesOneRemoteCall() async throws {
        let rig = LocalRig(); let c = rig.make()
        await rig.engine.setEndShapes([.pausedAtZero, .nextTrack])
        for i in 0..<15 { c.play(album("Alb\(i)x", 10), gesture: .later) }
        await c.actionTask?.value
        await rig.launch(c)
        var guardTicks = 0
        while await rig.engine.plays.count < 150, guardTicks < 50_000 {
            await rig.run(c, seconds: 60); guardTicks += 1
        }
        await rig.run(c, seconds: 300)   // the last song ends; the queue is empty
        #expect(await rig.engine.plays.count == 150)
        #expect(Set(await rig.engine.plays).count == 150)
        #expect(!c.suspended)
        #expect(await rig.engine.remoteReads == 1)
        #expect(await rig.engine.otherWebCalls == 0)
        c.stop()
    }

    @Test func contextSkipUsesLocalNextTrack() async throws {
        let rig = LocalRig(); let c = rig.make()
        c.playContext(uri: "spotify:playlist:p1", shuffle: false); await c.actionTask?.value
        c.next(); await c.actionTask?.value
        c.previous(); await c.actionTask?.value
        let calls = await rig.engine.calls
        #expect(calls.contains("nextTrack"))
        #expect(calls.contains("previousTrack"))
        #expect(!calls.contains { $0.hasPrefix("active") })
        #expect(await rig.engine.otherWebCalls == 0)
    }

    @Test func nowPlayingUsesTrackLookup() async throws {
        let rig = LocalRig(); let c = rig.make()
        c.trackLookup = { fullTrack($0) }
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 1)
        #expect(c.nowPlaying?.album?.id == "alb")
    }

    /// Album-track listings carry no album: such a lookup must not take the album (the blur's
    /// key) away from what the Spotify app reports.
    @Test func albumlessLookupKeepsTheAppsAlbum() async throws {
        let rig = LocalRig(); let c = rig.make()
        c.trackLookup = { uri in
            Track(id: uri, name: "Song \(uri)", uri: uri, durationMs: 240_000, trackNumber: 1, explicit: false,
                  artists: [ArtistRef(id: "ar", name: "Artist", uri: "")], album: nil, isPlayable: nil)
        }
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 1)
        #expect(c.nowPlaying?.album?.name == "Album")
        // Still good for naming the play.
        #expect(await rig.engine.expectations.first??.durationMs == 240_000)
    }

    // MARK: Controller carry-overs

    /// Every play names the song (and its catalog length), not only a replay.
    @Test func everyPlaySuppliesExpectedTrack() async throws {
        let rig = LocalRig(); let c = rig.make()
        c.trackLookup = { fullTrack($0) }
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        c.next(); await c.actionTask?.value
        let expected = await rig.engine.expectations
        #expect(expected == [ExpectedTrack(name: "Song spotify:track:A1", artist: "Artist", durationMs: 240_000),
                             ExpectedTrack(name: "Song spotify:track:A2", artist: "Artist", durationMs: 240_000)])
    }

    /// Spotify played a region-relinked copy under another URI: the coordinator adopts it, so
    /// polls neither suspend nor skip, and the track end still advances.
    @Test func relinkedSongIsAdoptedAsTheSentSong() async throws {
        let rig = LocalRig(); let c = rig.make()
        c.trackLookup = { $0.hasPrefix("spotify:track:A") && !$0.hasSuffix("-relinked") ? fullTrack($0) : nil }
        await rig.engine.setRelink("spotify:track:A1", to: "spotify:track:A1-relinked", name: "Song spotify:track:A1")
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        await rig.run(c, seconds: 30)
        #expect(!c.suspended)
        #expect(c.sentURI == "spotify:track:A1-relinked")
        #expect(c.nowPlaying?.album?.id == "alb")   // still the queue's song details
        await rig.run(c, seconds: 215)
        #expect(await rig.engine.plays == ["spotify:track:A1", "spotify:track:A2"])
        #expect(!c.suspended)
        #expect(await rig.engine.remoteReads == 0)
    }
    // MARK: Play while another device is in charge (I3)

    /// The last probe saw the phone in charge: playing from RIPdio first moves playback to this
    /// Mac over Connect, then plays the song over AppleScript as usual.
    @Test func playWhilePhoneInChargeTransfersFirst() async throws {
        let rig = LocalRig(); let c = rig.make()
        await rig.engine.setRemote(phone())
        await rig.launch(c)
        #expect(c.mode == .remote(deviceName: "Phone"))
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        #expect(await rig.engine.calls == ["transfer", "play"])
        #expect(await rig.engine.plays == ["spotify:track:A1"])
        #expect(await rig.engine.otherWebCalls == 1)
        #expect(c.mode == .local)
        #expect(c.isPlaying)
        c.stop()
    }

    /// A failed transfer sends no play: RIPdio stays the phone's remote and says why.
    @Test func failedTransferStaysRemote() async throws {
        let rig = LocalRig(); let c = rig.make()
        await rig.engine.setRemote(phone())
        await rig.launch(c)
        await rig.engine.setTransferError(SpotifyError.server(500))
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        #expect(await rig.engine.plays.isEmpty)
        #expect(c.mode == .remote(deviceName: "Phone"))
        #expect(c.lastError != nil)
        #expect(c.sentURI == nil)
        c.stop()
    }

    /// A transfer answering "not found" is not an unplayable song: the queue doesn't skip.
    @Test func transferNotFoundDoesNotSkipSongs() async throws {
        let rig = LocalRig(); let c = rig.make()
        await rig.engine.setRemote(phone())
        await rig.launch(c)
        await rig.engine.setTransferError(SpotifyError.notFound)
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        #expect(c.queue.currentTrackURI == "spotify:track:A1")
        #expect(await rig.engine.calls == ["transfer"])
        #expect(c.mode == .remote(deviceName: "Phone"))
        c.stop()
    }

    /// Local mode never transfers: playing stays free.
    @Test func localPlayNeverTransfers() async throws {
        let rig = LocalRig(); let c = rig.make()
        c.play(album("A", 3), gesture: .plain); await c.actionTask?.value
        c.next(); await c.actionTask?.value
        #expect(await rig.engine.calls == ["play", "play"])
        #expect(await rig.engine.otherWebCalls == 0)
    }

    /// "Play here instead" transfers once, not twice.
    @Test func playHereInsteadTransfersOnce() async throws {
        let rig = LocalRig(); let c = rig.make()
        await rig.engine.setRemote(phone())
        await rig.launch(c)
        await c.playHereInsteadNow()
        #expect(await rig.engine.calls.filter { $0 == "transfer" }.count == 1)
        #expect(c.mode == .local)
        c.stop()
    }
    /// An unreadable playlist started while the phone is in charge moves playback here first too.
    @Test func playContextWhilePhoneInChargeTransfersFirst() async throws {
        let rig = LocalRig(); let c = rig.make()
        await rig.engine.setRemote(phone())
        await rig.launch(c)
        c.playContext(uri: "spotify:playlist:x", shuffle: false); await c.actionTask?.value
        #expect(await rig.engine.calls == ["transfer", "context"])
        #expect(c.mode == .local)
        c.stop()
    }

    @Test func playContextFailedTransferSendsNoContext() async throws {
        let rig = LocalRig(); let c = rig.make()
        await rig.engine.setRemote(phone())
        await rig.launch(c)
        await rig.engine.setTransferError(SpotifyError.server(500))
        c.playContext(uri: "spotify:playlist:x", shuffle: false); await c.actionTask?.value
        #expect(await rig.engine.calls == ["transfer"])
        #expect(c.mode == .remote(deviceName: "Phone"))
        #expect(c.contextURI == nil)
        #expect(c.lastError != nil)
        c.stop()
    }
}
