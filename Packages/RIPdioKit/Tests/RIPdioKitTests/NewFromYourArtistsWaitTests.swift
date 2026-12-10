import Foundation
import Testing
@testable import RIPdioKit

/// F76/F42/F27: after a morning when Spotify's limit for artist pages was spent, "New from your
/// artists" stayed empty all day: the empty section was cached as the day's answer. A section
/// that couldn't be fetched now says what it waits on, and is fetched again once that is over.
@Suite struct NewFromYourArtistsWaitTests {
    static let start = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15

    struct Rig {
        let service: DiscoveryService
        let spotify: FakeDiscoverySpotify
        let cache: ArtistAlbumsCache
        let blockedUntil: LockedBox<Date?>
    }

    func rig(artists: Int = 3, loaded: Bool = true, cache: ArtistAlbumsCache? = nil) -> Rig {
        let blockedUntil = LockedBox<Date?>(nil)
        let cache = cache ?? ArtistAlbumsCache(now: { Self.start })
        let spotify = FakeDiscoverySpotify()
        let library = LibrarySnapshot(followedArtists: (0..<artists).map { Make.artist("a\($0)", "A\($0)") },
                                      isLoaded: loaded)
        let service = DiscoveryService(spotify: spotify, listenBrainz: FakeListenBrainz(), genres: FakeGenres(),
                                       resolver: FakeResolver(known: [:]), library: { library }, playLog: nil,
                                       outThisWeek: { [DMake.album("w", artist: "W")] },
                                       limiter: RequestLimiter(permits: 4), now: { Self.start },
                                       quotaBlockedUntil: { nil }, artistAlbums: cache,
                                       artistAlbumsBlockedUntil: { blockedUntil.value })
        return Rig(service: service, spotify: spotify, cache: cache, blockedUntil: blockedUntil)
    }

    @Test func aBlockedMorningWaitsForTheLimitInsteadOfBeingAnEmptyDay() async throws {
        let r = rig()
        let lift = Self.start.addingTimeInterval(3_600)
        r.blockedUntil.mutate { $0 = lift }
        let sections = try await r.service.newReleaseSections()
        #expect(sections.fromYourArtists.isEmpty)
        #expect(sections.fromYourArtistsWait == .limit(until: lift))
        #expect(sections.failed.isEmpty)   // no error strip
        #expect(await r.spotify.artistAlbumCalls.isEmpty)
    }

    @Test func onceTheLimitLiftsTheSameCallFetchesAndNothingWaits() async throws {
        let r = rig()
        r.blockedUntil.mutate { $0 = Self.start.addingTimeInterval(3_600) }
        _ = try await r.service.newReleaseSections()
        r.blockedUntil.mutate { $0 = nil }
        let sections = try await r.service.newReleaseSections()
        #expect(sections.fromYourArtistsWait == nil)
        #expect(await r.spotify.artistAlbumCalls.count == 3)
    }

    @Test func blockedWithEveryArtistFreshInTheCacheDoesNotWait() async throws {
        let r = rig()
        _ = try await r.service.newReleaseSections()             // fills the cache (3 calls)
        r.blockedUntil.mutate { $0 = Self.start.addingTimeInterval(3_600) }
        let sections = try await r.service.newReleaseSections()
        #expect(sections.fromYourArtistsWait == nil)
        #expect(await r.spotify.artistAlbumCalls.count == 3)
    }

    @Test func aLibraryNotLoadedYetWaitsForTheLibrary() async throws {
        let r = rig(artists: 0, loaded: false)
        let sections = try await r.service.newReleaseSections()
        #expect(sections.fromYourArtistsWait == .library)
    }

    @Test func anEmptyLoadedLibraryIsAnAnswer() async throws {
        let r = rig(artists: 0, loaded: true)
        #expect(try await r.service.newReleaseSections().fromYourArtistsWait == nil)
    }

    @Test func failuresThatLeaveTheSectionEmptyWait() async throws {
        let r = rig(artists: 2)
        await r.spotify.set(albums: [], for: "a0")
        await r.spotify.set(failingIDs: ["a1"])
        #expect(try await r.service.newReleaseSections().fromYourArtistsWait == .failed(attempts: 1))
    }

    // MARK: When a waiting section is fetched again

    @Test func aLimitWaitIsOverOnlyOnceTheBlockIsGone() {
        let w = NewReleaseWait.limit(until: Self.start)
        #expect(!w.isOver(artistPagesBlocked: true, libraryLoaded: true, cacheAge: 86_000))
        #expect(w.isOver(artistPagesBlocked: false, libraryLoaded: true, cacheAge: 1))
    }

