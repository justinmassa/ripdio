import Foundation
import Testing
@testable import RIPdioKit

/// Records the volumes sent; `state()` answers whatever the test scripted, read locally (free)
/// or over the Web API as `local` says.
private actor VolumeEngine: PlaybackEngine {
    var sent: [Int] = []
    var next: PlaybackState?
    let local: Bool
    init(local: Bool) { self.local = local }
    func setNext(_ s: PlaybackState?) { next = s }

    func stateIsLocal() async -> Bool { local }
    func prepare() async throws -> Device { Device(id: "d", name: "RIPdio Mac", type: "Computer", isActive: true, volumePercent: nil) }
    func play(trackURIs: [String], startMs: Int) async throws {}
    func pause() async throws {}
    func resume() async throws {}
    func seek(ms: Int) async throws {}
    func setVolume(_ percent: Int) async throws { sent.append(percent) }
    func state() async throws -> PlaybackState? { next }
    func devices() async throws -> [Device] { [] }
    func transferHere() async throws {}
}

private func reading(volume: Int?, device name: String = "RIPdio Mac") -> PlaybackState {
    PlaybackState(device: Device(id: nil, name: name, type: "Computer", isActive: true, volumePercent: volume),
                  isPlaying: false, progressMs: 0, item: nil, context: nil, shuffle: false, repeatMode: .off)
}

@MainActor
@Suite struct VolumeSyncTests {
    private let local = Device(id: AppleScriptEngine.localDeviceID, name: "Test MacBook", type: "Computer",
                               isActive: true, volumePercent: nil)

    private func coordinator(_ engine: VolumeEngine, _ nowBox: NowBox) -> PlaybackCoordinator {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ripdio-vol-\(UUID().uuidString)")
        return PlaybackCoordinator(engine: engine, queueStore: QueueStore(directory: dir), playLog: PlayLog(directory: dir),
                                   settings: Settings(defaults: UserDefaults(suiteName: "ripdio-vol-\(UUID().uuidString)")!),
                                   localDeviceName: "RIPdio Mac", sleep: { _ in }, now: { nowBox.value },
                                   rng: SeededRNG(1))
    }

    // MARK: The AppleScript read

    @Test func stateScriptReadsTheVolumeInTheSameScript() {
        #expect(SpotifyScript.state.contains("sound volume"))
    }

    @Test func parsesTheVolumeField() throws {
        let line = "playing|12.5|spotify:track:abc|Song|Artist|Album|245|https://i.scdn.co/image/x|42"
        let s = try #require(SpotifyScript.parseState(line, device: local))
        #expect(s.device?.volumePercent == 42)
        #expect(s.device?.id == AppleScriptEngine.localDeviceID)
        #expect(s.item?.album?.images.first?.url == "https://i.scdn.co/image/x")
        #expect(s.item?.durationMs == 245_000)
    }

    @Test func eightFieldLineAndBadVolumeReadAsUnknown() throws {
        let old = try #require(SpotifyScript.parseState("paused|3|spotify:track:abc|S|A|B|245|", device: local))
        #expect(old.device?.volumePercent == nil)
        let bad = try #require(SpotifyScript.parseState("paused|3|spotify:track:abc|S|A|B|245||", device: local))
        #expect(bad.device?.volumePercent == nil)
        #expect(SpotifyScript.volume("paused|3|x|S|A|B|245||150") == 100)
        #expect(SpotifyScript.volume("paused|3|x|S|A|B|245||63,6") == 64)
    }

    @Test func stoppedLineWithVolumeIsStillNothingPlaying() {
        #expect(SpotifyScript.parseState("stopped|0|||||||55", device: local) == nil)
    }

    @Test func appleScriptEngineStateCarriesTheVolume() async throws {
        let runner = FakeScriptRunner()
        runner.setStateOutput { _ in "playing|1|spotify:track:a|S|A|B|200|art|33" }
        let s = try await scriptEngine(runner).state()
        #expect(s?.device?.volumePercent == 33)
    }

    // MARK: The coordinator

    @Test func followsAChangeMadeInTheSpotifyAppLocally() async {
        let engine = VolumeEngine(local: true), nowBox = NowBox()
        let c = coordinator(engine, nowBox)
        #expect(c.volumePercent == nil)
        await engine.setNext(reading(volume: 35))
        await c.tick()
        #expect(c.volumePercent == 35)
        await engine.setNext(reading(volume: 80))
        await c.tick()
        #expect(c.volumePercent == 80)
        #expect(await engine.sent.isEmpty)   // following never writes back
    }

    @Test func followsConnectsVolumePercentWithNoExtraRequest() async {
        let engine = VolumeEngine(local: false), nowBox = NowBox()
        let c = coordinator(engine, nowBox)
        await engine.setNext(reading(volume: 61))
        await c.tick()
        #expect(c.volumePercent == 61)
    }

    @Test func anotherDevicesVolumeIsNotShown() async {
        let engine = VolumeEngine(local: false), nowBox = NowBox()
        let c = coordinator(engine, nowBox)
        await engine.setNext(reading(volume: 40))
        await c.tick()
        await engine.setNext(reading(volume: 90, device: "Kitchen speaker"))
        await c.tick()
        #expect(c.volumePercent == 40)
    }

    @Test func aReadRightAfterTheUserSetsItDoesNotFightThem() async {
        let engine = VolumeEngine(local: true), nowBox = NowBox()
        let c = coordinator(engine, nowBox)
        await engine.setNext(reading(volume: 35))
        await c.tick()
        c.setVolume(80)
        #expect(c.volumePercent == 80)
        await c.volumeTask?.value
        #expect(await engine.sent == [80])
        // Spotify hasn't applied it yet: the stale 35 is ignored within the hold.
        nowBox.advance(0.5)
        await c.tick()
        #expect(c.volumePercent == 80)
        // After the hold, Spotify's own value counts again (a change in its app).
        nowBox.advance(0.6)
        await c.tick()
        #expect(c.volumePercent == 35)
    }

    @Test func setVolumeClampsAndSendsInOrder() async {
        let engine = VolumeEngine(local: true), nowBox = NowBox()
        let c = coordinator(engine, nowBox)
        c.setVolume(140)
        c.setVolume(20)
        c.setVolume(-5)
        await c.volumeTask?.value
        #expect(await engine.sent == [100, 20, 0])
        #expect(c.volumePercent == 0)
    }

    // MARK: Connect's /me/player

    @Test func meplayerVolumePercentDecodes() throws {
        let json = #"{"device":{"id":"m","name":"Mac","type":"Computer","is_active":true,"volume_percent":27},"is_playing":true,"progress_ms":1,"item":null,"shuffle_state":false,"repeat_state":"off"}"#
        let s = try SpotifyAPI.decoder.decode(PlaybackState.self, from: Data(json.utf8))
        #expect(s.device?.volumePercent == 27)
    }
}
