import Foundation
import Testing
@testable import RIPdioKit

/// Records every lookup; resolves "artist|title" from `known`, `failing` fail, the rest miss.
private final class CountingLookups: AlbumResolving, @unchecked Sendable {
    let known: [String: Album]
    let failing: Set<String>
    private let lock = NSLock()
    private var _looked: [String] = []
    var looked: [String] { lock.withLock { _looked } }
    init(known: [String: Album] = [:], failing: Set<String> = []) { self.known = known; self.failing = failing }
    func resolve(_ list: [ExternalAlbum], missTTL: TimeInterval?) async -> [AlbumResolution] {
        list.map { e in
            let key = "\(e.artist)|\(e.title)"
            lock.withLock { _looked.append(key) }
            if failing.contains(key) { return .failed }
            return known[key].map { .found($0) } ?? .miss
        }
    }
}

private func ext(_ i: Int) -> ExternalAlbum {
    ExternalAlbum(artist: "Artist \(i)", title: "Title \(i)", releaseDate: nil, upc: nil)
}
private func spot(_ i: Int) -> Album { Make.album("id\(i)", "Title \(i)", artist: "Artist \(i)") }

@Suite struct LazyAlbumsTests {
    @Test func resolvesOnlyCount() async throws {
        let r = CountingLookups()
        let lazy = LazyResolver(resolver: r, quotaBlockedUntil: { nil })
        let out = try await lazy.next(LazyAlbums(pending: (0..<50).map(ext)), count: 20, filter: nil)
        #expect(r.looked.count == 20)
        #expect(out.pending.count == 30)
        #expect(out.pending.first == ext(20))
        #expect(out.canLoadMore)
    }

    @Test func libraryOwnedCostsNothing() async throws {
        let r = CountingLookups()
        let filter = LibraryFilter(LibrarySnapshot(savedAlbums: [Make.album("s1", "Title 1 (Deluxe Edition)", artist: "The Artist 1")]))
        let owned = ExternalAlbum(artist: "artist 1", title: "Title 1", releaseDate: nil, upc: nil)
        let lazy = LazyResolver(resolver: r, quotaBlockedUntil: { nil })
        let out = try await lazy.next(LazyAlbums(pending: [owned]), count: 20, filter: filter)
        #expect(r.looked.isEmpty)
        #expect(out.pending.isEmpty && out.albums.isEmpty)
    }

    @Test func ownedAfterResolveDropped() async throws {
        let r = CountingLookups(known: ["Artist 1|Title 1": spot(1), "Artist 2|Title 2": spot(2)])
        // The saved copy has different names, so only the resolved ID can match it.
        let filter = LibraryFilter(LibrarySnapshot(savedAlbums: [Make.album("id1", "Something Else", artist: "Other")]))
        let lazy = LazyResolver(resolver: r, quotaBlockedUntil: { nil })
        let out = try await lazy.next(LazyAlbums(pending: [ext(1), ext(2)]), count: 20, filter: filter)
        #expect(r.looked.count == 2)
        #expect(out.albums.map(\.id) == ["id2"])
    }

    @Test func missesDroppedFoundAppended() async throws {
        let r = CountingLookups(known: ["Artist 1|Title 1": spot(1), "Artist 3|Title 3": spot(3)])
        let lazy = LazyResolver(resolver: r, quotaBlockedUntil: { nil })
        let start = LazyAlbums(albums: [spot(3)], pending: [ext(1), ext(2), ext(3)])
        let out = try await lazy.next(start, count: 20, filter: nil)
        #expect(out.albums.map(\.id) == ["id3", "id1"])
        #expect(out.pending.isEmpty)
        #expect(!out.canLoadMore)
    }

    @Test func failedStaysPending() async throws {
        let r = CountingLookups(known: ["Artist 1|Title 1": spot(1)], failing: ["Artist 2|Title 2"])
        let lazy = LazyResolver(resolver: r, quotaBlockedUntil: { nil })
        do {
            _ = try await lazy.next(LazyAlbums(pending: [ext(1), ext(2), ext(3)]), count: 3, filter: nil)
            Issue.record("expected partialLazy")
        } catch DiscoveryError.partialLazy(let list) {
            #expect(list.albums.map(\.id) == ["id1"])
            #expect(list.pending == [ext(2)])
        }
    }

    @Test func quotaBlockedSendsNothing() async {
        let r = CountingLookups()
        let t = Date(timeIntervalSince1970: 1_000_000)
        let lazy = LazyResolver(resolver: r, quotaBlockedUntil: { t.addingTimeInterval(3600) }, now: { t })
        do {
            _ = try await lazy.next(LazyAlbums(pending: [ext(1)]), count: 20, filter: nil)
            Issue.record("expected rateLimited")
        } catch let e as SpotifyError {
            #expect(e == .rateLimited(retryAfter: 3600, quotaExceeded: true))
        } catch { Issue.record("wrong error \(error)") }
        #expect(r.looked.isEmpty)
    }

    @Test func cacheSkipsEmptyLazy() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cache = DiscoveryCache(directory: dir)
        cache.store(LazyAlbums(), key: "lz")
        #expect(cache.load(LazyAlbums.self, key: "lz") == nil)
        cache.store(LazyAlbums(pending: [ext(1)]), key: "lz")
        #expect(cache.load(LazyAlbums.self, key: "lz")?.value.pending == [ext(1)])
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: label cursor

    private var cursor: LabelCursor { LabelCursor(labelID: "L", windows: [2018...2023], seenGroups: ["g1"]) }

    @Test func cursorKeepsMoreAvailable() {
        #expect(LazyAlbums(pending: [], cursor: cursor).canLoadMore)
        #expect(!LazyAlbums(pending: []).canLoadMore)
    }

    @Test func oldJSONWithoutCursorDecodes() throws {
        let json = #"{"albums":[],"pending":[]}"#
        let list = try JSONDecoder().decode(LazyAlbums.self, from: Data(json.utf8))
        #expect(list.cursor == nil)
        let round = try JSONDecoder().decode(LazyAlbums.self, from: JSONEncoder().encode(LazyAlbums(cursor: cursor)))
        #expect(round.cursor == cursor)
    }

    @Test func resolverKeepsCursor() async throws {
        let lazy = LazyResolver(resolver: CountingLookups(known: ["Artist 1|Title 1": spot(1)], failing: ["Artist 2|Title 2"]),
                                quotaBlockedUntil: { nil })
        let empty = try await lazy.next(LazyAlbums(pending: [], cursor: cursor), count: 5, filter: nil)
        #expect(empty.cursor == cursor)
        let normal = try await lazy.next(LazyAlbums(pending: [ext(1)], cursor: cursor), count: 5, filter: nil)
        #expect(normal.cursor == cursor)
        do {
            _ = try await lazy.next(LazyAlbums(pending: [ext(2)], cursor: cursor), count: 5, filter: nil)
            Issue.record("expected partialLazy")
        } catch DiscoveryError.partialLazy(let out) {
            #expect(out.cursor == cursor)
        }
    }
}
