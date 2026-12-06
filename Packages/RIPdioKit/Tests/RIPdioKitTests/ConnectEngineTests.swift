import Foundation
import Testing
@testable import RIPdioKit

private func device(_ id: String?, _ name: String, _ type: String = "Computer") -> Device {
    Device(id: id, name: name, type: type, isActive: false, volumePercent: nil)
}

final class FakeLauncher: SpotifyAppLaunching, @unchecked Sendable {
    var installed = true
    private(set) var launches = 0
    func isInstalled() -> Bool { installed }
    func launchHidden() async throws { launches += 1 }
}

final class EngineSleepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _durations: [Duration] = []
    var durations: [Duration] { lock.withLock { _durations } }
    func add(_ d: Duration) { lock.withLock { _durations.append(d) } }
}

actor FakePlayerAPI: SpotifyPlayerAPI {
    /// Each call to `devices()` pops the next list; the last one repeats.
    var deviceLists: [[Device]]
    var devicesCalls = 0
    var playCalls: [(deviceID: String?, contextURI: String?, offsetURI: String?, uris: [String]?, positionMs: Int?)] = []
    var transfers: [(String, Bool)] = []
    var playErrors: [SpotifyError] = []
    var calls: [String] = []

    init(deviceLists: [[Device]]) { self.deviceLists = deviceLists }

    func setPlayErrors(_ e: [SpotifyError]) { playErrors = e }
    /// Errors thrown, in order, by pause, resume, seek and volume.
    var transportErrors: [SpotifyError] = []
    func setTransportErrors(_ e: [SpotifyError]) { transportErrors = e }
    private func transport(_ name: String, _ deviceID: String?) throws {
        calls.append(deviceID.map { "\(name) @\($0)" } ?? name)
        if !transportErrors.isEmpty { throw transportErrors.removeFirst() }
    }

    func devices() async throws -> [Device] {
        devicesCalls += 1
        return deviceLists.count > 1 ? deviceLists.removeFirst() : (deviceLists.first ?? [])
    }
    func playbackState() async throws -> PlaybackState? { calls.append("state"); return nil }
    func transfer(to deviceID: String, play: Bool) async throws { transfers.append((deviceID, play)) }
    func play(deviceID: String?, contextURI: String?, offsetURI: String?,
              uris: [String]?, positionMs: Int?) async throws {
        playCalls.append((deviceID, contextURI, offsetURI, uris, positionMs))
        if !playErrors.isEmpty { throw playErrors.removeFirst() }
    }
    func pause(deviceID: String?) async throws { try transport("pause", deviceID) }
    func resume(deviceID: String?) async throws { try transport("resume", deviceID) }
    func seek(ms: Int, deviceID: String?) async throws { try transport("seek \(ms)", deviceID) }
    func volume(percent: Int, deviceID: String?) async throws { try transport("volume \(percent)", deviceID) }
    func next() async throws { try transport("next", nil) }
    func previous() async throws { try transport("previous", nil) }
    func setShuffle(_ on: Bool) async throws { try transport("shuffle \(on)", nil) }
}

@Suite struct ConnectEngineTests {
    let mac = device("mac1", "Test MacBook")

    /// A playlist RIPdio can't read is played whole on this Mac; shuffle starts on a random song.
    @Test func playContextPlaysTheWholePlaylistOnThisMac() async throws {
        let api = FakePlayerAPI(deviceLists: [[mac]])
        let e = engine(api)
        try await e.playContext("spotify:playlist:p1", shuffle: true)
        let play = try #require(await api.playCalls.first)
        #expect(play.deviceID == "mac1")
        #expect(play.contextURI == "spotify:playlist:p1")
        #expect(play.uris == nil)
        #expect(await api.calls == ["shuffle true", "next"])
    }

    private func engine(_ api: FakePlayerAPI, _ launcher: FakeLauncher = FakeLauncher(),
                        _ log: EngineSleepLog = EngineSleepLog()) -> ConnectEngine {
        ConnectEngine(api: api, launcher: launcher, localDeviceName: "Test MacBook",
                      sleep: { log.add($0) })
    }

