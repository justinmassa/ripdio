import Foundation
import Testing
@testable import RIPdioKit

/// Spotify's newest-first list, 50 a page, counting requests.
@MainActor
private final class PagedList {
    var items: [SavedTrack]
    var total: Int?
    var failOnPage: Int?
    private(set) var calls = 0

    init(_ items: [SavedTrack], total: Int? = nil) { self.items = items; self.total = total }

    func fetch(_ offset: Int) throws -> Page<SavedTrack> {
        calls += 1
        if calls == failOnPage { throw SpotifyError.server(500) }
        let slice = Array(items.dropFirst(offset).prefix(50))
        let more = offset + slice.count < items.count
        return Page(items: slice, next: more ? URL(string: "https://x/next") : nil, total: total ?? items.count)
    }
}

func savedTrack(_ id: String, _ addedAt: String = "2026-01-01T00:00:00Z") -> SavedTrack {
    SavedTrack(addedAt: addedAt, track: makeTrack(id, "Song \(id)"))
}

private func key(_ s: SavedTrack) -> String { "\(s.track.uri)|\(s.addedAt)" }

@MainActor @Suite struct IncrementalSyncTests {
    private let known = (0..<120).map { savedTrack("k\($0)") }

    @Test func nothingNewCostsOneRequest() async throws {
        let list = PagedList(known)
        let r = try await IncrementalSync.merge(known: known, key: key) { try list.fetch($0) }
        #expect(r.requests == 1)
        #expect(r.items == known)
        #expect(r.complete && !r.needsFullReload)
    }

    @Test func newItemsPrepended() async throws {
        let new = (0..<3).map { savedTrack("n\($0)") }
        let list = PagedList(new + known)
        let r = try await IncrementalSync.merge(known: known, key: key) { try list.fetch($0) }
        #expect(r.items == new + known)
        #expect(r.requests == 1)
        #expect(!r.needsFullReload)
    }

    @Test func moreThanAPageOfNew() async throws {
        let new = (0..<70).map { savedTrack("n\($0)") }
        let list = PagedList(new + known)
        let r = try await IncrementalSync.merge(known: known, key: key) { try list.fetch($0) }
        #expect(r.requests == 2)
        #expect(r.items == new + known)
    }

    @Test func removalElsewhereNeedsFullReload() async throws {
        // The 50th song was unliked on the phone: the top of the list looks unchanged.
        var server = known
        server.remove(at: 50)
        let list = PagedList(server)
        let r = try await IncrementalSync.merge(known: known, key: key) { try list.fetch($0) }
        #expect(r.requests == 1)
        #expect(r.needsFullReload)
        #expect(server.count == known.count - 1)
    }

    @Test func emptyKnownLoadsEverything() async throws {
        let list = PagedList(known)
        var seen: [Int] = []
        let r = try await IncrementalSync.merge(known: [], key: key, progress: { seen.append($0.count) }) {
            try list.fetch($0)
        }
        #expect(r.requests == 3)
        #expect(r.complete)
        #expect(r.items == known)
        #expect(seen == [50, 100, 120])
    }

    @Test func errorMidwayReportsIncomplete() async {
        let list = PagedList(known)
        list.failOnPage = 2
        var partial: [SavedTrack] = []
        await #expect(throws: SpotifyError.self) {
            _ = try await IncrementalSync.merge(known: [], key: key, progress: { partial = $0 }) { try list.fetch($0) }
        }
        // The caller keeps what arrived and treats the list as incomplete (LibraryPersistenceTests).
        #expect(partial.count == 50)
    }

    /// A song hearted in the app carries a local date until Spotify's copy arrives; the two are
    /// one song, so the counts still agree.
    @Test func localCopyGivesWayToSpotifys() async throws {
        let local = savedTrack("h", "2026-02-01T00:00:00.000Z")
        let spotifys = savedTrack("h", "2026-02-01T00:00:03Z")
        let list = PagedList([spotifys] + known)
        let r = try await IncrementalSync.merge(known: [local] + known, key: key, identity: { $0.track.uri }) {
            try list.fetch($0)
        }
        #expect(r.items == [spotifys] + known)
        #expect(!r.needsFullReload)
    }
}
