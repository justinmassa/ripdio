import Foundation
import Testing
@testable import RIPdioKit

struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

private func item(_ name: String, tracks n: Int) -> QueueItem {
    QueueItem(kind: .album(id: name), title: name, trackURIs: (1...n).map { "spotify:track:\(name)\($0)" })
}

@Suite struct QueueModelTests {
    @Test func playNowMovesCurrentToHistoryAndKeepsUpNext() {
        var q = QueueModel()
        let a = item("A", tracks: 3), b = item("B", tracks: 2), c = item("C", tracks: 2)
        q.playNow(a); q.playLater(c)
        q.playNow(b)
        #expect(q.current == b)
        #expect(q.currentIndex == 0)
        #expect(q.upNext == [c])
        #expect(q.history == [a])
        #expect(q.currentTrackURI == "spotify:track:B1")
    }

    @Test func playNowThenResumeReturnsToInterruptedTrack() {
        var q = QueueModel()
        let a = item("A", tracks: 5), b = item("B", tracks: 2), c = item("C", tracks: 2)
        q.playNow(a); q.playLater(c)
        q.advance(); q.advance()           // on track 3
        #expect(q.currentIndex == 2)
        q.playNowThenResume(b)
        #expect(q.current == b)
        #expect(q.upNext == [a, c])
        #expect(q.history.isEmpty)
        #expect(q.advance() == "spotify:track:B2")
        #expect(q.advance() == "spotify:track:A3")   // resumes at index 2
        #expect(q.currentIndex == 2)
        #expect(q.history == [b])
        #expect(q.advance() == "spotify:track:A4")
    }

    @Test func addToTopKeepsCurrent() {
        var q = QueueModel()
        let a = item("A", tracks: 2), b = item("B", tracks: 2), c = item("C", tracks: 2)
        q.playNow(a); q.playLater(c)
        q.addToTop(b)
        #expect(q.current == a)
        #expect(q.upNext == [b, c])
    }

    @Test func addToTopAndPlayLaterWithNothingCurrentStartIt() {
        var q = QueueModel()
        let a = item("A", tracks: 2), b = item("B", tracks: 2)
        q.addToTop(a)
        #expect(q.current == a && q.upNext.isEmpty)
        var q2 = QueueModel()
        q2.playLater(b)
        #expect(q2.current == b && q2.upNext.isEmpty)
        q2.playLater(a)
        #expect(q2.upNext == [a])
    }

    @Test func advanceWalksAlbumThenNextItem() {
        var q = QueueModel()
        q.playNow(item("A", tracks: 2)); q.playLater(item("B", tracks: 1))
        #expect(q.advance() == "spotify:track:A2")
        #expect(q.advance() == "spotify:track:B1")
        #expect(q.history.map(\.title) == ["A"])
        #expect(q.upNext.isEmpty)
    }

    @Test func advanceAtVeryEndReturnsNilAndStaysConsistent() {
        var q = QueueModel()
        let a = item("A", tracks: 1)
        q.playNow(a)
        #expect(q.advance() == nil)
        #expect(q.current == nil)
        #expect(q.currentTrackURI == nil)
        #expect(q.history == [a])
        #expect(q.advance() == nil)
    }

    @Test func shuffleCoversEveryTrackOnceAndStaysInItem() {
        var rng = SeededRNG(42)
        var q = QueueModel()
        let a = item("A", tracks: 10), b = item("B", tracks: 3)
        q.setShuffle(true, using: &rng)
        q.playNow(a, using: &rng); q.playLater(b, using: &rng)
        var seen = [q.currentTrackURI!]
        for _ in 0..<9 { seen.append(q.advance(using: &rng)!) }
        #expect(Set(seen).count == 10)
        #expect(seen.allSatisfy { $0.hasPrefix("spotify:track:A") })
        #expect(seen != a.trackURIs)   // seed 42 actually permutes
        #expect(q.advance(using: &rng)!.hasPrefix("spotify:track:B"))
    }

    @Test func enablingShuffleMidItemKeepsCurrentTrackFirst() {
        var rng = SeededRNG(7)
        var q = QueueModel()
        q.playNow(item("A", tracks: 6))
        q.advance(); q.advance()           // index 2
        q.setShuffle(true, using: &rng)
        #expect(q.currentTrackURI == "spotify:track:A3")
        #expect(q.shuffleOrder.first == 2)
        var seen = [q.currentTrackURI!]
        for _ in 0..<5 { seen.append(q.advance(using: &rng)!) }
        #expect(Set(seen).count == 6)
        #expect(q.advance(using: &rng) == nil)
    }