    @Test func prepareReturnsLocalDeviceWithoutLaunchingWhenPresent() async throws {
        let api = FakePlayerAPI(deviceLists: [[device("ph", "iPhone", "Smartphone"), mac]])
        let launcher = FakeLauncher()
        let d = try await engine(api, launcher).prepare()
        #expect(d.id == "mac1")
        #expect(launcher.launches == 0)
    }

    @Test func prepareLaunchesHiddenAndPollsEverySecond() async throws {
        let api = FakePlayerAPI(deviceLists: [[], [], [mac]])
        let launcher = FakeLauncher()
        let log = EngineSleepLog()
        let d = try await engine(api, launcher, log).prepare()
        #expect(d.id == "mac1")
        #expect(launcher.launches == 1)
        #expect(log.durations == [.seconds(1), .seconds(1)])
    }

    @Test func nonMatchingComputerNotSelectedBeforeLaunching() async throws {
        let other = device("c9", "Some Computer", "Computer")
        let api = FakePlayerAPI(deviceLists: [[other], [other], [mac]])
        let launcher = FakeLauncher()
        let d = try await engine(api, launcher).prepare()
        #expect(d.id == "mac1")
        #expect(launcher.launches == 1)
    }

    @Test func fallsBackToComputerOnlyAfterWait() async throws {
        let other = device("c9", "Some Computer", "Computer")
        let api = FakePlayerAPI(deviceLists: [[other]])
        let launcher = FakeLauncher()
        let log = EngineSleepLog()
        let d = try await engine(api, launcher, log).prepare()
        #expect(d.id == "c9")
        #expect(launcher.launches == 1)
        #expect(log.durations.count == 10)
    }