    /// The test Mac's morning: the library itself was blocked, so the section waited on it. Every
    /// visit while it stays unloaded must not refetch; once it loads, one look.
    @Test func aLibraryWaitIsOverOnlyOnceTheLibraryLoaded() {
        #expect(!NewReleaseWait.library.isOver(artistPagesBlocked: false, libraryLoaded: false, cacheAge: 86_000))
        #expect(NewReleaseWait.library.isOver(artistPagesBlocked: true, libraryLoaded: true, cacheAge: 0))
    }

    @Test func aFailureIsRetriedOnceAfterAnHour() {
        #expect(!NewReleaseWait.failed(attempts: 1).isOver(artistPagesBlocked: false, libraryLoaded: true, cacheAge: 600))
        #expect(NewReleaseWait.failed(attempts: 1).isOver(artistPagesBlocked: false, libraryLoaded: true, cacheAge: 3_600))
        #expect(!NewReleaseWait.failed(attempts: 2).isOver(artistPagesBlocked: false, libraryLoaded: true, cacheAge: 86_000))
        #expect(NewReleaseWait.failed(attempts: 1).following(.failed(attempts: 1)) == .failed(attempts: 2))
        #expect(NewReleaseWait.failed(attempts: 1).following(nil) == .failed(attempts: 1))
        #expect(NewReleaseWait.library.following(.failed(attempts: 1)) == .library)
    }

    // MARK: On disk and on screen

    @Test func theWaitIsSavedAndOldFilesStillRead() throws {
        var s = NewReleaseSections(outThisWeek: [DMake.album("w", artist: "W")])
        s.fromYourArtistsWait = .limit(until: Self.start)
        let back = try JSONDecoder().decode(NewReleaseSections.self, from: JSONEncoder().encode(s))
        #expect(back.fromYourArtistsWait == .limit(until: Self.start))
        let old = #"{"fromYourArtists":[],"outThisWeek":[],"popular":[]}"#
        #expect(try JSONDecoder().decode(NewReleaseSections.self, from: Data(old.utf8)).fromYourArtistsWait == nil)
    }

    @Test func aWaitingEmptySectionKeepsWhatWasOnScreen() {
        let old = NewReleaseSections(fromYourArtists: [DMake.album("m", artist: "M")])
        var fresh = NewReleaseSections(outThisWeek: [DMake.album("w", artist: "W")])
        fresh.fromYourArtistsWait = .limit(until: Self.start)
        let merged = fresh.keepingFailed(from: old)
        #expect(merged.fromYourArtists.map(\.id) == ["m"])
        #expect(merged.fromYourArtistsWait == .limit(until: Self.start))
    }
}

/// Second review, discovery I1: a stale wait on disk made every Home visit refetch New Releases
/// (up to 10 artist-page requests each) once a refetch came back partial, because a partial result
/// is never cached and the disk's wait outranked the newer one in memory.
@Suite struct NewReleaseWaitChoiceTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aFetchAfterTheCachedCopyDecides() {
        let fetched: (wait: NewReleaseWait?, at: Date) = (nil, Self.t0.addingTimeInterval(600))
        #expect(NewReleaseWait.current(cached: .limit(until: Self.t0), cachedAt: Self.t0, fetched: fetched) == nil)
        let stillWaiting: (wait: NewReleaseWait?, at: Date) = (.library, Self.t0.addingTimeInterval(600))
        #expect(NewReleaseWait.current(cached: .limit(until: Self.t0), cachedAt: Self.t0, fetched: stillWaiting) == .library)
    }

    @Test func theCachedCopyDecidesWhenItIsNewerOrNothingWasFetched() {
        #expect(NewReleaseWait.current(cached: .library, cachedAt: Self.t0, fetched: nil) == .library)
        let older: (wait: NewReleaseWait?, at: Date) = (nil, Self.t0.addingTimeInterval(-60))
        #expect(NewReleaseWait.current(cached: .library, cachedAt: Self.t0, fetched: older) == .library)
        #expect(NewReleaseWait.current(cached: nil, cachedAt: nil, fetched: nil) == nil)
    }

    @Test func noCachedCopyUsesTheFetch() {
        let fetched: (wait: NewReleaseWait?, at: Date) = (.failed(attempts: 1), Self.t0)
        #expect(NewReleaseWait.current(cached: nil, cachedAt: nil, fetched: fetched) == .failed(attempts: 1))
    }
}

/// Second review, discovery M5 and M9.
@Suite struct NewFromYourArtistsFetchTests {
    static let start = NewFromYourArtistsWaitTests.start

