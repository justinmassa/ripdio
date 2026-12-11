import Foundation
import Testing
@testable import RIPdioKit

/// Scripted Spotify reads for discovery.
actor FakeDiscoverySpotify: DiscoverySpotifyAPI {
    var top: [Track] = []
    var topArtistList: [Artist] = []
    var recent: [PlayHistory] = []
    var albumsByArtist: [String: [Album]] = [:]
    private(set) var artistAlbumCalls: [String] = []
    var failingAlbums = false
    var failingIDs: Set<String> = []
    let inFlight = InFlight()

    func setFailingAlbums(_ f: Bool) { failingAlbums = f }
    func set(failingIDs: Set<String>) { self.failingIDs = failingIDs }

    func set(top: [Track]) { self.top = top }
    func set(topArtists: [Artist]) { topArtistList = topArtists }
    func set(recent: [PlayHistory]) { self.recent = recent }
    func set(albums: [Album], for artistID: String) { albumsByArtist[artistID] = albums }

    func topTracks(range: TimeRange) async throws -> [Track] { top }
    func topArtists(range: TimeRange) async throws -> [Artist] { topArtistList }
    func recentlyPlayed(limit: Int) async throws -> [PlayHistory] { recent }
    /// When set, pages are this size and `offset` is honoured (Spotify's 10 a page).
    var pageSize: Int?
    func set(pageSize: Int?) { self.pageSize = pageSize }
    private(set) var artistAlbumOffsets: [(String, Int)] = []
    /// These artists answer with Spotify's daily limit; `onQuota` records the block.
    var quotaIDs: Set<String> = []
    var onQuota: (@Sendable () -> Void)?
    func set(quotaIDs: Set<String>, onQuota: @escaping @Sendable () -> Void) { self.quotaIDs = quotaIDs; self.onQuota = onQuota }

    func artistAlbums(id: String, groups: [AlbumGroup], offset: Int) async throws -> Page<Album> {
        artistAlbumCalls.append(id)
        artistAlbumOffsets.append((id, offset))
        await inFlight.enter()
        try? await Task.sleep(for: .milliseconds(5))
        await inFlight.leave()
        if quotaIDs.contains(id) {
            onQuota?()
            throw SpotifyError.rateLimited(retryAfter: 3_600, quotaExceeded: true)
        }
        if failingAlbums || failingIDs.contains(id) { throw URLError(.notConnectedToInternet) }
        let all = albumsByArtist[id] ?? []
        guard let pageSize else { return Make.page(all) }
        let slice = Array(all.dropFirst(offset).prefix(pageSize))
        return Page(items: slice, next: offset + slice.count < all.count ? URL(string: "https://api.spotify.com/next") : nil,
                    total: all.count)
    }
}

/// ListenBrainz sitewide stats, scripted; records every call.
actor FakeListenBrainz: ListenBrainzDiscovering {
    var groups: [LBReleaseGroup] = []
    var popularity: [String: Int] = [:]
    var error: Error?
    var popularityError: Error?
    private(set) var releaseGroupCalls: [(range: LBRange, count: Int, offset: Int)] = []
    private(set) var popularityCalls: [[String]] = []
    private(set) var artistCalls = 0

    func set(releaseGroups: [LBReleaseGroup]) { groups = releaseGroups }
    func set(popularity: [String: Int]) { self.popularity = popularity }
    func set(error: Error?) { self.error = error }
    func set(popularityError: Error?) { self.popularityError = popularityError }
    var totalCalls: Int { releaseGroupCalls.count + popularityCalls.count + artistCalls }

    func sitewideTopReleaseGroups(range: LBRange, count: Int, offset: Int) async throws -> [LBReleaseGroup] {
        releaseGroupCalls.append((range, count, offset))
        if let error { throw error }
        return Array(groups.dropFirst(offset).prefix(count))
    }
    func sitewideTopArtists(range: LBRange, count: Int) async throws -> [LBArtist] { artistCalls += 1; return [] }
    func releaseGroupPopularity(_ mbids: [String]) async throws -> [String: Int] {
        popularityCalls.append(mbids)
        if let popularityError { throw popularityError }
        return popularity
    }
}

