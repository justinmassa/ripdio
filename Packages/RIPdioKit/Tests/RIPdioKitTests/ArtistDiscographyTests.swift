import Foundation
import Testing
@testable import RIPdioKit

/// Artist pages fill Albums / Singles & EPs / Appears on, 10 a page (F73/F24).
@Suite struct ArtistDiscographyTests {
    private static let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 7))!

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var _list: [(AlbumGroup, Int)] = []
        var list: [(AlbumGroup, Int)] { lock.withLock { _list } }
        func add(_ g: AlbumGroup, _ o: Int) { lock.withLock { _list.append((g, o)) } }
    }

    private static func albums(_ prefix: String, _ n: Int) -> [Album] {
        (0..<n).map { Make.album("\(prefix)\($0)", "\(prefix) \($0)", artist: "Pelican") }
    }

    /// Pages of 10 from `all`, with `next` set while more remain.
    private static func page(_ all: [Album], offset: Int) -> Page<Album> {
        let slice = Array(all.dropFirst(offset).prefix(10))
        let more = offset + slice.count < all.count
        return Page(items: slice, next: more ? URL(string: "https://api.spotify.com/next") : nil, total: all.count)
    }

    @Test func fillsEachGroupPagingByTen() async {
        let calls = Calls()
        let byGroup: [AlbumGroup: [Album]] = [.album: Self.albums("a", 14), .single: Self.albums("s", 3), .appearsOn: []]
        let d = await ArtistDiscography.load(blockedUntil: nil, now: Self.now) { g, o in
            calls.add(g, o)
            return Self.page(byGroup[g] ?? [], offset: o)
        }
        #expect(d.problem == nil)
        #expect(d.sections.map(\.title) == ["Albums", "Singles & EPs"])
        #expect(d.sections[0].albums.count == 14)
        #expect(calls.list.filter { $0.0 == .album }.map(\.1) == [0, 10])
    }

    @Test func eachGroupIsCappedSoABigArtistStaysCheap() async {
        let calls = Calls()
        let d = await ArtistDiscography.load(blockedUntil: nil, now: Self.now) { g, o in
            calls.add(g, o)
            return Self.page(Self.albums("\(g.rawValue)", 500), offset: o)
        }
        #expect(calls.list.count == ArtistDiscography.groups.reduce(0) { $0 + $1.pages })
        #expect(d.sections.count == 3)
    }

    @Test func blockedAsksNothingAndSaysUntilWhen() async {
        let calls = Calls()
        let until = Self.now.addingTimeInterval(5400)
        let d = await ArtistDiscography.load(blockedUntil: until, now: Self.now) { g, o in
            calls.add(g, o); return Self.page([], offset: o)
        }
        #expect(calls.list.isEmpty)
        #expect(d.sections.isEmpty)
        #expect(d.problem?.message.hasPrefix("Spotify\u{2019}s daily limit for artist pages is used up until ") == true)
    }

    @Test func aQuotaRefusalPartwayKeepsWhatLoadedAndStops() async {
        let calls = Calls()
        let d = await ArtistDiscography.load(blockedUntil: nil, now: Self.now) { g, o in
            calls.add(g, o)
            if g == .single { throw SpotifyError.rateLimited(retryAfter: 3600, quotaExceeded: true) }
            return Self.page(Self.albums("a", 3), offset: o)
        }
        #expect(d.sections.map(\.title) == ["Albums"])
        #expect(d.problem?.message.hasPrefix("Spotify\u{2019}s daily limit for artist pages") == true)
        #expect(!calls.list.contains { $0.0 == .appearsOn })
    }

    @Test func anyOtherFailureIsSaidNotShownAsNoAlbums() async {
        let d = await ArtistDiscography.load(blockedUntil: nil, now: Self.now) { _, _ in
            throw SpotifyError.server(400)
        }
        #expect(d.sections.isEmpty)
        #expect(d.problem?.message == "Couldn\u{2019}t load this artist\u{2019}s albums. Try again in a moment.")
    }

    @Test func nothingAtAllIsAnAnswerNotAProblem() async {
        let d = await ArtistDiscography.load(blockedUntil: nil, now: Self.now) { _, o in Self.page([], offset: o) }
        #expect(d.sections.isEmpty && d.problem == nil)
    }

    // MARK: Second review, discovery M1 and M7

    /// A page with null rows: the next offset counts every row Spotify sent, and an album never
    /// shows twice.
    @Test func pagingCountsNullRowsAndNeverRepeatsAnAlbum() async {
        let calls = Calls()
        let all = Self.albums("a", 25)
        let d = await ArtistDiscography.load(blockedUntil: nil, now: Self.now) { g, o in
            calls.add(g, o)
            guard g == .album else { return Page(items: [], next: nil, total: 0) }
            // The first page drops two null rows; Spotify still counts them.
            if o == 0 {
                return Page(items: Array(all[0..<8]), next: URL(string: "https://api.spotify.com/next"),
                            total: 27, rows: 10)
            }
            let slice = Array(all.dropFirst(o - 2).prefix(10))
            return Page(items: slice, next: o + 10 < 27 ? URL(string: "https://api.spotify.com/next") : nil, total: 27)
        }
        #expect(calls.list.filter { $0.0 == .album }.map(\.1) == [0, 10, 20])
        let ids = d.sections.first?.albums.map(\.id) ?? []
        #expect(Set(ids).count == ids.count)
        #expect(ids.count == 25)
    }

    /// A page of only null rows doesn't end the group.
    @Test func aPageOfNullRowsDoesNotEndTheGroup() async {
        let d = await ArtistDiscography.load(blockedUntil: nil, now: Self.now) { g, o in
            guard g == .album else { return Page(items: [], next: nil, total: 0) }
            if o == 0 { return Page(items: [], next: URL(string: "https://api.spotify.com/next"), total: 12, rows: 10) }
            return Page(items: Self.albums("a", 2), next: nil, total: 12)
        }
        #expect(d.sections.first?.albums.count == 2)
    }

    /// A sign-in or permission failure is the same for every group: ask nothing more.
    @Test func aSignInFailureStopsAtOnce() async {
        let calls = Calls()
        let d = await ArtistDiscography.load(blockedUntil: nil, now: Self.now) { g, o in
            calls.add(g, o)
            throw SpotifyError.unauthorized
        }
        #expect(calls.list.count == 1)
        #expect(d.problem?.message == "Sign in to Spotify again.")
    }

    @Test func aForbiddenFailureStopsAtOnce() async {
        let calls = Calls()
        _ = await ArtistDiscography.load(blockedUntil: nil, now: Self.now) { g, o in
            calls.add(g, o)
            throw SpotifyError.forbidden(reason: nil)
        }
        #expect(calls.list.count == 1)
    }

    /// A network blip on one group still lets the others try.
    @Test func aServerErrorOnOneGroupTriesTheOthers() async {
        let calls = Calls()
        let d = await ArtistDiscography.load(blockedUntil: nil, now: Self.now) { g, o in
            calls.add(g, o)
            if g == .album { throw SpotifyError.server(502) }
            return Self.page(Self.albums("\(g.rawValue)", 3), offset: o)
        }
        #expect(Set(calls.list.map(\.0)).count == 3)
        #expect(d.sections.count == 2)
    }
}
