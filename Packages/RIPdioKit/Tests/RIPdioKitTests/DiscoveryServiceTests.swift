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

    func setFailingAlbums(_ f: Bool) { failingAlbums = f }

    func set(top: [Track]) { self.top = top }
    func set(topArtists: [Artist]) { topArtistList = topArtists }
    func set(recent: [PlayHistory]) { self.recent = recent }
    func set(albums: [Album], for artistID: String) { albumsByArtist[artistID] = albums }

    func topTracks(range: TimeRange) async throws -> [Track] { top }
    func topArtists(range: TimeRange) async throws -> [Artist] { topArtistList }
    func recentlyPlayed(limit: Int) async throws -> [PlayHistory] { recent }
    func artistAlbums(id: String, groups: [AlbumGroup], offset: Int) async throws -> Page<Album> {
        artistAlbumCalls.append(id)
        if failingAlbums { throw URLError(.notConnectedToInternet) }
        return Make.page(albumsByArtist[id] ?? [])
    }
}

/// Last.fm answers by artist or tag name.
actor FakeLastFM: LastFMDiscovering {
    var similar: [String: [String]] = [:]
    var topAlbum: [String: String] = [:]
    var chart: [String] = []
    var tags: [String] = []
    var tagAlbums: [String: [LFAlbum]] = [:]
    var listeners: [String: Int] = [:]
    private(set) var listenerLookups: [String] = []

    func set(similar: [String], for artist: String) { self.similar[artist] = similar }
    func set(topAlbum: String, for artist: String) { self.topAlbum[artist] = topAlbum }
    func set(chart: [String]) { self.chart = chart }
    func set(listeners: [String: Int]) { self.listeners = listeners }

    func chartTopArtists(limit: Int) async throws -> [LFArtist] { chart.map { LFArtist(name: $0, mbid: nil) } }
    func similarArtists(_ name: String, limit: Int) async throws -> [LFArtist] {
        (similar[name] ?? []).map { LFArtist(name: $0, mbid: nil) }
    }
    func artistTopAlbums(_ name: String, limit: Int) async throws -> [LFAlbum] {
        topAlbum[name].map { [LFAlbum(artist: name, name: $0)] } ?? []
    }
    func topTags(limit: Int) async throws -> [String] { tags }
    func topAlbums(tag: String, limit: Int) async throws -> [LFAlbum] { tagAlbums[tag] ?? [] }
    func artistListeners(_ name: String) async throws -> Int? {
        listenerLookups.append(name)
        return listeners[name]
    }
}

/// Resolves by "artist|title"; anything not listed is unresolved.
struct FakeResolver: AlbumResolving {
    let known: [String: Album]
    func albums(_ list: [ExternalAlbum]) async -> [Album?] { list.map { known["\($0.artist)|\($0.title)"] } }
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
        let lastFM: FakeLastFM
    }

    func rig(lastFM hasKey: Bool = true, resolver: FakeResolver = FakeResolver(known: [:]),
             library: LibrarySnapshot = LibrarySnapshot(), playLog: PlayLog? = nil,
             outThisWeek: @escaping @Sendable () async throws -> [Album] = { [] },
             popular: @escaping @Sendable () async throws -> [ExternalAlbum] = { [] },
             now: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> Rig {
        let spotify = FakeDiscoverySpotify()
        let lfm = FakeLastFM()
        let service = DiscoveryService(spotify: spotify, lastFM: { hasKey ? lfm : nil }, resolver: resolver,
                                       library: { library }, playLog: playLog,
                                       outThisWeek: outThisWeek, popularNew: popular, now: { now })
        return Rig(service: service, spotify: spotify, lastFM: lfm)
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

    @Test func trendingEveryoneWithoutLastFMKeyThrowsMissing() async {
        let r = rig(lastFM: false)
        await #expect(throws: DiscoveryError.lastfmMissing) { try await r.service.trending(scope: .everyone) }
    }

    @Test func trendingEveryoneResolvesChartArtistsTopAlbums() async throws {
        let hit = DMake.album("h", artist: "Big")
        let r = rig(resolver: FakeResolver(known: ["Big|Hit": hit]))
        await r.lastFM.set(chart: ["Big", "Unknown"])
        await r.lastFM.set(topAlbum: "Hit", for: "Big")
        await r.lastFM.set(topAlbum: "Nope", for: "Unknown")
        #expect(try await r.service.trending(scope: .everyone) == [hit])
    }

    // MARK: Recommendations

    @Test func recommendationsExcludeSavedAlbumsAndFollowedArtists() async throws {
        let saved = DMake.album("s", artist: "Sim1")
        let fresh = DMake.album("f", artist: "Sim2")
        let followedAlbum = DMake.album("g", artist: "Followed")
        let library = LibrarySnapshot(savedAlbums: [saved], followedArtists: [Make.artist("ar-Followed", "Followed")])
        let r = rig(resolver: FakeResolver(known: ["Sim1|S": saved, "Sim2|F": fresh, "Followed|G": followedAlbum]),
                    library: library)
        await r.spotify.set(topArtists: [Make.artist("seed", "Seed")])
        await r.lastFM.set(similar: ["Sim1", "Sim2", "Followed"], for: "Seed")
        await r.lastFM.set(topAlbum: "S", for: "Sim1")
        await r.lastFM.set(topAlbum: "F", for: "Sim2")
        await r.lastFM.set(topAlbum: "G", for: "Followed")
        #expect(try await r.service.recommendations() == [fresh])
    }

    @Test func recommendationsWithoutLastFMKeyThrowsMissing() async {
        let r = rig(lastFM: false)
        await #expect(throws: DiscoveryError.lastfmMissing) { try await r.service.recommendations() }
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

    @Test func discoveryCacheNeverStoresEmptyResults() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dcache-\(UUID().uuidString)")
        let cache = DiscoveryCache(directory: dir)
        cache.store([Album](), key: "empty")
        #expect(cache.load([Album].self, key: "empty") == nil)
    }
}
