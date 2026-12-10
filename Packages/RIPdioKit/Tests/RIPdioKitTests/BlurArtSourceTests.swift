import CoreGraphics
import Foundation
import Testing
@testable import RIPdioKit

final class WaitLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _waits: [Double] = []
    var waits: [Double] { lock.withLock { _waits } }
    func record(_ s: Double) { lock.withLock { _waits.append(s) } }
}

@Suite struct BlurArtSourceTests {
    struct Rig {
        let source: BlurArtSource
        let stub: Stub
        let waits: WaitLog
        let dir: URL
    }

    func rig() -> Rig {
        let stub = Stub()
        let waits = WaitLog()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ripdio-art-\(UUID().uuidString)")
        let cache = ArtCache(directory: dir, session: stub.session)
        let source = BlurArtSource(session: stub.session, cache: cache, sleep: { waits.record($0) })
        return Rig(source: source, stub: stub, waits: waits, dir: dir)
    }

    static func resp(_ req: URLRequest, _ status: Int = 200) -> HTTPURLResponse {
        HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    static func json(_ s: String) -> Data { Data(s.utf8) }

    static func q(_ req: URLRequest) -> [String: String] {
        let items = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    static let empty = #"{"resultCount":0,"results":[]}"#
    static let fixture = bandImage([(red, 1.0 / 3), (green, 1.0 / 3), (blue, 1.0 / 3)])

    @Test func upcLookupRewritesArtworkTo600() async {
        let r = rig()
        r.stub.handler = { req in
            (Self.resp(req), Self.json(#"{"resultCount":1,"results":[{"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/x/100x100bb.jpg"}]}"#))
        }
        let s = await r.source.blurSource(upc: "0602537", artist: "A", album: "B")
        #expect(s == .image(URL(string: "https://is1-ssl.mzstatic.com/image/thumb/x/600x600bb.jpg")!))
        let reqs = r.stub.requests
        #expect(reqs.count == 1)
        #expect(reqs[0].url?.host == "itunes.apple.com")
        #expect(reqs[0].url?.path == "/lookup")
        #expect(Self.q(reqs[0])["upc"] == "0602537")
        #expect(Self.q(reqs[0])["entity"] == "album")
    }

    @Test func searchFallbackAcceptsOnlyNormalizedMatches() async {
        let r = rig()
        r.stub.handler = { req in
            if req.url?.path == "/search" {
                return (Self.resp(req), Self.json("""
                {"results":[
                 {"artistName":"Other Band","collectionName":"Rumours","artworkUrl100":"https://m/wrong/100x100bb.jpg"},
                 {"artistName":"Fleetwood Mac","collectionName":"Rumours (Deluxe Edition)","artworkUrl100":"https://m/right/100x100bb.jpg"}
                ]}
                """))
            }
            return (Self.resp(req), Self.json(Self.empty))
        }
        let s = await r.source.blurSource(upc: "123", artist: "fleetwood mac", album: "Rumours - Remastered")
        #expect(s == .image(URL(string: "https://m/right/600x600bb.jpg")!))
        let search = r.stub.requests.first { $0.url?.path == "/search" }!
        #expect(Self.q(search)["term"] == "fleetwood mac Rumours - Remastered")
        #expect(Self.q(search)["entity"] == "album")
        #expect(Self.q(search)["limit"] == "5")
    }

    @Test func searchRunsWithoutUPC() async {
        let r = rig()
        r.stub.handler = { req in
            (Self.resp(req), Self.json(#"{"results":[{"artistName":"The Strokes","collectionName":"Is This It","artworkUrl100":"https://m/a/100x100bb.jpg"}]}"#))
        }
        let s = await r.source.blurSource(upc: nil, artist: "Strokes", album: "Is This It?")
        #expect(s == .image(URL(string: "https://m/a/600x600bb.jpg")!))
        #expect(r.stub.requests.allSatisfy { $0.url?.path == "/search" })
    }

    @Test func musicBrainzThenCoverArtArchiveWithUserAgent() async {
        let r = rig()
        r.stub.handler = { req in
            switch req.url?.host {
            case "musicbrainz.org":
                return (Self.resp(req), Self.json(#"{"releases":[{"id":"mbid-1"}]}"#))
            case "coverartarchive.org":
                return (Self.resp(req), Data())
            default:
                return (Self.resp(req), Self.json(Self.empty))
            }
        }
        let s = await r.source.blurSource(upc: "999", artist: "A", album: "B")
        #expect(s == .image(URL(string: "https://coverartarchive.org/release/mbid-1/front-500")!))
        let mb = r.stub.requests.first { $0.url?.host == "musicbrainz.org" }!
        #expect(mb.value(forHTTPHeaderField: "User-Agent") == "RIPdio/\(RIPdioKit.version) ( https://github.com/justinmassa/ripdio )")
        #expect(mb.url?.path == "/ws/2/release")
        #expect(Self.q(mb)["query"] == "barcode:999")
        #expect(Self.q(mb)["fmt"] == "json")
    }

    @Test func musicBrainzRequestsAreThrottled() async {
        let r = rig()
        r.stub.handler = { req in
            req.url?.host == "musicbrainz.org"
                ? (Self.resp(req), Self.json(#"{"releases":[]}"#))
                : (Self.resp(req), Self.json(Self.empty))
        }
        _ = await r.source.blurSource(upc: "1", artist: "A", album: "B")
        _ = await r.source.blurSource(upc: "2", artist: "A", album: "B")
        #expect(r.waits.waits.count >= 1)
        #expect(r.waits.waits.allSatisfy { $0 > 0 && $0 <= 1 })
    }

    @Test func concurrentMusicBrainzRequestsGetStaggeredSlots() async {
        let r = rig()
        r.stub.handler = { req in
            req.url?.host == "musicbrainz.org"
                ? (Self.resp(req), Self.json(#"{"releases":[]}"#))
                : (Self.resp(req), Self.json(Self.empty))
        }
        let source = r.source
        await withTaskGroup(of: Void.self) { group in
            for i in 1...3 {
                group.addTask { _ = await source.blurSource(upc: "\(i)", artist: "A", album: "B") }
            }
        }
        let waits = r.waits.waits.sorted()
        #expect(waits.count == 2)
        guard waits.count == 2 else { return }
        #expect(waits[0] > 0.8 && waits[0] <= 1.0)
        #expect(waits[1] > 1.8 && waits[1] <= 2.0)
    }

    @Test func nothingFoundFallsBackToMeshFromProvidedImage() async {
        let r = rig()
        r.stub.handler = { req in
            req.url?.host == "musicbrainz.org"
                ? (Self.resp(req), Self.json(#"{"releases":[]}"#))
                : (Self.resp(req), Self.json(Self.empty))
        }
        let img = Self.fixture
        let s = await r.source.blurSource(upc: "5", artist: "A", album: "B", coverImage: { img })
        guard case .mesh(let colors) = s else { Issue.record("expected mesh"); return }
        #expect(colors.count == 3)
        for t in [red, green, blue] { #expect(colors.contains { close($0, t) }) }
    }

    @Test func networkErrorsFallThroughAndNeverThrow() async {
        let r = rig()
        r.stub.handler = { _ in throw URLError(.notConnectedToInternet) }
        let img = Self.fixture
        let s = await r.source.blurSource(upc: "5", artist: "A", album: "B", coverImage: { img })
        guard case .mesh = s else { Issue.record("expected mesh"); return }
    }

    @Test func noCoverImageGivesNeutralMesh() async {
        let r = rig()
        r.stub.handler = { req in (Self.resp(req), Self.json(Self.empty)) }
        let s = await r.source.blurSource(upc: nil, artist: "A", album: "B")
        guard case .mesh(let colors) = s else { Issue.record("expected mesh"); return }
        #expect(!colors.isEmpty)
    }

    @Test func neverRequestsSpotifyArt() async {
        let r = rig()
        r.stub.handler = { req in (Self.resp(req), Self.json(Self.empty)) }
        _ = await r.source.blurSource(upc: "7", artist: "A", album: "B", coverImage: { Self.fixture })
        #expect(r.stub.requests.allSatisfy { $0.url?.host?.contains("scdn.co") == false })
    }

    @Test func repeatLookupsHitMemoryCache() async {
        let r = rig()
        r.stub.handler = { req in
            (Self.resp(req), Self.json(#"{"results":[{"artworkUrl100":"https://m/x/100x100bb.jpg"}]}"#))
        }
        let a = await r.source.blurSource(upc: "42", artist: "A", album: "B")
        let n = r.stub.requests.count
        let b = await r.source.blurSource(upc: "42", artist: "A", album: "B")
        #expect(a == b)
        #expect(r.stub.requests.count == n)
    }

    @Test func normalizationRules() {
        #expect(BlurArtSource.normalize("The Rumours (Deluxe Edition)") == "rumours")
        #expect(BlurArtSource.normalize("Beyoncé") == "beyonce")
        #expect(BlurArtSource.normalize("Abbey  Road [2019 Remaster]") == "abbey road")
        #expect(BlurArtSource.normalize("Live (At The Roxy)") == "live at the roxy")
    }
}

@Suite struct ArtCacheTests {
    @Test func downloadsOnceAndEvictsLeastRecentlyUsed() async throws {
        let stub = Stub()
        stub.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
             Data(repeating: 1, count: 100))
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ripdio-cache-\(UUID().uuidString)")
        let cache = ArtCache(directory: dir, limitBytes: 250, session: stub.session)
        let a = URL(string: "https://x/a")!, b = URL(string: "https://x/b")!, c = URL(string: "https://x/c")!
        _ = try await cache.data(for: a)
        _ = try await cache.data(for: a)
        #expect(stub.requests.count == 1)
        _ = try await cache.data(for: b)
        _ = try await cache.data(for: a) // touch a, so b is the oldest
        _ = try await cache.data(for: c) // 300 > 250: evicts b
        #expect(await cache.cachedSize() <= 250)
        let before = stub.requests.count
        _ = try await cache.data(for: a)
        #expect(stub.requests.count == before)
        _ = try await cache.data(for: b)
        #expect(stub.requests.count == before + 1)
    }
}
