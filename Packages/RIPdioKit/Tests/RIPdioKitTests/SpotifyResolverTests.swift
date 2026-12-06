import Foundation
import Testing
@testable import RIPdioKit

/// Scripted search: answers by exact query string, records every call.
actor FakeSearch: SpotifySearching {
    var answers: [String: SearchResults] = [:]
    private(set) var queries: [String] = []
    private(set) var types: [[SearchType]] = []
    private(set) var inFlight = 0
    private(set) var maxInFlight = 0
    var failing = false
    var delay: Duration = .zero

    func set(_ q: String, _ r: SearchResults) { answers[q] = r }
    func setFailing(_ f: Bool) { failing = f }
    func setDelay(_ d: Duration) { delay = d }

    func search(_ q: String, types t: [SearchType], offset: Int) async throws -> SearchResults {
        queries.append(q); types.append(t)
        inFlight += 1; maxInFlight = max(maxInFlight, inFlight)
        defer { inFlight -= 1 }
        if delay > .zero { try await Task.sleep(for: delay) }
        if failing { throw URLError(.notConnectedToInternet) }
        return answers[q] ?? SearchResults(albums: nil, artists: nil, tracks: nil, playlists: nil)
    }
}

enum Make {
    static func album(_ id: String, _ name: String, artist: String, upc: String? = nil) -> Album {
        let u = upc.map { #","upc":"\#($0)""# } ?? ""
        let json = #"{"id":"\#(id)","name":"\#(name)","uri":"spotify:album:\#(id)","artists":[{"id":"ar\#(id)","name":"\#(artist)","uri":"spotify:artist:ar\#(id)"}],"images":[],"releaseDate":"2020-01-01","totalTracks":10,"albumType":"album"\#(u)}"#
        return try! SpotifyAPI.decoder.decode(Album.self, from: Data(json.utf8))
    }
    static func track(_ id: String, _ name: String, artist: String) -> Track {
        let json = #"{"id":"\#(id)","name":"\#(name)","uri":"spotify:track:\#(id)","duration_ms":1000,"track_number":1,"explicit":false,"artists":[{"id":"a","name":"\#(artist)","uri":"spotify:artist:a"}]}"#
        return try! SpotifyAPI.decoder.decode(Track.self, from: Data(json.utf8))
    }
    static func artist(_ id: String, _ name: String) -> Artist {
        let json = #"{"id":"\#(id)","name":"\#(name)","uri":"spotify:artist:\#(id)","images":[],"genres":[]}"#
        return try! SpotifyAPI.decoder.decode(Artist.self, from: Data(json.utf8))
    }
    static func page<T: Codable & Sendable>(_ items: [T]) -> Page<T> { Page(items: items, next: nil, total: items.count) }
    static func albums(_ a: [Album]) -> SearchResults { SearchResults(albums: page(a), artists: nil, tracks: nil, playlists: nil) }
    static func tracks(_ t: [Track]) -> SearchResults { SearchResults(albums: nil, artists: nil, tracks: page(t), playlists: nil) }
    static func artists(_ a: [Artist]) -> SearchResults { SearchResults(albums: nil, artists: page(a), tracks: nil, playlists: nil) }
}

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { t } }
    func advance(days: Double) { lock.withLock { t += days * 86_400 } }
}