/// MusicBrainz tag search, scripted.
actor FakeGenres: GenreAlbumSearching {
    var result: [LBReleaseGroup] = []
    private(set) var calls: [(tag: String, limit: Int)] = []
    func set(_ r: [LBReleaseGroup]) { result = r }
    func releaseGroups(tag: String, limit: Int) async throws -> [LBReleaseGroup] {
        calls.append((tag, limit))
        return Array(result.prefix(limit))
    }
}

/// Resolves by "artist|title"; anything not listed is a miss, anything in `failing` a failure.
final class FakeResolver: AlbumResolving, @unchecked Sendable {
    let known: [String: Album]
    let failing: Set<String>
    private let lock = NSLock()
    private var _missTTLs: [TimeInterval?] = []
    var missTTLs: [TimeInterval?] { lock.withLock { _missTTLs } }

    init(known: [String: Album], failing: Set<String> = []) { self.known = known; self.failing = failing }

    func resolve(_ list: [ExternalAlbum], missTTL: TimeInterval?) async -> [AlbumResolution] {
        lock.withLock { _missTTLs.append(missTTL) }
        return list.map {
            let key = "\($0.artist)|\($0.title)"
            if failing.contains(key) { return .failed }
            return known[key].map { .found($0) } ?? .miss
        }
    }
}

/// Counts concurrent artist-album calls.
actor InFlight {
    private(set) var now = 0
    private(set) var peak = 0
    func enter() { now += 1; peak = max(peak, now) }
    func leave() { now -= 1 }
}

enum DMake {
    static func album(_ id: String, artist: String, artistID: String? = nil, released: String = "2020-01-01") -> Album {
        let aid = artistID ?? "ar-\(artist)"
        let json = #"{"id":"\#(id)","name":"Album \#(id)","uri":"spotify:album:\#(id)","artists":[{"id":"\#(aid)","name":"\#(artist)","uri":"spotify:artist:\#(aid)"}],"images":[],"releaseDate":"\#(released)","totalTracks":10,"albumType":"album"}"#
        return try! SpotifyAPI.decoder.decode(Album.self, from: Data(json.utf8))
    }

    static func trackJSON(_ id: String, album: String, artist: String = "A") -> String {
        #"{"id":"\#(id)","name":"T\#(id)","uri":"spotify:track:\#(id)","duration_ms":1000,"track_number":1,"explicit":false,"artists":[{"id":"ar-\#(artist)","name":"\#(artist)","uri":"spotify:artist:ar-\#(artist)"}],"album":{"id":"\#(album)","name":"Album \#(album)","uri":"spotify:album:\#(album)","images":[{"url":"https://i.scdn.co/\#(album)","width":300,"height":300}]}}"#
    }

    static func track(_ id: String, album: String, artist: String = "A") -> Track {
        try! SpotifyAPI.decoder.decode(Track.self, from: Data(trackJSON(id, album: album, artist: artist).utf8))
    }

    static func history(_ id: String, album: String, at: String, context: String?) -> PlayHistory {
        let ctx = context.map { #"{"uri":"\#($0)","type":"\#($0.split(separator: ":")[1])"}"# } ?? "null"
        let json = #"{"track":\#(trackJSON(id, album: album)),"played_at":"\#(at)","context":\#(ctx)}"#
        return try! SpotifyAPI.decoder.decode(PlayHistory.self, from: Data(json.utf8))
    }

    static func playlist(_ id: String) -> Playlist {
        let json = #"{"id":"\#(id)","name":"Playlist \#(id)","uri":"spotify:playlist:\#(id)","owner":{"id":"me"},"images":[],"items":{"total":5}}"#
        return try! SpotifyAPI.decoder.decode(Playlist.self, from: Data(json.utf8))
    }
}

@Suite struct DiscoveryServiceTests {
    struct Rig {
        let service: DiscoveryService
        let spotify: FakeDiscoverySpotify
        let lb: FakeListenBrainz
        let genres: FakeGenres
    }

