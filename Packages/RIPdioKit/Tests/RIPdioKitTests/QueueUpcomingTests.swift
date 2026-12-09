import Testing
import Foundation
@testable import RIPdioKit

private func album(_ name: String, tracks n: Int) -> QueueItem {
    QueueItem(kind: .album(id: name), title: name, trackURIs: (1...n).map { "spotify:track:\(name)\($0)" })
}

struct QueueUpcomingTests {
    @Test func albumMidwayListsRestOfAlbum() {
        var q = QueueModel()
        let a = album("A", tracks: 8)
        q.playNow(a)
        q.jump(toTrack: 2)
        #expect(q.upcoming(limit: 5) == (3...7).map { .song(index: $0, uri: a.trackURIs[$0]) })
    }

    @Test func endOfAlbumContinuesWithNextItems() {
        var q = QueueModel()
        let a = album("A", tracks: 3), b = album("B", tracks: 2), c = album("C", tracks: 2)
        q.playNow(a); q.jump(toTrack: 2)
        q.playLater(b); q.playLater(c)
        #expect(q.upcoming(limit: 5) == [.item(b), .item(c)])
    }

    @Test func mixesSongsThenItems() {
        var q = QueueModel()
        let a = album("A", tracks: 3)
        q.playNow(a); q.jump(toTrack: 0)
        let items = (1...4).map { album("Q\($0)", tracks: 2) }
        items.forEach { q.playLater($0) }
        #expect(q.upcoming(limit: 5) == [
            .song(index: 1, uri: a.trackURIs[1]), .song(index: 2, uri: a.trackURIs[2]),
            .item(items[0]), .item(items[1]), .item(items[2])])
    }

    @Test func shuffleFollowsShuffledOrder() {
        var q = QueueModel()
        var g = SeededRNG(7)
        let a = album("A", tracks: 6)
        q.playNow(a, using: &g)
        q.setShuffle(true, using: &g)
        let expected = q.shuffleOrder.dropFirst().map { UpcomingEntry.song(index: $0, uri: a.trackURIs[$0]) }
        #expect(q.upcoming(limit: 10) == Array(expected))
        // The strip agrees with what advance() actually plays.
        var played: [String] = []
        while let uri = q.advance(using: &g) { played.append(uri) }
        #expect(played == expected.compactMap { if case .song(_, let u) = $0 { u } else { nil } })
    }

    @Test func repeatTrackShowsNothingExtra() {
        var q = QueueModel()
        let a = album("A", tracks: 3)
        q.playNow(a)
        q.repeatMode = .track
        #expect(q.upcoming(limit: 5) == [.song(index: 1, uri: a.trackURIs[1]), .song(index: 2, uri: a.trackURIs[2])])
    }

    @Test func emptyQueueAndZeroLimit() {
        var q = QueueModel()
        #expect(q.upcoming(limit: 5).isEmpty)
        q.playNow(album("A", tracks: 3))
        #expect(q.upcoming(limit: 0).isEmpty)
    }
}

/// F17: Now playing said "Nothing up next" while three songs of the playing album remained.
struct NothingUpNextTests {
    @Test func songsLeftInTheAlbumMeanSomethingIsUpNext() {
        var q = QueueModel()
        q.playNow(album("A", tracks: 18))
        q.jump(toTrack: 14)
        #expect(q.upNext.isEmpty)
        #expect(!q.isNothingUpNext)
    }

    @Test func theLastSongWithAnEmptyQueueIsNothingUpNext() {
        var q = QueueModel()
        q.playNow(album("A", tracks: 3))
        q.jump(toTrack: 2)
        #expect(q.isNothingUpNext)
    }

    @Test func aQueuedItemIsSomethingUpNextEvenWithNoSongsYet() {
        var q = QueueModel()
        q.playNow(album("A", tracks: 2))
        q.jump(toTrack: 1)
        q.playLater(QueueItem.station(StationSeed(kind: .artist(name: "X"), adventurousness: 0.5), trackURIs: []))
        #expect(!q.isNothingUpNext)
    }

    @Test func nothingPlayingIsNothingUpNext() {
        #expect(QueueModel().isNothingUpNext)
    }
}