@Suite struct SpotifyResolverTests {
    func tmp() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("resolver-\(UUID().uuidString)")
    }

    func make(_ fake: FakeSearch, dir: URL? = nil, clock: Clock = Clock()) -> SpotifyResolver {
        SpotifyResolver(search: fake, cacheDirectory: dir ?? tmp(), now: { clock.now })
    }

    static let query = #"album:"OK Computer" artist:"Radiohead""#

    @Test func albumUsesFieldQueryAndPicksExactMatch() async {
        let fake = FakeSearch()
        await fake.set(Self.query, Make.albums([
            Make.album("1", "OK Computer OKNOTOK", artist: "Radiohead"),
            Make.album("2", "OK Computer", artist: "Radiohead Tribute"),
            Make.album("3", "OK Computer (Deluxe Edition)", artist: "Radiohead"),
        ]))
        let r = make(fake)
        let a = await r.album(artist: "Radiohead", title: "OK Computer", upc: nil)
        #expect(a?.id == "3")
        #expect(await fake.queries == [Self.query])
        #expect(await fake.types == [[.album]])
    }

    @Test func albumNilWhenNoArtistMatches() async {
        let fake = FakeSearch()
        await fake.set(Self.query, Make.albums([
            Make.album("1", "OK Computer", artist: "Radiohead Karaoke"),
            Make.album("2", "OK Computer", artist: "Someone Else"),
        ]))
        #expect(await make(fake).album(artist: "Radiohead", title: "OK Computer", upc: nil) == nil)
    }

    @Test func albumNilWhenArtistMatchesButTitleDoesNot() async {
        let fake = FakeSearch()
        await fake.set(Self.query, Make.albums([Make.album("1", "Kid A", artist: "Radiohead")]))
        #expect(await make(fake).album(artist: "Radiohead", title: "OK Computer", upc: nil) == nil)
    }

    @Test func albumArtistMatchIgnoresCaseDiacriticsAndThe() async {
        let fake = FakeSearch()
        await fake.set(#"album:"Rumours" artist:"The Beyoncé""#,
                       Make.albums([Make.album("1", "Rumours", artist: "beyonce")]))
        #expect(await make(fake).album(artist: "The Beyoncé", title: "Rumours", upc: nil)?.id == "1")
    }

    @Test func upcMatchWinsOverEarlierNameMatch() async {
        let fake = FakeSearch()
        await fake.set(Self.query, Make.albums([
            Make.album("1", "OK Computer", artist: "Radiohead", upc: "111"),
            Make.album("2", "OK Computer", artist: "Radiohead", upc: "222"),
        ]))
        #expect(await make(fake).album(artist: "Radiohead", title: "OK Computer", upc: "222")?.id == "2")
    }

    @Test func upcSearchResolvesBeforeNameQuery() async {
        let fake = FakeSearch()
        await fake.set("upc:222", Make.albums([Make.album("9", "OK Computer", artist: "Radiohead", upc: "222")]))
        let a = await make(fake).album(artist: "Radiohead", title: "OK Computer", upc: "222")
        #expect(a?.id == "9")
        #expect(await fake.queries == ["upc:222"])
    }

    @Test func upcHitWithWrongArtistFallsBackToNameQuery() async {
        let fake = FakeSearch()
        await fake.set("upc:222", Make.albums([Make.album("9", "OK Computer", artist: "Imposter", upc: "222")]))
        await fake.set(Self.query, Make.albums([Make.album("1", "OK Computer", artist: "Radiohead")]))
        #expect(await make(fake).album(artist: "Radiohead", title: "OK Computer", upc: "222")?.id == "1")
    }

    @Test func quotesInNamesAreStrippedFromQuery() async {
        let fake = FakeSearch()
        let r = make(fake)
        _ = await r.album(artist: #"Weird "Al" Yankovic"#, title: #"Say "Hi""#, upc: nil)
        #expect(await fake.queries == [#"album:"Say Hi" artist:"Weird Al Yankovic""#])
    }

    @Test func trackMatchesArtistAndTitle() async {
        let fake = FakeSearch()
        await fake.set(#"track:"Creep" artist:"Radiohead""#, Make.tracks([
            Make.track("1", "Creep", artist: "Stone Temple Pilots"),
            Make.track("2", "Creep - Acoustic", artist: "Radiohead"),
            Make.track("3", "Creep", artist: "Radiohead"),
        ]))
        #expect(await make(fake).track(artist: "Radiohead", title: "Creep")?.id == "3")
    }

    @Test func trackNilWhenNoArtistMatch() async {
        let fake = FakeSearch()
        await fake.set(#"track:"Creep" artist:"Radiohead""#,
                       Make.tracks([Make.track("1", "Creep", artist: "TLC")]))
        #expect(await make(fake).track(artist: "Radiohead", title: "Creep") == nil)
    }

    @Test func artistExactNormalizedMatchReturnsRef() async {
        let fake = FakeSearch()
        await fake.set(#"artist:"Radiohead""#, Make.artists([
            Make.artist("x", "Radiohead Tribute"), Make.artist("y", "RADIOHEAD"),
        ]))
        let ref = await make(fake).artist("Radiohead")
        #expect(ref?.id == "y")
        #expect(ref?.uri == "spotify:artist:y")
    }

    @Test func artistNilWhenNoExactName() async {
        let fake = FakeSearch()
        await fake.set(#"artist:"Radiohead""#, Make.artists([Make.artist("x", "Radiohead Tribute")]))
        #expect(await make(fake).artist("Radiohead") == nil)
    }

    // MARK: Cache

    @Test func hitsAreCachedInMemory() async {
        let fake = FakeSearch()
        await fake.set(Self.query, Make.albums([Make.album("1", "OK Computer", artist: "Radiohead")]))
        let r = make(fake)
        _ = await r.album(artist: "Radiohead", title: "OK Computer", upc: nil)
        _ = await r.album(artist: "radiohead", title: "ok computer", upc: nil)
        #expect(await fake.queries.count == 1)
    }

    @Test func missesAreCachedToo() async {
        let fake = FakeSearch()
        let r = make(fake)
        #expect(await r.album(artist: "Nobody", title: "Nothing", upc: nil) == nil)
        #expect(await r.album(artist: "Nobody", title: "Nothing", upc: nil) == nil)
        #expect(await fake.queries.count == 1)
    }

    @Test func failuresAreNotCached() async {
        let fake = FakeSearch()
        await fake.set(Self.query, Make.albums([Make.album("1", "OK Computer", artist: "Radiohead")]))
        let r = make(fake)
        await fake.setFailing(true)
        #expect(await r.album(artist: "Radiohead", title: "OK Computer", upc: nil) == nil)
        await fake.setFailing(false)
        #expect(await r.album(artist: "Radiohead", title: "OK Computer", upc: nil)?.id == "1")
    }

    @Test func diskCacheSurvivesANewInstanceIncludingMisses() async {
        let dir = tmp()
        let fake = FakeSearch()
        await fake.set(Self.query, Make.albums([Make.album("1", "OK Computer", artist: "Radiohead", upc: "42")]))
        let r1 = make(fake, dir: dir)
        let hit = await r1.album(artist: "Radiohead", title: "OK Computer", upc: nil)
        _ = await r1.track(artist: "No", title: "Such")
        _ = await r1.artist("Ghost")
        let before = await fake.queries.count

        let fake2 = FakeSearch()
        let r2 = make(fake2, dir: dir)
        #expect(await r2.album(artist: "Radiohead", title: "OK Computer", upc: nil) == hit)
        #expect(await r2.track(artist: "No", title: "Such") == nil)
        #expect(await r2.artist("Ghost") == nil)
        #expect(await fake2.queries.isEmpty)
        #expect(before == 3)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("resolver.json").path))
    }

    @Test func resolverHitLives30Days() async {
        let clock = Clock()
        let fake = FakeSearch()
        await fake.set(#"artist:"Ghost""#, Make.artists([Make.artist("g", "Ghost")]))
        let r = make(fake, clock: clock)
        _ = await r.artist("Ghost")
        clock.advance(days: 29.9)
        _ = await r.artist("Ghost")
        #expect(await fake.queries.count == 1)
        clock.advance(days: 0.2)
        _ = await r.artist("Ghost")
        #expect(await fake.queries.count == 2)
    }

    @Test func resolverMissLives7Days() async {
        let clock = Clock()
        let fake = FakeSearch()
        let r = make(fake, clock: clock)
        _ = await r.artist("Ghost")
        clock.advance(days: 6.9)
        _ = await r.artist("Ghost")
        #expect(await fake.queries.count == 1)
        clock.advance(days: 0.2)
        _ = await r.artist("Ghost")
        #expect(await fake.queries.count == 2)
    }

    @Test func corruptCacheFileIsIgnored() async throws {
        let dir = tmp()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("resolver.json"))
        let fake = FakeSearch()
        await fake.set(#"artist:"Radiohead""#, Make.artists([Make.artist("y", "Radiohead")]))
        #expect(await make(fake, dir: dir).artist("Radiohead")?.id == "y")
    }

    // MARK: Limits

    @Test func neverMoreThanFourSearchesInFlight() async {
        let fake = FakeSearch()
        await fake.setDelay(.milliseconds(30))
        let r = make(fake)
        await withTaskGroup(of: Void.self) { g in
            for i in 0..<16 { g.addTask { _ = await r.artist("Artist \(i)") } }
        }
        #expect(await fake.queries.count == 16)
        let peak = await fake.maxInFlight
        #expect(peak <= 4)
        #expect(peak >= 2)
    }

    @Test func resolveAlbumsPreservesOrderAndSkipsMisses() async {
        let fake = FakeSearch()
        await fake.set(#"album:"B" artist:"Y""#, Make.albums([Make.album("b", "B", artist: "Y")]))
        let r = make(fake)
        let out = await r.albums([
            ExternalAlbum(artist: "X", title: "A", releaseDate: nil, upc: nil),
            ExternalAlbum(artist: "Y", title: "B", releaseDate: nil, upc: nil),
        ])
        #expect(out.count == 2)
        #expect(out[0] == nil)
        #expect(out[1]?.id == "b")
    }
}

@Suite struct SpotifyResolverTrackOutcomeTests {
    func tmp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("resolver-\(UUID().uuidString)") }
    static let query = #"track:"Karma Police" artist:"Radiohead""#

    @Test func foundMissAndFailedAreDistinctAndFailedIsNotCached() async {
        let fake = FakeSearch()
        let r = SpotifyResolver(search: fake, cacheDirectory: tmp())
        await fake.setFailing(true)
        #expect(await r.resolveTrack(artist: "Radiohead", title: "Karma Police") == .failed)
        await fake.setFailing(false)
        #expect(await r.resolveTrack(artist: "Radiohead", title: "Karma Police") == .miss)   // answered, no match
        await fake.set(Self.query, Make.tracks([Make.track("1", "Karma Police", artist: "Radiohead")]))
        // The miss is cached, but the earlier failure was not: a fresh resolver finds it.
        let r2 = SpotifyResolver(search: fake, cacheDirectory: tmp())
        if case .found(let t) = await r2.resolveTrack(artist: "Radiohead", title: "Karma Police") {
            #expect(t.uri == "spotify:track:1")
        } else { Issue.record("expected found") }
        await fake.setFailing(true)
        let r3 = SpotifyResolver(search: fake, cacheDirectory: tmp())
        #expect(await r3.resolveTrack(artist: "Radiohead", title: "Nope") == .failed)
        await fake.setFailing(false)
        #expect(await r3.resolveTrack(artist: "Radiohead", title: "Nope") == .miss)
    }
}