    func rig(resolver: any AlbumResolving = FakeResolver(known: [:]),
             library: LibrarySnapshot = LibrarySnapshot(), playLog: PlayLog? = nil,
             outThisWeek: @escaping @Sendable () async throws -> [Album] = { [] },
             popular: @escaping @Sendable () async throws -> [ExternalAlbum] = { [] },
             limiter: RequestLimiter = RequestLimiter(permits: 4),
             now: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> Rig {
        let spotify = FakeDiscoverySpotify()
        let lb = FakeListenBrainz()
        let genres = FakeGenres()
        let service = DiscoveryService(spotify: spotify, listenBrainz: lb, genres: genres, resolver: resolver,
                                       library: { library }, playLog: playLog,
                                       outThisWeek: outThisWeek, popularNew: popular, limiter: limiter, now: { now },
                                       quotaBlockedUntil: { nil })
        return Rig(service: service, spotify: spotify, lb: lb, genres: genres)
    }

    // MARK: Trending

    @Test func trendingYouRanksAlbumsByTopTrackCount() async throws {
        let r = rig()
        await r.spotify.set(top: [
            DMake.track("1", album: "x"), DMake.track("2", album: "y"), DMake.track("3", album: "y"),
            DMake.track("4", album: "z"), DMake.track("5", album: "y"), DMake.track("6", album: "z"),
        ])
        let albums = try await r.service.trending(scope: .you)
        #expect(albums.map(\.id) == ["y", "z", "x"])
        #expect(albums.first?.artists.first?.name == "A")
        #expect(albums.first?.images.first?.url == "https://i.scdn.co/y")
    }

    static func groups(_ n: Int) -> [LBReleaseGroup] {
        (0..<n).map { LBReleaseGroup(artist: "Artist \($0)", title: "Title \($0)", mbid: "mb\($0)") }
    }
    static func known(_ n: Int) -> [String: Album] {
        Dictionary(uniqueKeysWithValues: (0..<n).map { ("Artist \($0)|Title \($0)", DMake.album("id\($0)", artist: "Artist \($0)")) })
    }

    @Test func trendingEveryoneUsesSitewideReleaseGroups() async throws {
        let r = rig(resolver: FakeResolver(known: Self.known(48)))
        await r.lb.set(releaseGroups: Self.groups(48))
        let list = try await r.service.trendingEveryone()
        let call = try #require(await r.lb.releaseGroupCalls.first)
        #expect(call.range == .thisWeek)
        #expect(call.count == 48)
        #expect(call.offset == 0)
        #expect(list.albums.count == 24)
        #expect(list.pending.count == 24)
        #expect(list.albums.map(\.id) == (0..<24).map { "id\($0)" })
        #expect(list.pending.first?.artist == "Artist 24")
        #expect(list.pending.first?.title == "Title 24")
    }

    @Test func trendingEveryoneNotReady() async {
        let r = rig()
        await r.lb.set(error: DiscoveryError.listenBrainzNotReady)
        await #expect(throws: DiscoveryError.listenBrainzNotReady) { try await r.service.trendingEveryone() }
    }

    @Test func trendingEveryoneResolutionFailureIsPartialLazy() async {
        let r = rig(resolver: FakeResolver(known: Self.known(2), failing: ["Artist 2|Title 2"]))
        await r.lb.set(releaseGroups: Self.groups(3))
        do {
            _ = try await r.service.trendingEveryone()
            Issue.record("expected partialLazy")
        } catch DiscoveryError.partialLazy(let list) {
            #expect(list.albums.map(\.id) == ["id0", "id1"])
            #expect(list.pending.map(\.title) == ["Title 2"])
        } catch { Issue.record("wrong error \(error)") }
    }

    // MARK: Browse

    @Test func browseGenresNoNetwork() async {
        let r = rig()
        #expect(r.service.browseGenres() == BrowseGenres.all)
        #expect(await r.lb.totalCalls == 0)
        #expect(await r.genres.calls.isEmpty)
    }

    static func tagGroups(_ n: Int) -> [LBReleaseGroup] {
        (0..<n).map { LBReleaseGroup(artist: "Artist \($0)", title: "Title \($0)", mbid: "mb\($0)") }
    }

    @Test func genreRankedByPopularity() async throws {
        let r = rig(resolver: FakeResolver(known: Self.known(2)))
        await r.genres.set([LBReleaseGroup(artist: "Artist 0", title: "Title 0", mbid: "a"),
                            LBReleaseGroup(artist: "Artist 1", title: "Title 1", mbid: "b")])
        await r.lb.set(popularity: ["b": 900, "a": 10])
        let list = try await r.service.albums(forGenre: "shoegaze")
        #expect(list.albums.map(\.id) == ["id1", "id0"])
        let call = try #require(await r.genres.calls.first)
        #expect(call.tag == "shoegaze")
        #expect(call.limit == 100)
    }

    @Test func genrePopularityFailureKeepsMBOrder() async throws {
        let r = rig(resolver: FakeResolver(known: Self.known(2)))
        await r.genres.set([LBReleaseGroup(artist: "Artist 0", title: "Title 0", mbid: "a"),
                            LBReleaseGroup(artist: "Artist 1", title: "Title 1", mbid: "b")])
        await r.lb.set(popularityError: DiscoveryError.network)
        #expect(try await r.service.albums(forGenre: "x").albums.map(\.id) == ["id0", "id1"])
    }

    @Test func genreFirstPageIs20AndKeeps60() async throws {
        let r = rig(resolver: FakeResolver(known: Self.known(100)))
        await r.genres.set(Self.tagGroups(100))
        let list = try await r.service.albums(forGenre: "rock")
        #expect(list.albums.count == 20)
        #expect(list.pending.count == 40)
    }

    @Test func moreResolvesNext20() async throws {
        let r = rig(resolver: FakeResolver(known: Self.known(100)))
        await r.genres.set(Self.tagGroups(100))
        let first = try await r.service.albums(forGenre: "rock")
        let second = try await r.service.more(first)
        #expect(second.albums.count == 40)
        #expect(second.pending.count == 20)
        #expect(second.albums.map(\.id) == (0..<40).map { "id\($0)" })
    }

    // MARK: New releases

    @Test func newReleasesPutsYourArtistsFirstDeduplicatesAndDropsUnresolved() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15
        let mine = DMake.album("m", artist: "Mine", artistID: "mine", released: "2027-01-10")
        let old = DMake.album("o", artist: "Mine", artistID: "mine", released: "2026-06-01")
        let yearOnly = DMake.album("yr", artist: "Mine", artistID: "mine", released: "2027")
        let mbAlbum = DMake.album("mb", artist: "MB")
        let popularHit = DMake.album("p", artist: "Pop")
        let library = LibrarySnapshot(followedArtists: [Make.artist("mine", "Mine")])
        let r = rig(resolver: FakeResolver(known: ["Pop|P": popularHit, "Mine|M": mine]),
                    library: library,
                    outThisWeek: { [mine, mbAlbum] },
                    popular: { [ExternalAlbum(artist: "Mine", title: "M", releaseDate: nil, upc: nil),
                                ExternalAlbum(artist: "Gone", title: "Unresolved", releaseDate: nil, upc: nil),
                                ExternalAlbum(artist: "Pop", title: "P", releaseDate: nil, upc: nil)] },
                    now: now)
        await r.spotify.set(albums: [old, mine, yearOnly], for: "mine")

        let sections = try await r.service.newReleaseSections()
        #expect(sections.fromYourArtists == [mine])
        #expect(sections.outThisWeek == [mbAlbum])
        #expect(sections.popular == [popularHit])
        #expect(try await r.service.newReleases().map(\.id) == ["m", "mb", "p"])
    }

