import Foundation
import Testing
@testable import RIPdioKit

/// Owner polish 2026-12-10: an artist page's website and Wikipedia bio, from MusicBrainz's links.
@Suite struct ArtistAboutTests {
    static let bocSpotifyID = "2VAvhf61GgLYmC6C8anyX1"   // the Spotify page MusicBrainz lists for Boards of Canada

    static func fixture(_ dir: String, _ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/\(dir)"))
        return try Data(contentsOf: url)
    }

    /// Answers by host and path; anything else is a 404. `status` overrides one host's status.
    struct Routes: Sendable {
        var search: Data
        var lookup: Data
        var wikidata: Data
        var summary: Data
        var failHost: String?
        var failStatus = 500

        static func boc() throws -> Routes {
            Routes(search: try ArtistAboutTests.fixture("musicbrainz", "artist-search-boards-of-canada"),
                   lookup: try ArtistAboutTests.fixture("musicbrainz", "artist-lookup-boards-of-canada"),
                   wikidata: try ArtistAboutTests.fixture("wikimedia", "wikidata-Q722778"),
                   summary: try ArtistAboutTests.fixture("wikimedia", "summary-boards-of-canada"))
        }
    }

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_800_000_000)
        func now() -> Date { lock.withLock { date } }
        func advance(_ s: TimeInterval) { lock.withLock { date = date.addingTimeInterval(s) } }
    }

    static func rig(_ routes: Routes, dir: URL = FileManager.default.temporaryDirectory
                        .appendingPathComponent("about-test-\(UUID().uuidString)", isDirectory: true),
                    clock: Clock = Clock()) -> (ArtistAboutSource, Stub) {
        let stub = Stub()
        stub.handler = { req in
            let url = req.url!
            func ok(_ d: Data, _ status: Int = 200) -> (HTTPURLResponse, Data) {
                (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, d)
            }
            if let fail = routes.failHost, url.host == fail { return ok(Data(), routes.failStatus) }
            switch (url.host ?? "", url.path) {
            case ("musicbrainz.org", "/ws/2/artist"): return ok(routes.search)
            case ("musicbrainz.org", let p) where p.hasPrefix("/ws/2/artist/"): return ok(routes.lookup)
            case ("www.wikidata.org", _): return ok(routes.wikidata)
            case ("en.wikipedia.org", _): return ok(routes.summary)
            default: return ok(Data("{}".utf8), 404)
            }
        }
        let noWait = PoliteThrottle(sleep: { _ in })
        let mb = MusicBrainzLookup(session: stub.session, throttle: noWait, cacheDirectory: dir, now: { clock.now() },
                                   sleep: { _ in })
        let source = ArtistAboutSource(musicBrainz: mb, session: stub.session, throttle: noWait,
                                       cacheDirectory: dir, now: { clock.now() })
        return (source, stub)
    }

    // MARK: - End to end

    @Test func websiteAndBioThroughWikidata() async throws {
        let (source, stub) = Self.rig(try .boc())
        let about = try #require(await source.about(spotifyArtistID: Self.bocSpotifyID, name: "Boards of Canada"))
        #expect(about.website == URL(string: "http://www.boardsofcanada.com/"))
        let bio = try #require(about.bio)
        #expect(bio.hasPrefix("Boards of Canada are a Scottish electronic music duo"))
        #expect(bio.hasSuffix("environmental concerns."))
        #expect(about.wikipediaPage == URL(string: "https://en.wikipedia.org/wiki/Boards_of_Canada"))

        let urls = stub.requests.compactMap(\.url)
        let lookup = try #require(urls.first { $0.path.hasPrefix("/ws/2/artist/") })
        #expect(lookup.path == "/ws/2/artist/69158f97-4c07-4c4e-baf8-4e4ab1ed666e")
        #expect(lookup.query == "inc=url-rels&fmt=json")
        #expect(urls.contains { $0.absoluteString == "https://www.wikidata.org/wiki/Special:EntityData/Q722778.json" })
        #expect(urls.contains { $0.absoluteString == "https://en.wikipedia.org/api/rest_v1/page/summary/Boards_of_Canada" })
        #expect(stub.requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent") == RIPdioKit.userAgent })
        #expect(urls.allSatisfy { ["musicbrainz.org", "www.wikidata.org", "en.wikipedia.org"].contains($0.host ?? "") })
        #expect(urls.count == 4)
    }

    @Test func aDirectWikipediaLinkSkipsWikidata() async throws {
        var routes = try Routes.boc()
        let text = String(decoding: routes.lookup, as: UTF8.self)
            .replacingOccurrences(of: "\"type\":\"wikidata\"", with: "\"type\":\"wikipedia\"")
            .replacingOccurrences(of: "https://www.wikidata.org/wiki/Q722778", with: "https://en.wikipedia.org/wiki/Boards_of_Canada")
        #expect(text.contains("en.wikipedia.org/wiki/Boards_of_Canada"))
        routes.lookup = Data(text.utf8)
        let (source, stub) = Self.rig(routes)
        let about = try #require(await source.about(spotifyArtistID: Self.bocSpotifyID, name: "Boards of Canada"))
        #expect(about.bio != nil)
        #expect(!stub.requests.contains { $0.url?.host == "www.wikidata.org" })
    }

    @Test func foundAnswersAreKeptThirtyDays() async throws {
        let clock = Clock()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("about-keep-\(UUID().uuidString)")
        let (source, stub) = Self.rig(try .boc(), dir: dir, clock: clock)
        _ = await source.about(spotifyArtistID: Self.bocSpotifyID, name: "Boards of Canada")
        let asked = stub.requests.count
        clock.advance(29 * 86400)
        // A new source over the same folder: the answer comes from disk.
        let (again, stub2) = Self.rig(try .boc(), dir: dir, clock: clock)
        #expect(await again.about(spotifyArtistID: Self.bocSpotifyID, name: "Boards of Canada")?.bio != nil)
        #expect(stub2.requests.isEmpty)
        #expect(asked == 4)
    }

    // MARK: - Nothing to show

    @Test func noMusicBrainzArtistShowsNothingAndIsKeptSevenDays() async throws {
        var routes = try Routes.boc()
        routes.search = Data(#"{"artists":[]}"#.utf8)
        let clock = Clock()
        let (source, stub) = Self.rig(routes, clock: clock)
        #expect(await source.about(spotifyArtistID: "x1", name: "Nobody Anyone Knows") == nil)
        #expect(await source.about(spotifyArtistID: "x1", name: "Nobody Anyone Knows") == nil)
        #expect(stub.requests.count == 1)
        clock.advance(8 * 86400)
        _ = await source.about(spotifyArtistID: "x1", name: "Nobody Anyone Knows")
        #expect(stub.requests.count == 2)
    }

    @Test func noHomepageAndNoWikiLinksShowsNothing() async throws {
        var routes = try Routes.boc()
        routes.lookup = Data(#"{"id":"69158f97-4c07-4c4e-baf8-4e4ab1ed666e","relations":[{"type":"discogs","ended":false,"url":{"resource":"https://www.discogs.com/artist/307"}}]}"#.utf8)
        let (source, stub) = Self.rig(routes)
        #expect(await source.about(spotifyArtistID: Self.bocSpotifyID, name: "Boards of Canada") == nil)
        #expect(!stub.requests.contains { $0.url?.host == "en.wikipedia.org" || $0.url?.host == "www.wikidata.org" })
    }

    @Test func aNamesakeOnAnotherSpotifyPageShowsNothing() async throws {
        let (source, stub) = Self.rig(try .boc())
        #expect(await source.about(spotifyArtistID: "someOtherArtistId", name: "Boards of Canada") == nil)
        #expect(!stub.requests.contains { $0.url?.host == "en.wikipedia.org" })
    }

    @Test func aDisambiguationPageGivesNoBio() async throws {
        var routes = try Routes.boc()
        routes.summary = Data(#"{"type":"disambiguation","title":"Mercury","extract":"Mercury most commonly refers to:"}"#.utf8)
        let (source, _) = Self.rig(routes)
        let about = try #require(await source.about(spotifyArtistID: Self.bocSpotifyID, name: "Boards of Canada"))
        #expect(about.bio == nil)
        #expect(about.wikipediaPage == nil)
        #expect(about.website != nil)
    }

    @Test func aWikipediaFailureShowsTheWebsiteAndKeepsNothing() async throws {
        var routes = try Routes.boc()
        routes.failHost = "en.wikipedia.org"
        let (source, stub) = Self.rig(routes)
        let about = try #require(await source.about(spotifyArtistID: Self.bocSpotifyID, name: "Boards of Canada"))
        #expect(about.website != nil)
        #expect(about.bio == nil)
        let before = stub.requests.filter { $0.url?.host == "en.wikipedia.org" }.count
        _ = await source.about(spotifyArtistID: Self.bocSpotifyID, name: "Boards of Canada")
        #expect(stub.requests.filter { $0.url?.host == "en.wikipedia.org" }.count == before + 1)
    }

    @Test func aMusicBrainzFailureShowsNothingAndKeepsNothing() async throws {
        var routes = try Routes.boc()
        routes.failHost = "musicbrainz.org"
        routes.failStatus = 404
        let (source, stub) = Self.rig(routes)
        #expect(await source.about(spotifyArtistID: Self.bocSpotifyID, name: "Boards of Canada") == nil)
        _ = await source.about(spotifyArtistID: Self.bocSpotifyID, name: "Boards of Canada")
        #expect(stub.requests.count == 2)
    }

    // MARK: - Reading the links

    @Test func homepagePicksTheArtistsOwnSiteAmongSeveral() throws {
        let rel = { (u: String, ended: Bool) in MBURLRelation(type: "official homepage", url: URL(string: u)!, ended: ended) }
        let boc = [rel("https://warp.net/artists/boards-of-canada", false),
                   rel("http://www.boardsofcanada.com/", false),
                   rel("http://www.music70.com/", false)]
        #expect(ArtistAboutSource.homepage(boc, artistName: "Boards of Canada") == URL(string: "http://www.boardsofcanada.com/"))
        // None carries the name: https first, then MusicBrainz's order; ended ones and non-web links never.
        let other = [rel("https://old.example.org/", true), rel("http://first.example.com/", false),
                     rel("ftp://files.example.com/", false), rel("https://second.example.com/", false)]
        #expect(ArtistAboutSource.homepage(other, artistName: "Someone") == URL(string: "https://second.example.com/"))
        #expect(ArtistAboutSource.homepage([rel("https://x.example.com/", true)], artistName: "X") == nil)
        let notHomepage = [MBURLRelation(type: "bandcamp", url: URL(string: "https://boc.bandcamp.com/")!)]
        #expect(ArtistAboutSource.homepage(notHomepage, artistName: "Boards of Canada") == nil)
    }

    @Test func onlyEnglishWikipediaLinksCount() {
        let de = MBURLRelation(type: "wikipedia", url: URL(string: "https://de.wikipedia.org/wiki/Boards_of_Canada")!)
        let en = MBURLRelation(type: "wikipedia", url: URL(string: "https://en.wikipedia.org/wiki/AC/DC")!)
        #expect(ArtistAboutSource.englishWikipediaTitle([de]) == nil)
        #expect(ArtistAboutSource.englishWikipediaTitle([de, en]) == "AC/DC")
    }

    @Test func summaryURLEncodesSlashesAndSpaces() {
        #expect(ArtistAboutSource.summaryURL(title: "AC/DC")?.absoluteString
                == "https://en.wikipedia.org/api/rest_v1/page/summary/AC%2FDC")
        #expect(ArtistAboutSource.summaryURL(title: "Simon & Garfunkel")?.absoluteString
                == "https://en.wikipedia.org/api/rest_v1/page/summary/Simon_%26_Garfunkel")
    }

    @Test func wikidataItemNeedsAQNumber() {
        let ok = MBURLRelation(type: "wikidata", url: URL(string: "https://www.wikidata.org/wiki/Q722778")!)
        let bad = MBURLRelation(type: "wikidata", url: URL(string: "https://www.wikidata.org/wiki/Property:P31")!)
        #expect(ArtistAboutSource.wikidataItem([bad]) == nil)
        #expect(ArtistAboutSource.wikidataItem([bad, ok]) == "Q722778")
    }

    @Test func bioKeepsAtMostFourSentencesWithoutSplittingAbbreviations() {
        let text = "St. Vincent is the stage name of Annie Clark. She was born in Tulsa. She plays guitar. "
            + "She has won Grammys. She lives in New York."
        let bio = ArtistAboutSource.shortBio(text)
        #expect(bio == "St. Vincent is the stage name of Annie Clark. She was born in Tulsa. She plays guitar. She has won Grammys.")
        #expect(ArtistAboutSource.shortBio("  \n") == nil)
    }
}