    func rig(artists: Int) -> NewFromYourArtistsWaitTests.Rig {
        NewFromYourArtistsWaitTests().rig(artists: artists)
    }

    /// M5: every due fetch was already out when the limit tripped. That is the limit (the section
    /// waits for it), never "Couldn't connect", and never the day's answer.
    @Test func aLimitTrippedByTheFirstFetchesWaitsForIt() async throws {
        let r = rig(artists: 3)
        let lift = Self.start.addingTimeInterval(7_200)
        let box = r.blockedUntil
        await r.spotify.set(quotaIDs: ["a0", "a1", "a2"], onQuota: { box.mutate { $0 = lift } })
        let sections = try await r.service.newReleaseSections()
        #expect(sections.fromYourArtistsWait == .limit(until: lift))
        #expect(!sections.failed.contains(.fromYourArtists))
    }

    private static func albums(_ prefix: String, _ n: Int, released: (Int) -> String) -> [Album] {
        (0..<n).map { DMake.album("\(prefix)\($0)", artist: "A0", artistID: "a0", released: released($0)) }
    }

    /// M9: Spotify lists an artist's albums before its singles, newest first (assumed: not
    /// documented). A first page of ten albums all inside the window doesn't settle what's new, so
    /// the next page is read too, from the requests left under the cap.
    @Test func aFullPageOfRecentAlbumsReadsTheNextPage() async throws {
        let r = rig(artists: 1)
        await r.spotify.set(pageSize: 10)
        let recent = DayDate.format(Self.start.addingTimeInterval(-86_400))
        await r.spotify.set(albums: Self.albums("x", 12, released: { _ in recent }), for: "a0")
        let mine = try await r.service.newFromYourArtists(since: Self.start.addingTimeInterval(-30 * 86_400))
        #expect(await r.spotify.artistAlbumOffsets.map(\.1) == [0, 10])
        #expect(mine.count == 12)
    }

    /// A first page that reaches back past the window settles it: no second request.
    @Test func aPageReachingPastTheWindowIsEnough() async throws {
        let r = rig(artists: 1)
        await r.spotify.set(pageSize: 10)
        let recent = DayDate.format(Self.start.addingTimeInterval(-86_400))
        await r.spotify.set(albums: Self.albums("x", 12, released: { $0 == 0 ? recent : "2001-01-01" }), for: "a0")
        _ = try await r.service.newFromYourArtists(since: Self.start.addingTimeInterval(-30 * 86_400))
        #expect(await r.spotify.artistAlbumOffsets.count == 1)
    }

    /// The extra pages stay inside the cap of ten requests a refresh.
    @Test func extraPagesStayUnderTheCap() async throws {
        let r = rig(artists: 10)
        await r.spotify.set(pageSize: 10)
        let recent = DayDate.format(Self.start.addingTimeInterval(-86_400))
        for i in 0..<10 {
            await r.spotify.set(albums: (0..<12).map { DMake.album("x\(i)-\($0)", artist: "A\(i)", artistID: "a\(i)", released: recent) },
                                for: "a\(i)")
        }
        _ = try await r.service.newFromYourArtists(since: Self.start.addingTimeInterval(-30 * 86_400))
        #expect(await r.spotify.artistAlbumCalls.count == DiscoveryService.maxArtistFetches)
    }
}

/// Second review, discovery M2: an empty "New from your artists" that is waiting says so.
@Suite struct NewReleaseWaitNoteTests {
    static let now = NewFromYourArtistsWaitTests.start

    @Test func aLimitWaitSaysUntilWhen() {
        let until = Self.now.addingTimeInterval(3_600)
        let note = NewReleaseWait.limit(until: until).note(now: Self.now)
        #expect(note == UserFacingError.quotaBlocked(.artistPages, until: until, now: Self.now).message)
    }

    @Test func aLimitWithNoTimeStillSaysSo() {
        #expect(NewReleaseWait.limit(until: nil).note(now: Self.now)?.contains("daily limit for artist pages") == true)
    }

    @Test func aLimitThatEndedSaysNothing() {
        #expect(NewReleaseWait.limit(until: Self.now.addingTimeInterval(-1)).note(now: Self.now) == nil)
    }

    @Test func aLibraryWaitSaysSo() {
        #expect(NewReleaseWait.library.note(now: Self.now) == "Waiting for your library to load.")
    }

    @Test func aFailureSaysItTriesAgain() {
        #expect(NewReleaseWait.failed(attempts: 1).note(now: Self.now)
                == "Couldn\u{2019}t check your artists for new albums. RIPdio tries again later.")
    }
}