    @Test func webPlayerNeverSelected() async throws {
        let web = device("w1", "Web Player (Chrome)", "Computer")
        let api = FakePlayerAPI(deviceLists: [[web]])
        await #expect(throws: PlaybackEngineError.deviceNotFound(waitedSeconds: 10)) {
            _ = try await engine(api).prepare()
        }
    }

    @Test func throwsDeviceNotFoundAfterTenSeconds() async throws {
        let api = FakePlayerAPI(deviceLists: [[]])
        let log = EngineSleepLog()
        await #expect(throws: PlaybackEngineError.deviceNotFound(waitedSeconds: 10)) {
            _ = try await engine(api, FakeLauncher(), log).prepare()
        }
        #expect(log.durations.count == 10)
    }

    @Test func throwsWhenSpotifyNotInstalled() async throws {
        let api = FakePlayerAPI(deviceLists: [[]])
        let launcher = FakeLauncher()
        launcher.installed = false
        await #expect(throws: PlaybackEngineError.spotifyNotInstalled) {
            _ = try await engine(api, launcher).prepare()
        }
        #expect(launcher.launches == 0)
    }

    @Test func playPassesDeviceIDAndUrisNeverContext() async throws {
        let api = FakePlayerAPI(deviceLists: [[mac]])
        let e = engine(api)
        _ = try await e.prepare()
        try await e.play(trackURIs: ["spotify:track:a", "spotify:track:b"], startMs: 1500)
        let call = await api.playCalls[0]
        #expect(call.deviceID == "mac1")
        #expect(call.uris == ["spotify:track:a", "spotify:track:b"])
        #expect(call.contextURI == nil)
        #expect(call.offsetURI == nil)
        #expect(call.positionMs == 1500)
    }

    @Test func playPreparesLazilyWhenNotPrepared() async throws {
        let api = FakePlayerAPI(deviceLists: [[mac]])
        try await engine(api).play(trackURIs: ["spotify:track:a"], startMs: 0)
        let calls = await api.playCalls
        #expect(calls[0].deviceID == "mac1")
    }

    @Test(arguments: [SpotifyError.noActiveDevice, SpotifyError.notFound])
    func staleDeviceRetriesOnceWithNewDeviceID(error: SpotifyError) async throws {
        let newMac = device("mac2", "Test MacBook")
        let api = FakePlayerAPI(deviceLists: [[mac], [newMac]])
        await api.setPlayErrors([error])
        let e = engine(api)
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        let calls = await api.playCalls
        #expect(calls.map(\.deviceID) == ["mac1", "mac2"])
        let d = await api.devicesCalls
        #expect(d == 2)
    }

    @Test func noActiveDeviceTwiceThrows() async throws {
        let api = FakePlayerAPI(deviceLists: [[mac]])
        await api.setPlayErrors([.noActiveDevice, .noActiveDevice])
        let e = engine(api)
        await #expect(throws: SpotifyError.noActiveDevice) {
            try await e.play(trackURIs: ["spotify:track:a"], startMs: 0)
        }
        let n = await api.playCalls.count
        #expect(n == 2)
    }

    @Test func transferHereTransfersWithPlayTrue() async throws {
        let api = FakePlayerAPI(deviceLists: [[mac]])
        try await engine(api).transferHere()
        let t = await api.transfers
        #expect(t.count == 1 && t[0].0 == "mac1" && t[0].1 == true)
    }

    @Test func transportCallsForwardToAPI() async throws {
        let api = FakePlayerAPI(deviceLists: [[mac]])
        let e = engine(api)
        try await e.pause(); try await e.resume(); try await e.seek(ms: 42); try await e.setVolume(30)
        _ = try await e.state()
        let log = await api.calls
        #expect(log == ["pause @mac1", "resume @mac1", "seek 42 @mac1", "volume 30 @mac1", "state"])
    }

    // MARK: final fix wave

    /// I1: Spotify went idle or quit; resume re-prepares (relaunching it hidden) and retries once.
    @Test(arguments: [SpotifyError.noActiveDevice, SpotifyError.notFound])
    func resumeOnStaleDeviceRepreparesAndRetries(error: SpotifyError) async throws {
        let newMac = device("mac2", "Test MacBook")
        let api = FakePlayerAPI(deviceLists: [[mac], [], [newMac]])
        let launcher = FakeLauncher()
        let e = engine(api, launcher)
        _ = try await e.prepare()
        await api.setTransportErrors([error])
        try await e.resume()
        #expect(await api.calls == ["resume @mac1", "resume @mac2"])
        #expect(launcher.launches == 1)
    }

    @Test func pauseSeekVolumeRetryOnceOnNoActiveDevice() async throws {
        let api = FakePlayerAPI(deviceLists: [[mac]])
        let e = engine(api)
        await api.setTransportErrors([.noActiveDevice])
        try await e.pause()
        await api.setTransportErrors([.notFound])
        try await e.seek(ms: 5)
        await api.setTransportErrors([.noActiveDevice])
        try await e.setVolume(40)
        #expect(await api.calls == ["pause @mac1", "pause @mac1", "seek 5 @mac1", "seek 5 @mac1",
                                    "volume 40 @mac1", "volume 40 @mac1"])
    }

    @Test func resumeFailingTwiceThrows() async throws {
        let api = FakePlayerAPI(deviceLists: [[mac]])
        let e = engine(api)
        await api.setTransportErrors([.noActiveDevice, .noActiveDevice])
        await #expect(throws: SpotifyError.noActiveDevice) { try await e.resume() }
    }

    /// Remote mode drives whichever device is active (no device ID).
    @Test func activeDeviceCommandsSendNoDeviceID() async throws {
        let api = FakePlayerAPI(deviceLists: [[mac]])
        let e = engine(api)
        try await e.sendToActiveDevice(.pause)
        try await e.sendToActiveDevice(.resume)
        try await e.sendToActiveDevice(.seek(ms: 9))
        #expect(await api.calls == ["pause", "resume", "seek 9"])
    }

    /// I4: the engine reports the device it prepared, even when picked by type (name mismatch).
    @Test func preparedDeviceIDIsReportedForTypeFallback() async throws {
        let other = device("mbp", "MacBook Pro (2)")
        let api = FakePlayerAPI(deviceLists: [[other]])
        let e = engine(api)
        #expect(await e.preparedDeviceID() == nil)
        let d = try await e.prepare()
        #expect(d.id == "mbp")
        #expect(await e.preparedDeviceID() == "mbp")
    }
}
