import Foundation
import Testing
@testable import RIPdioKit

/// F91: Now playing kept a grey square for a station song's cover after a relaunch while the
/// player bar's smaller copy had loaded. A failed cover load used to be final until the URL
/// changed; now the cover's other sizes are tried, then all of them again a few times.
@MainActor @Suite struct ArtRetryTests {
    let large = URL(string: "https://i.scdn.co/image/large")!
    let small = URL(string: "https://i.scdn.co/image/small")!

    @Test func theFirstURLThatLoadsWins() async {
        var asked: [URL] = []
        let result = await ArtRetry.load([large, small], delays: [], sleep: { _ in }) { url in
            asked.append(url); return "cover"
        }
        #expect(result?.url == large)
        #expect(asked == [large])
    }

    @Test func aFailedLargeCoverFallsBackToAnotherSize() async {
        let result = await ArtRetry.load([large, small], delays: [], sleep: { _ in }) { url in
            url == small ? "small cover" : nil
        }
        #expect(result?.url == small)
        #expect(result?.image == "small cover")
    }

    @Test func aFailedLoadIsTriedAgainAfterEachDelay() async {
        var tries = 0
        var slept: [Duration] = []
        let result = await ArtRetry.load([large], delays: [.seconds(2), .seconds(10)],
                                         sleep: { slept.append($0) }) { _ in
            tries += 1
            return tries == 3 ? "cover" : nil
        }
        #expect(result?.image == "cover")
        #expect(slept == [.seconds(2), .seconds(10)])
    }

    @Test func itGivesUpAfterTheLastDelay() async {
        var tries = 0
        let result: (url: URL, image: String)? = await ArtRetry.load([large, small], delays: [.seconds(2)],
                                                                    sleep: { _ in }) { _ in
            tries += 1; return nil
        }
        #expect(result == nil)
        #expect(tries == 4)
    }

    @Test func aCancelledWaitStopsTrying() async {
        var tries = 0
        let result: (url: URL, image: String)? = await ArtRetry.load([large], delays: [.seconds(2), .seconds(10)],
                                                                    sleep: { _ in throw CancellationError() }) { _ in
            tries += 1; return nil
        }
        #expect(result == nil)
        #expect(tries == 1)
    }

    @Test func noURLsLoadsNothing() async {
        let result: (url: URL, image: String)? = await ArtRetry.load([], delays: [.seconds(2)], sleep: { _ in }) { _ in "x" }
        #expect(result == nil)
    }
}