    @Test func newFromYourArtistsUsesFollowedAndSavedAlbumArtistsOnce() async throws {
        let saved = DMake.album("s", artist: "Saved", artistID: "saved")
        let library = LibrarySnapshot(savedAlbums: [saved, saved],
                                      followedArtists: [Make.artist("fol", "Fol"), Make.artist("saved", "Saved")])
        let r = rig(library: library)
        _ = try await r.service.newFromYourArtists(since: Date(timeIntervalSince1970: 0))
        #expect(await r.spotify.artistAlbumCalls.sorted() == ["fol", "saved"])
    }

    @Test func newFromYourArtistsThrowsWhenEveryArtistCallFails() async {
        let r = rig(library: LibrarySnapshot(followedArtists: [Make.artist("a", "A"), Make.artist("b", "B")]))
        await r.spotify.setFailingAlbums(true)
        await #expect(throws: (any Error).self) { try await r.service.newFromYourArtists(since: .distantPast) }
    }

    @Test func newFromYourArtistsWithNoArtistsIsEmptyNotAnError() async throws {
        let r = rig()
        #expect(try await r.service.newFromYourArtists(since: .distantPast).isEmpty)
    }

    @Test func newReleaseSectionsReportWhichSectionsFailed() async throws {
        let pop = DMake.album("p", artist: "Pop")
        let r = rig(resolver: FakeResolver(known: ["Pop|P": pop]),
                    library: LibrarySnapshot(followedArtists: [Make.artist("a", "A")]),
                    outThisWeek: { throw DiscoveryError.network },
                    popular: { [ExternalAlbum(artist: "Pop", title: "P", releaseDate: nil, upc: nil)] })
        let sections = try await r.service.newReleaseSections()
        #expect(sections.failed == [.outThisWeek])
        #expect(sections.popular == [pop])
    }

