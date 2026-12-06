import Foundation
import Testing
@testable import RIPdioKit

@Suite struct LastFMTests {
    func rig(_ json: @escaping @Sendable (URLRequest) -> String, status: Int = 200) -> (LastFM, Stub) {
        let stub = Stub()
        stub.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
             Data(json(req).utf8))
        }
        return (LastFM(apiKey: "KEY123", session: stub.session), stub)
    }

    static func q(_ r: URLRequest) -> [String: String] { SpotifyAPITests.query(r) }

    @Test func similarArtistsSendsKeyFormatAndMethod() async throws {
        let (lfm, stub) = rig { _ in
            #"{"similarartists":{"artist":[{"name":"Radiohead","mbid":"abc"},{"name":"Blur"}]}}"#
        }
        let out = try await lfm.similarArtists("Oasis", limit: 5)
        #expect(out == [LFArtist(name: "Radiohead", mbid: "abc"), LFArtist(name: "Blur", mbid: nil)])
        let req = try #require(stub.requests.first)
        #expect(req.url?.host == "ws.audioscrobbler.com")
        #expect(req.url?.path == "/2.0")
        let q = Self.q(req)
        #expect(q["api_key"] == "KEY123")
        #expect(q["format"] == "json")
        #expect(q["method"] == "artist.getsimilar")
        #expect(q["artist"] == "Oasis")
        #expect(q["limit"] == "5")
    }

    @Test func plusAndAmpersandAreEncodedInQuery() async throws {
        let (lfm, stub) = rig { _ in #"{"similarartists":{"artist":[]}}"# }
        _ = try await lfm.similarArtists("Florence + the Machine", limit: 1)
        _ = try await lfm.similarArtists("Of Monsters & Men", limit: 1)
        let q0 = try #require(stub.requests[0].url?.query)
        let q1 = try #require(stub.requests[1].url?.query)
        #expect(q0.contains("artist=Florence%20%2B%20the%20Machine"))
        #expect(q1.contains("artist=Of%20Monsters%20%26%20Men"))
        #expect(Self.q(stub.requests[0])["artist"] == "Florence + the Machine")
    }

    @Test func similarTracks() async throws {
        let (lfm, stub) = rig { _ in
            #"{"similartracks":{"track":[{"name":"Creep","artist":{"name":"Radiohead"}}]}}"#
        }
        let out = try await lfm.similarTracks(artist: "Oasis", track: "Wonderwall", limit: 3)
        #expect(out == [LFTrack(artist: "Radiohead", name: "Creep")])
        let q = Self.q(stub.requests[0])
        #expect(q["method"] == "track.getsimilar")
        #expect(q["track"] == "Wonderwall")
    }

    @Test func topAlbumsByTag() async throws {
        let (lfm, stub) = rig { _ in
            #"{"albums":{"album":[{"name":"OK Computer","artist":{"name":"Radiohead"}}]}}"#
        }
        #expect(try await lfm.topAlbums(tag: "rock", limit: 2) == [LFAlbum(artist: "Radiohead", name: "OK Computer")])
        let q = Self.q(stub.requests[0])
        #expect(q["method"] == "tag.gettopalbums")
        #expect(q["tag"] == "rock")
    }

    @Test func chartAndGeo() async throws {
        let (lfm, stub) = rig { req in
            Self.q(req)["method"] == "chart.gettopartists"
                ? #"{"artists":{"artist":[{"name":"A"}]}}"#
                : #"{"topartists":{"artist":[{"name":"B"}]}}"#
        }
        #expect(try await lfm.chartTopArtists(limit: 1).map(\.name) == ["A"])
        #expect(try await lfm.geoTopArtists(country: "Spain", limit: 1).map(\.name) == ["B"])
        #expect(Self.q(stub.requests[1])["method"] == "geo.gettopartists")
        #expect(Self.q(stub.requests[1])["country"] == "Spain")
    }

    @Test func userEndpoints() async throws {
        let (lfm, stub) = rig { req in
            switch Self.q(req)["method"] {
            case "user.gettopartists": return #"{"topartists":{"artist":[{"name":"A"}]}}"#
            case "user.getrecenttracks":
                return ##"{"recenttracks":{"track":[{"name":"T","artist":{"#text":"Ar"}}]}}"##
            default: return #"{"lovedtracks":{"track":[{"name":"L","artist":{"name":"Al"}}]}}"#
            }
        }
        #expect(try await lfm.userTopArtists(user: "rj", period: "3month", limit: 4).map(\.name) == ["A"])
        #expect(try await lfm.userRecentTracks(user: "rj", limit: 4) == [LFTrack(artist: "Ar", name: "T")])
        #expect(try await lfm.userLovedTracks(user: "rj", limit: 4) == [LFTrack(artist: "Al", name: "L")])
        let q0 = Self.q(stub.requests[0])
        #expect(q0["user"] == "rj"); #expect(q0["period"] == "3month")
    }

    @Test func topTagsArtistAlbumsArtistTracks() async throws {
        let (lfm, stub) = rig { req in
            switch Self.q(req)["method"] {
            case "tag.getTopTags", "chart.gettoptags": return #"{"tags":{"tag":[{"name":"rock"},{"name":"pop"}]}}"#
            case "artist.gettopalbums": return #"{"topalbums":{"album":[{"name":"X","artist":{"name":"Y"}}]}}"#
            default: return #"{"toptracks":{"track":[{"name":"S","artist":{"name":"Y"}}]}}"#
            }
        }
        #expect(try await lfm.topTags(limit: 2) == ["rock", "pop"])
        #expect(try await lfm.artistTopAlbums("Y", limit: 1) == [LFAlbum(artist: "Y", name: "X")])
        #expect(try await lfm.artistTopTracks("Y", limit: 1) == [LFTrack(artist: "Y", name: "S")])
        #expect(Self.q(stub.requests[1])["method"] == "artist.gettopalbums")
        #expect(Self.q(stub.requests[2])["method"] == "artist.gettoptracks")
    }

    /// Last.fm collapses a one-element list into a bare object.
    @Test func singleObjectInsteadOfArray() async throws {
        let (lfm, _) = rig { _ in #"{"similarartists":{"artist":{"name":"Solo"}}}"# }
        #expect(try await lfm.similarArtists("x", limit: 1).map(\.name) == ["Solo"])
    }

    @Test func emptyResultIsEmptyList() async throws {
        let (lfm, _) = rig { _ in #"{"similarartists":{"artist":[]}}"# }
        #expect(try await lfm.similarArtists("x", limit: 1).isEmpty)
    }

    @Test func errorCode10IsKeyInvalid() async throws {
        let (lfm, _) = rig({ _ in #"{"error":10,"message":"Invalid API key - You must be granted a valid key by last.fm"}"# },
                           status: 403)
        await #expect(throws: DiscoveryError.lastfmKeyInvalid) {
            _ = try await lfm.chartTopArtists(limit: 1)
        }
    }

    @Test func otherErrorCodesAreNetwork() async throws {
        let (lfm, _) = rig { _ in #"{"error":29,"message":"Rate limit exceeded"}"# }
        await #expect(throws: DiscoveryError.network) { _ = try await lfm.chartTopArtists(limit: 1) }
    }

    @Test func emptyKeyIsMissingAndMakesNoRequest() async throws {
        let stub = Stub()
        stub.handler = { _ in Issue.record("must not call"); throw URLError(.badURL) }
        let lfm = LastFM(apiKey: "", session: stub.session)
        await #expect(throws: DiscoveryError.lastfmMissing) { _ = try await lfm.chartTopArtists(limit: 1) }
        #expect(stub.requests.isEmpty)
    }

    @Test func transportFailureIsNetwork() async throws {
        let stub = Stub()
        stub.handler = { _ in throw URLError(.notConnectedToInternet) }
        let lfm = LastFM(apiKey: "k", session: stub.session)
        await #expect(throws: DiscoveryError.network) { _ = try await lfm.chartTopArtists(limit: 1) }
    }

    @Test func tagTopTracksUsesTheTagMethod() async throws {
        let (lfm, stub) = rig { _ in
            #"{"tracks":{"track":[{"name":"Glory Box","artist":{"name":"Portishead","mbid":""}},{"name":"Teardrop","artist":{"name":"Massive Attack"}}]}}"#
        }
        let out = try await lfm.tagTopTracks("trip-hop", limit: 2)
        #expect(out == [LFTrack(artist: "Portishead", name: "Glory Box"), LFTrack(artist: "Massive Attack", name: "Teardrop")])
        let q = Self.q(try #require(stub.requests.first))
        #expect(q["method"] == "tag.gettoptracks")
        #expect(q["tag"] == "trip-hop")
        #expect(q["limit"] == "2")
    }
}
