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
    func pause() async throws { calls.append("pause") }
    func resume() async throws { calls.append("resume") }
    func seek(ms: Int) async throws { calls.append("seek \(ms)") }
    func volume(percent: Int) async throws { calls.append("volume \(percent)") }
}

@Suite struct ConnectEngineTests {
    let mac = device("mac1", "Test MacBook")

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
        #expect(log == ["pause", "resume", "seek 42", "volume 30", "state"])
    }
}