    @Test func newReleaseSectionsThrowWhenEverySourceFails() async {
        let r = rig(library: LibrarySnapshot(followedArtists: [Make.artist("a", "A")]),
                    outThisWeek: { throw DiscoveryError.network }, popular: { throw DiscoveryError.network })
        await r.spotify.setFailingAlbums(true)
        await #expect(throws: (any Error).self) { try await r.service.newReleaseSections() }
    }

    @Test func failedSectionsKeepThePreviousResults() {
        let old = NewReleaseSections(fromYourArtists: [DMake.album("m", artist: "M")],
                                     outThisWeek: [DMake.album("w", artist: "W")],
                                     popular: [DMake.album("p", artist: "P")])
        var fresh = NewReleaseSections(fromYourArtists: [], outThisWeek: [], popular: [DMake.album("q", artist: "Q")])
        fresh.failed = [.outThisWeek]
        let merged = fresh.keepingFailed(from: old)
        #expect(merged.fromYourArtists.isEmpty)
        #expect(merged.outThisWeek.map(\.id) == ["w"])
        #expect(merged.popular.map(\.id) == ["q"])
        #expect(merged.failed == [.outThisWeek])
    }

    @Test func artistAlbumCallsShareTheSpotifyLimiter() async throws {
        let artists = (0..<10).map { Make.artist("a\($0)", "A\($0)") }
        let r = rig(library: LibrarySnapshot(followedArtists: artists), limiter: RequestLimiter(permits: 2))
        _ = try await r.service.newFromYourArtists(since: .distantPast)
        #expect(await r.spotify.inFlight.peak <= 2)
        #expect(await r.spotify.artistAlbumCalls.count == 10)
    }

    @Test func popularIsCappedAtFortyAndResolvedWithShortMissTTL() async throws {
        let c = CountingResolver()
        let r3 = DiscoveryService(spotify: FakeDiscoverySpotify(), listenBrainz: FakeListenBrainz(), genres: FakeGenres(), resolver: c,
                                  library: { LibrarySnapshot() }, playLog: nil,
                                  popularNew: { (0..<100).map { ExternalAlbum(artist: "P\($0)", title: "T", releaseDate: nil, upc: nil) } })
        _ = try? await r3.newReleaseSections()
        #expect(c.sizes == [40])
        #expect(c.missTTLs == [86_400])
    }

