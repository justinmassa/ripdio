import Foundation
import Testing
@testable import RIPdioKit

/// Review round: a just-launched Spotify, duration units, relinked songs, the compiled-script
/// cache and plain error copy. Fakes only: no Apple Event is ever sent.
@Suite struct AppleScriptEngineReadinessTests {
    private let local = Device(id: AppleScriptEngine.localDeviceID, name: "Test MacBook",
                               type: "Computer", isActive: true, volumePercent: nil)

    // MARK: Just-launched Spotify

    /// The process shows up before it answers: state reads fail a few times, then succeed;
    /// only then is permission asked and `play track` sent.
    @Test func slowToReadySpotifyPlaysOnceItAnswers() async throws {
        let runner = FakeScriptRunner(running: false)
        let launcher = ScriptLauncher(runner, runningAfterChecks: 1, unreadyProbes: 4)
        let log = EngineSleepLog()
        try await scriptEngine(runner, launcher, log).play(trackURIs: ["spotify:track:a"], startMs: 0)
        let events = runner.events
        // Already allowed: the engine's own check (no prompt) is the last permission event.
        let ask = try #require(events.lastIndex(of: "permission false"))
        let firstSend = try #require(events.firstIndex(of: "run"))
        // Five readiness reads (four fail), all before the question and the first send.
        #expect(events[..<ask].filter { $0 == "state" }.count == 5)
        #expect(ask < firstSend)
        #expect(runner.commands == [SpotifyScript.playTrack("spotify:track:a")])
        #expect(log.durations.prefix(4).allSatisfy { $0 == .milliseconds(250) })
    }

    /// First run: no prompt answered yet, so readiness is asked of macOS without a script.
    @Test func firstRunWaitsWithoutSendingAScript() async throws {
        let runner = FakeScriptRunner(running: false)
        runner.setSilentPermission(.notDetermined)
        let launcher = ScriptLauncher(runner, runningAfterChecks: 1, unreadyProbes: 3)
        try await scriptEngine(runner, launcher).play(trackURIs: ["spotify:track:a"], startMs: 0)
        let events = runner.events
        let ask = try #require(events.firstIndex(of: "permission true"))
        #expect(events[..<ask].filter { $0 == "accepts?" }.count == 4)
        #expect(!events[..<ask].contains("state"))
        #expect(!events[..<ask].contains("run"))
    }

