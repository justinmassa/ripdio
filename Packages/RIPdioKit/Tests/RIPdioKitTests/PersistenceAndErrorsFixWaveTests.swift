import Foundation
import Testing
@testable import RIPdioKit

private func tempDir() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("ripdio-fw-\(UUID().uuidString)")
}

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

private func files(_ dir: URL) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
}

// MARK: - I5 queue.json and playlog.json

@Suite struct QueuePersistenceTests {
    @Test func sameVersionFileWithNothingDroppedKeepsNoCopy() throws {
        let dir = tempDir()
        let store = QueueStore(directory: dir)
        var q = QueueModel()
        q.playNow(QueueItem(kind: .album(id: "a"), title: "A", trackURIs: ["spotify:track:a"]))
        try store.save(q)
        #expect(store.loadRecovering().notice == nil)
        #expect(!files(dir).contains { $0.hasPrefix("queue.kept-") })
    }

    @Test func headWrittenQueueStillLoads() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = QueueStore(directory: dir)
        try fixture("queue_v0").write(to: store.fileURL)
        let r = store.loadRecovering()
        #expect(r.notice == nil)
        #expect(r.queue.current?.title == "Mix")
        #expect(r.queue.currentIndex == 1)
        #expect(r.queue.upNext.map(\.title) == ["Album one", "Some artist station"])
        #expect(r.queue.history.map(\.title) == ["Song"])
        #expect(r.queue.shuffle)
        #expect(r.queue.repeatMode == .item)
        #expect(r.queue.shuffleOrder == [1, 0])
    }

    @Test func oldShapeWithoutNewFieldsLoads() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = QueueStore(directory: dir)
        let json = #"{"current":{"id":"22222222-2222-2222-2222-222222222222","kind":{"album":{"id":"x"}},"title":"Old","trackURIs":["spotify:track:o1","spotify:track:o2"]},"upNext":[]}"#
        try Data(json.utf8).write(to: store.fileURL)
        let r = store.loadRecovering()
        #expect(r.notice == nil)
        #expect(r.queue.current?.title == "Old")
        #expect(r.queue.current?.subtitle == "")
        #expect(r.queue.currentIndex == 0)
        #expect(!r.queue.shuffle)
        #expect(r.queue.repeatMode == .off)
        #expect(r.queue.history.isEmpty)
    }

    @Test func unknownKindsAndModesFromANewerVersionAreDroppedNotFatal() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = QueueStore(directory: dir)
        let json = #"""
        {"version":9,"current":{"id":"22222222-2222-2222-2222-222222222222","kind":{"podcast":{"id":"p"}},"title":"Future","trackURIs":["spotify:episode:e"]},
         "currentIndex":4,"repeatMode":"forever","shuffle":true,"shuffleOrder":[0,1],
         "upNext":[{"id":"11111111-1111-1111-1111-111111111111","kind":{"album":{"id":"a"}},"title":"Kept","trackURIs":["spotify:track:k"]},
                   {"id":"33333333-3333-3333-3333-333333333333","kind":{"station":{"_0":{"kind":{"mood":{"name":"calm"}},"adventurousness":0.2}}},"title":"Future station","trackURIs":[]}],
         "history":[]}
        """#
        try Data(json.utf8).write(to: store.fileURL)
        let r = QueueStore(directory: dir, now: { Date(timeIntervalSince1970: 1_800_000_000) }).loadRecovering()
        // A newer file loses what this version can't read, so a full copy is kept first.
        let notice = try #require(r.notice)
        #expect(notice.contains("queue.kept-"))
        let kept = files(dir).filter { $0.hasPrefix("queue.kept-") }
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: dir.appendingPathComponent(kept[0])) == Data(json.utf8))
        #expect(r.queue.current == nil)
        #expect(r.queue.currentIndex == 0)
        #expect(r.queue.shuffleOrder.isEmpty)
        #expect(r.queue.repeatMode == .off)
        #expect(r.queue.upNext.map(\.title) == ["Kept"])
    }

    @Test func savedQueueCarriesAVersion() throws {
        let dir = tempDir()
        let store = QueueStore(directory: dir)
        try store.save(QueueModel())
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any]
        #expect(obj?["version"] as? Int == QueueModel.formatVersion)
    }

    @Test func corruptQueueIsMovedAsideNotOverwritten() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = QueueStore(directory: dir, now: { Date(timeIntervalSince1970: 1_800_000_000) })
        try Data("[1,2".utf8).write(to: store.fileURL)
        let r = store.loadRecovering()
        #expect(r.queue == QueueModel())
        let notice = try #require(r.notice)
        #expect(notice.contains("queue.corrupt-"))
        let aside = files(dir).filter { $0.hasPrefix("queue.corrupt-") }
        #expect(aside.count == 1)
        #expect(try Data(contentsOf: dir.appendingPathComponent(aside[0])) == Data("[1,2".utf8))
        try store.save(QueueModel())
        #expect(try Data(contentsOf: dir.appendingPathComponent(aside[0])) == Data("[1,2".utf8))
    }

    @Test func missingQueueIsEmptyWithoutNotice() {
        let r = QueueStore(directory: tempDir()).loadRecovering()
        #expect(r.queue == QueueModel())
        #expect(r.notice == nil)
    }
}

@Suite struct PlayLogPersistenceTests {
    @Test func headWrittenBareArrayStillLoads() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = PlayLog(directory: dir)
        try fixture("playlog_v0").write(to: log.fileURL)
        #expect(log.checkIntegrity() == nil)
        #expect(log.recent(limit: 5).map(\.title) == ["Some artist station", "Album one"])
        log.append(QueueItem(kind: .track(id: "n"), title: "New", trackURIs: ["spotify:track:n"]),
                   at: Date(timeIntervalSince1970: 1_700_000_200))
        #expect(log.recent(limit: 5).map(\.title) == ["New", "Some artist station", "Album one"])
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: log.fileURL)) as? [String: Any]
        #expect(obj?["version"] as? Int == PlayLog.formatVersion)
    }

    @Test func unknownEntriesAreSkipped() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = PlayLog(directory: dir)
        let json = #"{"version":5,"entries":[{"item":{"id":"11111111-1111-1111-1111-111111111111","kind":{"podcast":{"id":"p"}},"title":"Future","trackURIs":[]},"playedAt":1},{"item":{"id":"22222222-2222-2222-2222-222222222222","kind":{"album":{"id":"a"}},"title":"Kept","trackURIs":["spotify:track:k"]},"playedAt":2}]}"#
        try Data(json.utf8).write(to: log.fileURL)
        let notice = try #require(log.checkIntegrity())
        #expect(notice.contains("playlog.kept-"))
        let kept = files(dir).filter { $0.hasPrefix("playlog.kept-") }
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: dir.appendingPathComponent(kept[0])) == Data(json.utf8))
        #expect(log.recent(limit: 5).map(\.title) == ["Kept"])
        // Kept once: the log is rewritten in this version's format, so later checks are quiet.
        #expect(log.checkIntegrity() == nil)
        log.append(QueueItem(kind: .track(id: "n"), title: "New", trackURIs: ["spotify:track:n"]), at: Date())
        #expect(files(dir).filter { $0.hasPrefix("playlog.kept-") }.count == 1)
    }

    @Test func corruptPlayLogIsMovedAsideAndReported() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = PlayLog(directory: dir, now: { Date(timeIntervalSince1970: 1_800_000_000) })
        try Data("garbage".utf8).write(to: log.fileURL)
        let notice = try #require(log.checkIntegrity())
        #expect(notice.contains("playlog.corrupt-"))
        let aside = files(dir).filter { $0.hasPrefix("playlog.corrupt-") }
        #expect(aside.count == 1)
        log.append(QueueItem(kind: .track(id: "n"), title: "New", trackURIs: ["spotify:track:n"]), at: Date())
        #expect(try Data(contentsOf: dir.appendingPathComponent(aside[0])) == Data("garbage".utf8))
        #expect(log.recent(limit: 5).map(\.title) == ["New"])
    }

    @Test func appendNeverOverwritesAnUnreadableLog() throws {
        let dir = tempDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let log = PlayLog(directory: dir)
        try Data("garbage".utf8).write(to: log.fileURL)
        log.append(QueueItem(kind: .track(id: "n"), title: "New", trackURIs: ["spotify:track:n"]), at: Date())
        #expect(files(dir).contains { $0.hasPrefix("playlog.corrupt-") })
    }

    @Test func removeDeletesTheFile() throws {
        let dir = tempDir()
        let log = PlayLog(directory: dir)
        log.append(QueueItem(kind: .track(id: "n"), title: "New", trackURIs: ["spotify:track:n"]), at: Date())
        log.remove()
        #expect(!FileManager.default.fileExists(atPath: log.fileURL.path))
    }
}

// MARK: - I2 and I3: one mapping for every screen

@Suite struct UserFacingErrorMappingTests {
    @Test(arguments: [SpotifyAuthError.refreshFailed(status: 400), .refreshFailed(status: 401), .notSignedIn])
    func deadSignInAsksToSignInAgain(error: SpotifyAuthError) {
        let e = UserFacingError(error)
        #expect(e.message == "Sign in to Spotify again.")
        #expect(e.action == .spotifySetup)
        #expect(e.actionTitle == "Open Spotify setup")
    }

    @Test func tokenServerTroubleIsNotASignInProblem() {
        #expect(UserFacingError(SpotifyAuthError.refreshFailed(status: 503)).message != "Sign in to Spotify again.")
        #expect(UserFacingError(SpotifyAuthError.refreshFailed(status: 0)).message != "Sign in to Spotify again.")
    }

    @Test func networkErrorsSayCheckYourConnection() {
        #expect(UserFacingError(URLError(.notConnectedToInternet)).message == "Couldn't reach Spotify. Check your connection.")
        #expect(UserFacingError(DiscoveryError.network).message == "Couldn't connect. Check your connection.")
        // A busy service is not a connection problem (seen live: MusicBrainz 503 on Browse > Rock).
        let mb = UserFacingError(DiscoveryError.serviceBusy(.musicBrainz), fallback: "Couldn't load \u{201C}rock\u{201D}. Check your connection.")
        #expect(mb.message == "MusicBrainz, where RIPdio gets genres and labels, is busy right now. Try again in a few minutes.")
        let lb = UserFacingError(DiscoveryError.serviceBusy(.listenBrainz), fallback: "x")
        #expect(lb.message == "ListenBrainz, where RIPdio gets listening data, is busy right now. Try again in a few minutes.")
        #expect(!mb.message.contains("connection") && !lb.message.contains("connection"))
    }

    @Test func preciseCausesWinOverAFallback() {
        let fallback = "Couldn't load Home. Check your connection."
        #expect(UserFacingError(SpotifyError.forbidden(reason: nil), fallback: fallback)
                == UserFacingError(SpotifyError.forbidden(reason: nil)))
        #expect(UserFacingError(SpotifyError.premiumRequired, fallback: fallback).message
                == "Spotify Premium is required to play music.")
        #expect(UserFacingError(SpotifyError.rateLimited(retryAfter: 3, quotaExceeded: false), fallback: fallback).message
                == "Spotify is busy. Trying again in a moment.")
        #expect(UserFacingError(SpotifyError.unauthorized, fallback: fallback).message == "Sign in to Spotify again.")
        #expect(UserFacingError(SpotifyAuthError.refreshFailed(status: 400), fallback: fallback).action == .spotifySetup)
        #expect(UserFacingError(URLError(.timedOut), fallback: fallback).message
                == "Couldn't reach Spotify. Check your connection.")
    }

    @Test func unknownCausesUseTheCallersFallback() {
        let e = UserFacingError(SpotifyError.server(500), fallback: "Couldn't load Home. Check your connection.")
        #expect(e.message == "Couldn't load Home. Check your connection.")
        #expect(e.action == nil)
        #expect(UserFacingError.precise(SpotifyError.server(500)) == nil)
        #expect(UserFacingError.precise(CancellationError()) == nil)
    }

    @Test func deadSignInDetection() {
        #expect(UserFacingError.isSignInRequired(SpotifyAuthError.refreshFailed(status: 400)))
        #expect(UserFacingError.isSignInRequired(SpotifyAuthError.notSignedIn))
        #expect(UserFacingError.isSignInRequired(SpotifyError.unauthorized))
        #expect(!UserFacingError.isSignInRequired(SpotifyAuthError.refreshFailed(status: 500)))
        #expect(!UserFacingError.isSignInRequired(SpotifyError.forbidden(reason: nil)))
    }
}

// MARK: - Discovery cache keys

@Suite struct DiscoveryCacheKeyTests {
    @Test func accountKeysAreTheKeysTheSectionsWrite() {
        #expect(DiscoveryCache.accountKeys == [DiscoveryCache.Key.keepListening, DiscoveryCache.Key.trending(.you),
                                               DiscoveryCache.Key.recommendations, DiscoveryCache.Key.recommendationsFeed,
                                               DiscoveryCache.Key.newReleases])
        #expect(DiscoveryCache.Key.trending(.you) == "trending-you")
        #expect(!DiscoveryCache.accountKeys.contains(DiscoveryCache.Key.trending(.everyone)))
    }

    @Test func removeAccountDataDeletesWhatTheSectionsStored() throws {
        let dir = tempDir()
        let cache = DiscoveryCache(directory: dir)
        cache.store(["x"], key: DiscoveryCache.Key.keepListening)
        cache.store(["x"], key: DiscoveryCache.Key.trending(.you))
        cache.store(["x"], key: DiscoveryCache.Key.recommendations)
        cache.store(["x"], key: DiscoveryCache.Key.trending(.everyone))
        cache.store(["x"], key: DiscoveryCache.Key.tag("jazz"))
        cache.removeAccountData()
        #expect(cache.load([String].self, key: DiscoveryCache.Key.keepListening) == nil)
        #expect(cache.load([String].self, key: DiscoveryCache.Key.trending(.you)) == nil)
        #expect(cache.load([String].self, key: DiscoveryCache.Key.recommendations) == nil)
        #expect(cache.load([String].self, key: DiscoveryCache.Key.trending(.everyone)) != nil)
        #expect(cache.load([String].self, key: DiscoveryCache.Key.tag("jazz")) != nil)
    }
}