    @Test func cancelledArtistPollingThrowsCancellation() async {
        let r = rig(library: LibrarySnapshot(followedArtists: [Make.artist("a", "A")]))
        await r.spotify.setFailingAlbums(true)
        let service = r.service
        let task = Task { try await service.newFromYourArtists(since: .distantPast) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func failedSectionWithNothingBeforeKeepsTheNewResult() {
        var fresh = NewReleaseSections(popular: [DMake.album("q", artist: "Q")])
        fresh.failed = [.popular]
        #expect(fresh.keepingFailed(from: NewReleaseSections()).popular.map(\.id) == ["q"])
    }

    // MARK: Refresh policy

    @Test func refreshPolicyHonoursTTLForceAndBackoff() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let p = RefreshPolicy(backoff: 120)
        #expect(p.shouldFetch(cacheAge: nil, ttl: 60, lastFailure: nil, force: false, now: now))
        #expect(!p.shouldFetch(cacheAge: 30, ttl: 60, lastFailure: nil, force: false, now: now))
        #expect(p.shouldFetch(cacheAge: 90, ttl: 60, lastFailure: nil, force: false, now: now))
        #expect(!p.shouldFetch(cacheAge: 90, ttl: 60, lastFailure: now.addingTimeInterval(-60), force: false, now: now))
        #expect(p.shouldFetch(cacheAge: 90, ttl: 60, lastFailure: now.addingTimeInterval(-121), force: false, now: now))
        #expect(p.shouldFetch(cacheAge: 30, ttl: 60, lastFailure: now.addingTimeInterval(-1), force: true, now: now))
    }

    @Test func refreshPolicyReadsCacheAgeWithInjectedClock() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dpol-\(UUID().uuidString)")
        let clock = Clock()
        let cache = DiscoveryCache(directory: dir, now: { clock.now })
        cache.store(["x"], key: "tags")
        let p = RefreshPolicy()
        #expect(!p.shouldFetch(cacheAge: cache.load([String].self, key: "tags")?.age, ttl: 86_400,
                               lastFailure: nil, force: false, now: clock.now))
        clock.advance(days: 1.1)
        #expect(p.shouldFetch(cacheAge: cache.load([String].self, key: "tags")?.age, ttl: 86_400,
                              lastFailure: nil, force: false, now: clock.now))
    }

    // MARK: Keep listening

    @Test func keepListeningMergesPlayLogAndRecentlyPlayedWithoutDuplicates() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("discovery-\(UUID().uuidString)")
        let log = PlayLog(directory: dir)
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        log.append(QueueItem(kind: .album(id: "x"), title: "Album x", trackURIs: ["spotify:track:1"]),
                   at: base.addingTimeInterval(-100))
        log.append(QueueItem(kind: .playlist(id: "p"), title: "Playlist p", trackURIs: ["spotify:track:2"]),
                   at: base.addingTimeInterval(-300))
        log.append(QueueItem(kind: .track(id: "t"), title: "Lone song", trackURIs: ["spotify:track:t"]),
                   at: base.addingTimeInterval(-50))
        let library = LibrarySnapshot(playlists: [DMake.playlist("q")])
        let r = rig(library: library, playLog: log, now: base)
        // Times as ISO strings: base - 10 is the newest, base - 200 sits between the two log items.
        await r.spotify.set(recent: [
            DMake.history("a", album: "y", at: "2027-01-15T07:59:50.000Z", context: "spotify:album:y"),
            DMake.history("b", album: "x", at: "2027-01-15T07:59:55Z", context: "spotify:album:x"),
            DMake.history("c", album: "z", at: "2027-01-15T07:56:40Z", context: "spotify:playlist:q"),
            DMake.history("d", album: "w", at: "2027-01-15T07:50:00Z", context: "spotify:playlist:notmine"),
            DMake.history("e", album: "v", at: "2027-01-15T07:40:00Z", context: nil),
        ])
        let items = try await r.service.keepListening()
        #expect(items.map(\.kind) == [.album(id: "x"), .album(id: "y"), .playlist(id: "q"), .playlist(id: "p")])
        let y = try #require(items.first { $0.kind == .album(id: "y") })
        #expect(y.title == "Album y")
        #expect(y.subtitle == "A")
        #expect(y.artURL?.absoluteString == "https://i.scdn.co/y")
    }

    // MARK: Disk cache

    @Test func discoveryCacheRoundTripsAndAges() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dcache-\(UUID().uuidString)")
        let clock = Clock()
        let cache = DiscoveryCache(directory: dir, now: { clock.now })
        let album = DMake.album("c", artist: "C")
        let item = QueueItem(kind: .album(id: "c"), title: "C", trackURIs: [])
        cache.store([album], key: "albums")
        cache.store([item], key: "items")
        clock.advance(days: 0.5)
        let hit = try #require(cache.load([Album].self, key: "albums"))
        #expect(hit.value == [album])
        #expect(abs(hit.age - 43_200) < 1)
        #expect(cache.load([QueueItem].self, key: "items")?.value == [item])
        #expect(cache.load([Album].self, key: "missing") == nil)
    }

    @Test func removingAccountDataKeepsGenericSections() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dcache-\(UUID().uuidString)")
        let cache = DiscoveryCache(directory: dir)
        let albums = [DMake.album("1", artist: "A")]
        let item = QueueItem(kind: .album(id: "1"), title: "T", subtitle: "S", artURL: nil, trackURIs: ["spotify:track:1"])
        cache.store([item], key: "keep-listening")
        cache.store(albums, key: "trending-you")
        cache.store(albums, key: "trending-everyone")
        cache.store(albums, key: "recommendations")
        cache.store(NewReleaseSections(fromYourArtists: albums, outThisWeek: [], popular: []), key: "new-releases")
        cache.store(["rock"], key: "tags")
        cache.store(albums, key: "tag-rock")
        cache.removeAccountData()
        #expect(cache.load([QueueItem].self, key: "keep-listening") == nil)
        #expect(cache.load([Album].self, key: "trending-you") == nil)
        #expect(cache.load([Album].self, key: "recommendations") == nil)
        #expect(cache.load(NewReleaseSections.self, key: "new-releases") == nil)
        #expect(cache.load([Album].self, key: "trending-everyone") != nil)
        #expect(cache.load([String].self, key: "tags") != nil)
        #expect(cache.load([Album].self, key: "tag-rock") != nil)
    }

    @Test func discoveryCacheNeverStoresEmptyResults() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dcache-\(UUID().uuidString)")
        let cache = DiscoveryCache(directory: dir)
        cache.store([Album](), key: "empty")
        #expect(cache.load([Album].self, key: "empty") == nil)
    }
}