    @Test func shuffleOrderSurvivesCodable() throws {
        var rng = SeededRNG(3)
        var q = QueueModel()
        q.setShuffle(true, using: &rng)
        q.playNow(item("A", tracks: 8), using: &rng)
        let data = try JSONEncoder().encode(q)
        var q2 = try JSONDecoder().decode(QueueModel.self, from: data)
        #expect(q2 == q)
        #expect(q2.advance(using: &rng) == q.advance(using: &rng))
    }

    @Test func repeatItemRestartsAfterLastTrack() {
        var q = QueueModel()
        q.playNow(item("A", tracks: 2)); q.playLater(item("B", tracks: 1))
        q.repeatMode = .item
        #expect(q.advance() == "spotify:track:A2")
        #expect(q.advance() == "spotify:track:A1")
        #expect(q.current?.title == "A")
        #expect(q.upNext.count == 1)
        #expect(q.history.isEmpty)
    }

    @Test func repeatTrackReturnsSameURI() {
        var q = QueueModel()
        q.playNow(item("A", tracks: 3))
        q.repeatMode = .track
        #expect(q.advance() == "spotify:track:A1")
        #expect(q.advance() == "spotify:track:A1")
        #expect(q.currentIndex == 0)
    }

    @Test func backStepsWithinItemAndRestartsAtFirstTrack() {
        var q = QueueModel()
        q.playNow(item("X", tracks: 1)); q.playNow(item("A", tracks: 3))
        q.advance(); q.advance()
        #expect(q.back() == "spotify:track:A2")
        #expect(q.back() == "spotify:track:A1")
        #expect(q.back() == "spotify:track:A1")   // restart, never pulls from history
        #expect(q.current?.title == "A")
        #expect(q.history.map(\.title) == ["X"])
    }

    @Test func skipUnplayableAdvancesAndKeepsLaterItems() {
        var q = QueueModel()
        q.playNow(item("A", tracks: 2))
        q.playLater(item("B", tracks: 2)); q.playLater(item("C", tracks: 2))
        #expect(q.skipUnplayable() == "spotify:track:A2")
        #expect(q.skipUnplayable() == "spotify:track:B1")
        #expect(q.upNext.map(\.title) == ["C"])
        q.repeatMode = .track
        #expect(q.skipUnplayable() == "spotify:track:B2")   // does not loop on the broken track
        #expect(q.repeatMode == .track)
    }

    @Test func advanceSkipsEmptyItemsInUpNext() {
        var q = QueueModel()
        let a = item("A", tracks: 1), b = item("B", tracks: 2)
        let empty = QueueItem(kind: .station(StationSeed(kind: .youFM, adventurousness: 0.5)), title: "E", trackURIs: [])
        q.playNow(a); q.playLater(empty); q.playLater(b)
        #expect(q.advance() == "spotify:track:B1")
        #expect(q.current == b)
        #expect(q.history == [empty, a])
        #expect(q.upNext.isEmpty)
    }

    @Test func skipUnplayableSkipsEmptyItems() {
        var q = QueueModel()
        let empty = QueueItem(kind: .album(id: "E"), title: "E", trackURIs: [])
        q.playNow(item("A", tracks: 1)); q.playLater(empty); q.playLater(item("B", tracks: 1))
        #expect(q.skipUnplayable() == "spotify:track:B1")
    }

    @Test func trailingEmptyItemsEndTheQueueCleanly() {
        var q = QueueModel()
        let empty = QueueItem(kind: .album(id: "E"), title: "E", trackURIs: [])
        q.playNow(item("A", tracks: 1)); q.playLater(empty)
        #expect(q.advance() == nil)
        #expect(q.current == nil && q.upNext.isEmpty)
    }

    @Test func jumpToTrackPlaysThatTrackThenContinues() {
        var q = QueueModel()
        q.playNow(item("A", tracks: 4)); q.playLater(item("B", tracks: 1))
        q.jump(toTrack: 2)
        #expect(q.currentIndex == 2)
        #expect(q.currentTrackURI == "spotify:track:A3")
        #expect(q.advance() == "spotify:track:A4")
        #expect(q.advance() == "spotify:track:B1")
    }

