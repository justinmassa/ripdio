import Foundation
import Testing
@testable import RIPdioKit

@Suite struct AppleNewReleasesTests {
    static func fixture() throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "apple_new_releases", withExtension: "json",
                                                 subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    static func iso(_ s: String) -> Date {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)!
    }

    func rig(status: Int = 200, body: Data? = nil) throws -> (AppleNewReleases, Stub) {
        let stub = Stub()
        let data = try body ?? Self.fixture()
        stub.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, data)
        }
        return (AppleNewReleases(session: stub.session, now: { Self.iso("2026-12-05") }), stub)
    }

    @Test func parsesFixtureNewestFirst() async throws {
        let (feed, _) = try rig()
        let out = try await feed.albums(country: "us")
        #expect(out.map(\.title) == ["NITROUS", "FRESH (Deluxe)", "Pisteando Con La Regida, Vol. 4"])
        let first = try #require(out.first { $0.title == "NITROUS" })
        #expect(first.artist == "Don Toliver")
        #expect(first.releaseDate == Self.iso("2026-12-04"))
        #expect(first.upc == nil)
    }

    @Test func requestsCountryAndLimit() async throws {
        let (feed, stub) = try rig()
        _ = try await feed.albums(country: "gb", limit: 50)
        let url = try #require(stub.requests.first?.url)
        #expect(url.host == "rss.marketingtools.apple.com")
        #expect(url.path == "/api/v2/gb/music/most-played/50/albums.json")
    }

    @Test func dropsOldAlbumsKeepingOnlyRecentReleases() async throws {
        let body = Data(#"""
        {"feed":{"results":[
          {"artistName":"New","name":"N","id":"1","releaseDate":"2026-11-20"},
          {"artistName":"Old","name":"O","id":"2","releaseDate":"1994-10-28"},
          {"artistName":"NoDate","name":"D","id":"3"}]}}
        """#.utf8)
        let (feed, _) = try rig(body: body)
        #expect(try await feed.albums(country: "us").map(\.title) == ["N"])
    }

    @Test func httpErrorThrowsNetwork() async throws {
        let (feed, _) = try rig(status: 404, body: Data(#"{"status":404}"#.utf8))
        await #expect(throws: DiscoveryError.network) { _ = try await feed.albums(country: "us") }
    }
}