/// Records each resolve call's size and miss TTL.
final class CountingResolver: AlbumResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var _sizes: [Int] = []
    private var _ttls: [TimeInterval?] = []
    var sizes: [Int] { lock.withLock { _sizes } }
    var missTTLs: [TimeInterval?] { lock.withLock { _ttls } }
    func resolve(_ list: [ExternalAlbum], missTTL: TimeInterval?) async -> [AlbumResolution] {
        lock.withLock { _sizes.append(list.count); _ttls.append(missTTL) }
        return list.map { _ in .miss }
    }
}

@Suite struct DiscoveryCacheStaleTests {
    /// The genre page falls back to a cached list that is past its TTL when a refresh fails:
    /// the cache returns it whatever its age; only the model's TTL decides when to refetch.
    @Test func oldCopyStillLoads() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stale-\(UUID().uuidString)")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let box = LockedBox(t0)
        let cache = DiscoveryCache(directory: dir, now: { box.value })
        let list = LazyAlbums(pending: [ExternalAlbum(artist: "A", title: "B", releaseDate: nil, upc: nil)])
        cache.store(list, key: DiscoveryCache.Key.genre("rock"))
        box.mutate { $0 = t0.addingTimeInterval(30 * 86_400) }
        let hit = try #require(cache.load(LazyAlbums.self, key: DiscoveryCache.Key.genre("rock")))
        #expect(hit.age > 7 * 86_400)
        #expect(hit.value == list)
    }
}