    @Test func jumpOutOfRangeOrWithNothingCurrentIsIgnored() {
        var q = QueueModel()
        q.jump(toTrack: 0)
        #expect(q.current == nil)
        q.playNow(item("A", tracks: 2))
        q.jump(toTrack: 5); q.jump(toTrack: -1)
        #expect(q.currentIndex == 0)
    }

    @Test func jumpWithShuffleKeepsTheShuffledOrder() {
        var rng = SeededRNG(11)
        var q = QueueModel()
        q.playNow(item("A", tracks: 6), using: &rng)
        q.setShuffle(true, using: &rng)
        let order = q.shuffleOrder
        let target = order[3]
        q.jump(toTrack: target)
        #expect(q.shuffleOrder == order)
        #expect(q.currentIndex == target)
        #expect(q.advance(using: &rng) == "spotify:track:A\(order[4] + 1)")
    }

    @Test func moveRemoveMoveToTop() {
        var q = QueueModel()
        let a = item("A", tracks: 1), b = item("B", tracks: 1), c = item("C", tracks: 1), d = item("D", tracks: 1)
        q.playNow(a); q.playLater(b); q.playLater(c); q.playLater(d)
        q.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        #expect(q.upNext == [c, d, b])
        q.moveToTop(id: b.id)
        #expect(q.upNext == [b, c, d])
        q.remove(id: c.id)
        #expect(q.upNext == [b, d])
    }
}

@Suite struct QueueStoreTests {
    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ripdio-queue-\(UUID().uuidString)")
    }

    @Test func missingFileLoadsEmpty() throws {
        #expect(try QueueStore(directory: tempDir()).load() == QueueModel())
    }

    @Test func roundTrip() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var q = QueueModel()
        q.playNow(item("A", tracks: 3)); q.playLater(item("B", tracks: 2))
        q.advance(); q.repeatMode = .item
        let store = QueueStore(directory: dir)
        try store.save(q)
        #expect(try store.load() == q)
    }

    @Test func stationKindRoundTrips() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var q = QueueModel()
        q.playNow(QueueItem(kind: .station(StationSeed(kind: .autoPlay(fromArtist: "Beck"), adventurousness: 0.5)),
                            title: "Beck", trackURIs: ["spotify:track:1"]))
        let store = QueueStore(directory: dir)
        try store.save(q)
        #expect(try store.load() == q)
    }

    @Test func corruptJSONThrows() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{nope".utf8).write(to: dir.appendingPathComponent("queue.json"))
        #expect(throws: (any Error).self) { try QueueStore(directory: dir).load() }
    }

    @Test func itemWithStartIndexPlaysFromThatTrackThenContinues() {
        var q = QueueModel()
        var a = item("A", tracks: 5)
        a.startIndex = 2
        q.playNow(a)
        #expect(q.currentTrackURI == "spotify:track:A3")
        #expect(q.advance() == "spotify:track:A4")
    }

    @Test func startIndexWithShufflePlaysChosenTrackFirstThenTheRest() {
        var g = SeededRNG(7)
        var q = QueueModel()
        q.setShuffle(true, using: &g)
        var a = item("A", tracks: 6)
        a.startIndex = 3
        q.playNow(a, using: &g)
        #expect(q.currentTrackURI == "spotify:track:A4")
        var played = [q.currentTrackURI!]
        while let next = q.advance(using: &g), played.count < 6 { played.append(next) }
        #expect(Set(played) == Set((1...6).map { "spotify:track:A\($0)" }))
        #expect(played.count == 6)
    }

    @Test func startIndexAppliesWhenAQueuedItemComesUp() {
        var q = QueueModel()
        q.playNow(item("A", tracks: 1))
        var b = item("B", tracks: 4)
        b.startIndex = 1
        q.addToTop(b)
        #expect(q.advance() == "spotify:track:B2")
    }

    @Test func queueWithoutStartIndexStillDecodes() throws {
        let old = #"{"id":"00000000-0000-0000-0000-000000000001","kind":{"album":{"id":"A"}},"title":"A","subtitle":"","trackURIs":["spotify:track:A1"]}"#
        let decoded = try JSONDecoder().decode(QueueItem.self, from: Data(old.utf8))
        #expect(decoded.startIndex == nil)
    }

    @Test func repeatItemWrapsToTheFirstTrackNotTheStartIndex() {
        var q = QueueModel()
        q.repeatMode = .item
        var a = item("A", tracks: 4)
        a.startIndex = 2
        q.playNow(a)
        #expect(q.currentTrackURI == "spotify:track:A3")
        #expect(q.advance() == "spotify:track:A4")
        #expect(q.advance() == "spotify:track:A1")
    }

    @Test func itemLeavesForHistoryWithoutItsStartIndex() {
        var q = QueueModel()
        var a = item("A", tracks: 3)
        a.startIndex = 1
        q.playNow(a)
        q.playNow(item("B", tracks: 1))
        #expect(q.history.first?.startIndex == nil)
    }
}