    @Test func neverReadySpotifyIsDeviceNotFound() async throws {
        let runner = FakeScriptRunner(running: false)
        let launcher = ScriptLauncher(runner, runningAfterChecks: 1, unreadyProbes: 10_000)
        let log = EngineSleepLog()
        await #expect(throws: PlaybackEngineError.deviceNotFound(waitedSeconds: 10)) {
            try await scriptEngine(runner, launcher, log).play(trackURIs: ["spotify:track:a"], startMs: 0)
        }
        #expect(runner.commands.isEmpty)
        #expect(!runner.permissionAsks.contains(true))
        #expect(log.durations.count == 40)
    }

    @Test func errorOnFirstSendIsToleratedAndResent() async throws {
        let runner = FakeScriptRunner()
        let sends = Counter()
        runner.setError { source in
            source == SpotifyScript.playTrack("spotify:track:a") && sends.next() == 1 ? .timedOut : nil
        }
        try await scriptEngine(runner).play(trackURIs: ["spotify:track:a"], startMs: 0)
        #expect(runner.commands.count == 2)
    }

    /// Spotify never took either send: a device problem, not an unplayable song.
    @Test func bothSendsFailingIsDeviceNotFound() async throws {
        let runner = FakeScriptRunner()
        runner.setError { $0 == SpotifyScript.playTrack("spotify:track:a") ? .timedOut : nil }
        runner.setStateOutput { _ in "paused|0|spotify:track:old|S|A|B|200000|" }
        await #expect(throws: PlaybackEngineError.deviceNotFound(waitedSeconds: 10)) {
            try await scriptEngine(runner).play(trackURIs: ["spotify:track:a"], startMs: 0)
        }
        #expect(runner.commands.count == 2)
    }

    @Test func notPermittedOnSendIsNotTolerated() async throws {
        let runner = FakeScriptRunner()
        runner.setError { $0 == SpotifyScript.playTrack("spotify:track:a") ? .notPermitted : nil }
        await #expect(throws: SpotifyScriptError.notPermitted) {
            try await scriptEngine(runner).play(trackURIs: ["spotify:track:a"], startMs: 0)
        }
        #expect(runner.commands.count == 1)
    }

    // MARK: Duration units

    @Test func durationFixturesInBothUnits() throws {
        func ms(_ field: String, inMs: Bool = false) -> Int? {
            SpotifyScript.parseState("playing|0|spotify:track:a|S|A|B|\(field)|", device: local,
                                     durationsInMs: inMs)?.item?.durationMs
        }
        #expect(ms("245") == 245_000)          // seconds, as documented
        #expect(ms("20") == 20_000)            // a 20 s song in seconds
        #expect(ms("245000") == 245_000)       // ms, unmistakable
        #expect(ms("20000", inMs: true) == 20_000)  // a 20 s song once ms has been seen
    }

    /// Once one ms-only value has been seen, a 20 s song's 20000 reads as 20 s, not 5.5 hours.
    @Test func millisecondsStickForTheSession() async throws {
        let runner = FakeScriptRunner()
        let e = scriptEngine(runner)
        runner.setStateOutput { _ in "playing|0|spotify:track:a|S|A|B|245000|" }
        #expect(try await e.state()?.item?.durationMs == 245_000)
        runner.setStateOutput { _ in "playing|0|spotify:track:b|S|A|B|20000|" }
        #expect(try await e.state()?.item?.durationMs == 20_000)
    }

    @Test func secondsStayIntactWithoutMsEvidence() async throws {
        let runner = FakeScriptRunner()
        runner.setStateOutput { _ in "playing|0|spotify:track:b|S|A|B|20|" }
        #expect(try await scriptEngine(runner).state()?.item?.durationMs == 20_000)
    }

    /// The unit is settled on the first read of a song whose catalog length is known: a 20 s
    /// first song reported as 20000 is 20 s, not 5.5 hours.
    @Test func firstReadSettlesMsAgainstTheCatalogLength() async throws {
        let runner = FakeScriptRunner()
        runner.setStateOutput { played in "playing|0|\(played ?? "")|S|A|B|20000|" }
        let e = scriptEngine(runner)
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0,
                         expecting: ExpectedTrack(name: "S", artist: "A", durationMs: 20_000))
        #expect(try await e.state()?.item?.durationMs == 20_000)
        // Settled for the session: a later song with no known length is read as ms too.
        runner.setStateOutput { _ in "playing|0|spotify:track:b|S|A|B|30000|" }
        #expect(try await e.state()?.item?.durationMs == 30_000)
    }

    @Test func firstReadSettlesSecondsAgainstTheCatalogLength() async throws {
        let runner = FakeScriptRunner()
        runner.setStateOutput { played in "playing|0|\(played ?? "")|S|A|B|245|" }
        let e = scriptEngine(runner)
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0,
                         expecting: ExpectedTrack(name: "S", artist: "A", durationMs: 245_000))
        #expect(try await e.state()?.item?.durationMs == 245_000)
        runner.setStateOutput { _ in "playing|0|spotify:track:b|S|A|B|20|" }
        #expect(try await e.state()?.item?.durationMs == 20_000)
    }

    /// A catalog length that fits neither unit settles nothing; the >36,000 rule still applies.
    @Test func catalogLengthThatFitsNeitherUnitFallsBack() async throws {
        let runner = FakeScriptRunner()
        runner.setStateOutput { played in "playing|0|\(played ?? "")|S|A|B|20000|" }
        let e = scriptEngine(runner)
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0,
                         expecting: ExpectedTrack(name: "S", artist: "A", durationMs: 90_000))
        #expect(try await e.state()?.item?.durationMs == 20_000_000)
    }

    // MARK: Relinked songs

    @Test func relinkedSongIsAcceptedByNameAndArtist() async throws {
        let runner = FakeScriptRunner()
        runner.setStateOutput { _ in "playing|0|spotify:track:relinked|Song Title|The Artist, Guest|B|200000|" }
        let log = EngineSleepLog()
        try await scriptEngine(runner, nil, log).play(
            trackURIs: ["spotify:track:a"], startMs: 30_000,
            expecting: ExpectedTrack(name: "song title", artist: "The Artist"))
        // Only after both attempts: two sends, the full wait, then the seek.
        #expect(runner.commands == [SpotifyScript.playTrack("spotify:track:a"),
                                    SpotifyScript.playTrack("spotify:track:a"), SpotifyScript.seek(seconds: 30)])
        #expect(log.durations.count == 24)
    }

    @Test func differentSongIsStillNotFound() async throws {
        let runner = FakeScriptRunner()
        // Spotify moves off the song it had, to one that isn't the sent song or a relink of it.
        runner.setStateOutput { _ in
            runner.commands.isEmpty ? "playing|80|spotify:track:old|Old|Someone|B|200000|"
                : "playing|0|spotify:track:other|Another Song|The Artist|B|200000|"
        }
        await #expect(throws: SpotifyError.notFound) {
            try await scriptEngine(runner).play(trackURIs: ["spotify:track:a"], startMs: 0,
                                                expecting: ExpectedTrack(name: "Song Title", artist: "The Artist"))
        }
    }

    @Test func selectingEngineForwardsTheExpectedSong() async throws {
        let runner = FakeScriptRunner()
        runner.setStateOutput { _ in "playing|0|spotify:track:relinked|Song|Artist|B|200000|" }
        let api = FakePlayerAPI(deviceLists: [[]])
        let connect = ConnectEngine(api: api, launcher: FakeLauncher(), localDeviceName: "Test MacBook", sleep: { _ in })
        let e = SelectingEngine(local: scriptEngine(runner), connect: connect)
        try await e.play(trackURIs: ["spotify:track:a"], startMs: 0, expecting: ExpectedTrack(name: "Song", artist: "Artist"))
        // This Mac isn't visible over Connect: one lookup, then the AppleScript play accepts the relink.
        #expect(await api.devicesCalls == 1)
        #expect(await api.playCalls.isEmpty)
    }

    // MARK: Compiled-script cache

    @Test func onlyFixedScriptsAreCacheable() {
        #expect(SpotifyScript.fixed == [SpotifyScript.state, SpotifyScript.play, SpotifyScript.pause,
                                        SpotifyScript.next, SpotifyScript.previous, SpotifyScript.repeatOff])
        #expect(!SpotifyScript.fixed.contains(SpotifyScript.playTrack("spotify:track:a")))
        #expect(!SpotifyScript.fixed.contains(SpotifyScript.seek(seconds: 1)))
        #expect(!SpotifyScript.fixed.contains(SpotifyScript.volume(5)))
    }

    // MARK: Plain errors

    @Test func scriptErrorsHavePlainCopy() {
        let generic = UserFacingError(message: "Something went wrong talking to Spotify.").message
        for e in [SpotifyScriptError.timedOut, .notRunning, .notPermitted, .failed(code: -1708)] {
            let m = UserFacingError(e).message
            #expect(m != generic)
            #expect(!m.isEmpty)
        }
    }

    @Test func transportOnQuitSpotifyIsNoActiveDevice() async throws {
        let quit = FakeScriptRunner(running: false)
        let e = scriptEngine(quit)
        await #expect(throws: SpotifyError.noActiveDevice) { try await e.seek(ms: 1_000) }
        await #expect(throws: SpotifyError.noActiveDevice) { try await e.nextTrack() }
        await #expect(throws: SpotifyError.noActiveDevice) { try await e.previousTrack() }
        #expect(quit.sources.isEmpty)

        // Quit between the check and the send.
        let racing = FakeScriptRunner()
        racing.setError { $0 == SpotifyScript.state ? nil : .notRunning }
        let r = scriptEngine(racing)
        await #expect(throws: SpotifyError.noActiveDevice) { try await r.seek(ms: 1_000) }
        await #expect(throws: SpotifyError.noActiveDevice) { try await r.nextTrack() }
        await #expect(throws: SpotifyError.noActiveDevice) { try await r.previousTrack() }
    }
}