@Suite struct QueueModelAppendTests {
    private func station(_ n: Int) -> QueueItem {
        QueueItem(kind: .station(StationSeed(kind: .youFM, adventurousness: 0.5)), title: "You FM",
                  trackURIs: (1...n).map { "spotify:track:s\($0)" })
    }

    @Test func appendingToTheCurrentItemKeepsPlayingOrder() {
        var q = QueueModel()
        let s = station(3)
        q.playNow(s)
        q.advance()
        #expect(q.currentTrackURI == "spotify:track:s2")
        q.appendTracks(["spotify:track:n1", "spotify:track:n2"], toItem: s.id)
        #expect(q.current?.trackURIs == ["spotify:track:s1", "spotify:track:s2", "spotify:track:s3",
                                         "spotify:track:n1", "spotify:track:n2"])
        #expect(q.currentTrackURI == "spotify:track:s2")
        #expect(q.advance() == "spotify:track:s3")
        #expect(q.advance() == "spotify:track:n1")
        #expect(q.advance() == "spotify:track:n2")
        #expect(q.advance() == nil)
    }

    @Test func appendingToAQueuedItemExtendsIt() {
        var q = QueueModel()
        let s = station(2)
        q.playNow(item("A", tracks: 1)); q.playLater(s)
        q.appendTracks(["spotify:track:n1"], toItem: s.id)
        #expect(q.upNext.first?.trackURIs.count == 3)
    }

    @Test func appendingToARemovedItemIsANoOp() {
        var q = QueueModel()
        let s = station(2)
        q.playNow(item("A", tracks: 1)); q.playLater(s)
        q.remove(id: s.id)
        let before = q
        q.appendTracks(["spotify:track:n1"], toItem: s.id)
        #expect(q == before)
        q.appendTracks(["spotify:track:n1"], toItem: UUID())
        #expect(q == before)
    }

    @Test func appendingSkipsTracksTheItemAlreadyHas() {
        var q = QueueModel()
        let s = station(2)
        q.playNow(s)
        q.appendTracks(["spotify:track:s1", "spotify:track:n1", "spotify:track:n1"], toItem: s.id)
        #expect(q.current?.trackURIs == ["spotify:track:s1", "spotify:track:s2", "spotify:track:n1"])
    }

    @Test func appendingUnderShuffleKeepsTheShuffledPrefixAndPlaysTheNewTracks() {
        var q = QueueModel()
        let s = station(4)
        var rng = SeededRNG(5)
        q.playNow(s, using: &rng)
        q.setShuffle(true, using: &rng)
        let order = q.shuffleOrder
        q.appendTracks(["spotify:track:n1", "spotify:track:n2"], toItem: s.id, using: &rng)
        #expect(Array(q.shuffleOrder.prefix(4)) == order)
        #expect(Set(q.shuffleOrder) == Set(0..<6))
    }

    @Test func remainingTracksCountsWhatIsLeftToPlay() {
        var q = QueueModel()
        let s = station(5)
        q.playNow(s)
        #expect(q.remainingTracks(inItem: s.id) == 4)
        q.advance(); q.advance()
        #expect(q.remainingTracks(inItem: s.id) == 2)
        let queued = station(2)
        q.playLater(queued)
        #expect(q.remainingTracks(inItem: queued.id) == 2)
        #expect(q.remainingTracks(inItem: UUID()) == nil)
    }
}
