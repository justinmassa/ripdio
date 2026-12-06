#if DEBUG
import AppKit
import Foundation
import RIPdioKit

/// A fake Spotify library for `-RIPdioPreview` screenshots. Every title says "Preview" and every
/// cover is a generated solid color, never real artwork.
///
/// Launch arguments: `-RIPdioPreviewRoute favorites|playlists|playlist|followed|album|artist|search|home|
/// trending|newReleases|recommendations|browse|stations|tag|raidio`
/// opens that screen; `-RIPdioPreviewSearch <text>` types into the search field;
/// `-RIPdioPreviewNowPlaying` opens now playing; `-RIPdioPreviewEmptyQueue` queues nothing.
actor PreviewCatalog: CatalogAPI {
    static let userID = "preview-user"
    private static let host = "preview.ripdio.invalid"

    private static let palette = ["8c5a3c", "3f5f78", "b89466", "5b7f4a", "a33b3b", "2f4858", "d9a441",
                                  "6c4f7c", "3b8c8c", "c76b4a", "4a4a4a", "9fb3c8", "7a8450", "c2a7d6"]

    static func artURL(_ n: Int) -> URL {
        URL(string: "https://\(host)/art/\(palette[n % palette.count])")!
    }

    /// Paints a 300x300 PNG of the URL's color; any other URL fails.
    static let artLoader = ArtDataLoader { url in
        guard url.host == host else { throw URLError(.unsupportedURL) }
        if large {
            await MainActor.run {
                artLoads += 1
                if artLoads % 8 == 0 { NSLog("RIPdioPreview art loads: %d", artLoads) }
            }
        }
        let c = KitColor(hex: url.lastPathComponent)
        let size = 300
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { throw URLError(.cannotDecodeContentData) }
        ctx.cgContext.setFillColor(CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1))
        ctx.cgContext.fill(CGRect(x: 0, y: 0, width: size, height: size))
        guard let png = rep.representation(using: .png, properties: [:]) else { throw URLError(.cannotDecodeContentData) }
        return png
    }

    @MainActor static func launchRoute() -> Route {
        switch argument("-RIPdioPreviewRoute") {
        case "favorites": .favorites
        case "playlists": .playlists
        case "playlist": .playlist(id: "preview-1")
        case "followed": .playlist(id: "preview-4")
        case "album": .album(id: "preview-album")
        case "artist": .artist(id: "preview-artist")
        case "search": .search("Preview")
        case "home": .home
        case "newReleases": .newReleases
        case "recommendations": .recommendations
        case "browse": .browse
        case "stations": .stations
        case "raidio": .raidio
        case "tag": .tag("Preview genre 1")
        case "settings": .settings
        case "how": .howItWorks
        default: .trending
        }
    }

    @MainActor static func launchSearch() -> String? { argument("-RIPdioPreviewSearch") }

    /// `-RIPdioPreviewNowPlaying` opens now playing at launch; `-RIPdioPreviewEmptyQueue` starts
    /// with nothing queued.
    static let opensNowPlaying = CommandLine.arguments.contains("-RIPdioPreviewNowPlaying")
    static let emptyQueue = CommandLine.arguments.contains("-RIPdioPreviewEmptyQueue")

    /// `-RIPdioPreviewHover`: the first album tile draws its hover controls and its "+" menu opens,
    /// so the overlay and menu can be screenshotted without a mouse.
    static let forceHover = CommandLine.arguments.contains("-RIPdioPreviewHover")

    /// Which "+" opens under `-RIPdioPreviewHover`: the first album tile, or the first song row.
    static func opensMenu(_ target: ActionTarget, overArt: Bool) -> Bool {
        switch target {
        case .album(let a): overArt && a.id == "preview-album"
        case .track(let t): t.id == "preview1"
        default: false
        }
    }

    /// `-RIPdioPreviewLarge`: 2,000 saved albums, 50 a page, to check scrolling and lazy art loads.
    static let large = CommandLine.arguments.contains("-RIPdioPreviewLarge")
    /// Art loads so far; logged every 8 under `-RIPdioPreviewLarge`.
    nonisolated(unsafe) static var artLoads = 0

    private static func argument(_ name: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    // MARK: Data

    private static func decode<T: Decodable>(_ json: String) -> T {
        // Fixed literals below; a decode failure is a programming error in this file.
        try! SpotifyAPI.decoder.decode(T.self, from: Data(json.utf8))
    }

    private static func artistJSON(_ n: Int) -> String {
        let id = n == 0 ? "preview-artist" : "preview-artist-\(n)"
        let name = n == 0 ? "Preview artist" : "Preview artist \(n)"
        return #"{"id": "\#(id)", "name": "\#(name)", "uri": "spotify:artist:\#(id)"}"#
    }

    private static func albumJSON(_ n: Int, type: String = "album") -> String {
        let id = n == 0 ? "preview-album" : "preview-album-\(n)"
        let name = n == 0 ? "Preview album" : "Preview album \(n)"
        return """
        {"id": "\(id)", "name": "\(name)", "uri": "spotify:album:\(id)", "release_date": "\(2014 - n % 9)-09-01",
         "total_tracks": 3, "album_type": "\(type)", "artists": [\(artistJSON(n % 5))],
         "images": [{"url": "\(artURL(n))", "width": 300, "height": 300}]}
        """
    }

    /// Album 0's tracks are the URIs the preview engine knows, so the playing row shows.
    private static func trackJSON(album n: Int, number: Int) -> String {
        let id = n == 0 ? "preview\(number)" : "preview-\(n)-\(number)"
        let albumID = n == 0 ? "preview-album" : "preview-album-\(n)"
        let albumName = n == 0 ? "Preview album" : "Preview album \(n)"
        return """
        {"id": "\(id)", "name": "Preview track \(number)", "uri": "spotify:track:\(id)",
         "duration_ms": \(180_000 + number * 17_000 + n * 3_000), "track_number": \(number), "explicit": false,
         "artists": [\(artistJSON(n % 5))],
         "album": {"id": "\(albumID)", "name": "\(albumName)", "uri": "spotify:album:\(albumID)",
                   "images": [{"url": "\(artURL(n))", "width": 300, "height": 300}]}}
        """
    }

    static let albums: [Album] = (0..<14).map { decode(albumJSON($0)) }

    /// Any numbered preview album, for discovery rows beyond the 14 saved ones.
    static func album(_ n: Int) -> Album { decode(albumJSON(n)) }

    private static func playlistJSON(_ n: Int) -> String {
        let owner = n == 4 ? #"{"id": "someone-else", "display_name": "Preview friend"}"#
                           : #"{"id": "\#(userID)", "display_name": "Preview User"}"#
        return """
        {"id": "preview-\(n)", "name": "Preview playlist \(n)", "uri": "spotify:playlist:preview-\(n)",
         "collaborative": false, "images": null, "snapshot_id": "s\(n)", "owner": \(owner), "items": {"total": 8}}
        """
    }

    // MARK: LibraryAPI

    func savedAlbums(offset: Int) async throws -> Page<SavedAlbum> {
        if Self.large {
            let end = min(offset + 50, 2_000)
            let items: [SavedAlbum] = (offset..<end).map { n in
                Self.decode(#"{"added_at": "2014-09-01T00:00:00Z", "album": \#(Self.albumJSON(n))}"#)
            }
            return Page(items: items, next: end < 2_000 ? URL(string: "https://\(Self.host)/next") : nil, total: 2_000)
        }
        let items: [SavedAlbum] = (0..<14).map { n in
            Self.decode(#"{"added_at": "2014-09-\#(String(format: "%02d", 20 - n))T00:00:00Z", "album": \#(Self.albumJSON(n))}"#)
        }
        return Page(items: Array(items.dropFirst(offset)), next: nil, total: items.count)
    }

    func savedTracks(offset: Int) async throws -> Page<SavedTrack> {
        let items: [SavedTrack] = [(0, 2), (3, 1), (6, 3), (9, 2)].map { a, t in
            Self.decode(#"{"added_at": "2014-09-01T00:00:00Z", "track": \#(Self.trackJSON(album: a, number: t))}"#)
        }
        return Page(items: offset == 0 ? items : [], next: nil, total: items.count)
    }

    func followedArtists(after: String?) async throws -> Page<Artist> {
        let items: [Artist] = (0..<5).map { n in
            let base = Self.artistJSON(n).dropLast()
            return Self.decode(base + #", "images": [{"url": "\#(Self.artURL(n + 7))", "width": 300, "height": 300}]}"#)
        }
        return Page(items: after == nil ? items : [], next: nil, total: items.count)
    }

    func myPlaylists(offset: Int) async throws -> Page<Playlist> {
        let items: [Playlist] = (1...4).map { Self.decode(Self.playlistJSON($0)) }
        return Page(items: offset == 0 ? items : [], next: nil, total: items.count)
    }

    func setSaved(_ uris: [String], saved: Bool) async throws {}
    func isSaved(_ uris: [String]) async throws -> [Bool] { uris.map { $0.hasSuffix("preview2") } }

    // MARK: CatalogAPI

    func album(id: String) async throws -> Album {
        if let a = Self.albums.first(where: { $0.id == id }) { return a }
        guard id.hasPrefix("preview-album-"), let n = Int(id.dropFirst("preview-album-".count)) else {
            throw SpotifyError.notFound
        }
        return Self.album(n)
    }

    func albumTracks(id: String, offset: Int) async throws -> Page<Track> {
        let n = try Self.albums.firstIndex(where: { $0.id == id })
            ?? Int(id.dropFirst("preview-album-".count)).flatMap { id.hasPrefix("preview-album-") ? $0 : nil }
            ?? { throw SpotifyError.notFound }()
        let count = n == 0 ? 3 : 4 + n % 5
        let items: [Track] = (1...count).map { Self.decode(Self.trackJSON(album: n, number: $0)) }
        return Page(items: offset == 0 ? items : [], next: nil, total: items.count)
    }

    func artist(id: String) async throws -> Artist {
        let n = id == "preview-artist" ? 0 : Int(id.split(separator: "-").last ?? "") ?? 0
        let base = Self.artistJSON(n).dropLast()
        return Self.decode(base + #", "images": [{"url": "\#(Self.artURL(n + 7))", "width": 300, "height": 300}]}"#)
    }

    func artistAlbums(id: String, groups: [AlbumGroup], offset: Int) async throws -> Page<Album> {
        guard offset == 0 else { return Page(items: [], next: nil, total: 0) }
        let items: [Album]
        switch groups.first {
        case .album: items = Array(Self.albums.prefix(6))
        case .single: items = (20..<23).map { Self.decode(Self.albumJSON($0, type: "single")) }
        default: items = (30..<32).map { Self.decode(Self.albumJSON($0, type: "compilation")) }
        }
        return Page(items: items, next: nil, total: items.count)
    }

    func search(_ q: String, types: [SearchType], offset: Int) async throws -> SearchResults {
        let artists = (0..<4).map { n in
            String(Self.artistJSON(n).dropLast()) + #", "images": [{"url": "\#(Self.artURL(n + 7))", "width": 300, "height": 300}]}"#
        }
        let tracks = (1...3).map { Self.trackJSON(album: 0, number: $0) } + (1...3).map { Self.trackJSON(album: 2, number: $0) }
        let json = """
        {"artists": {"items": [\(artists.joined(separator: ","))], "next": null, "total": 4},
         "albums": {"items": [\((0..<5).map { Self.albumJSON($0) }.joined(separator: ","))], "next": null, "total": 5},
         "tracks": {"items": [\(tracks.joined(separator: ","))], "next": null, "total": 6}}
        """
        return Self.decode(json)
    }

    func playlistItems(id: String, offset: Int) async throws -> Page<PlaylistItem> {
        if id == "preview-4" { throw SpotifyError.forbidden(reason: nil) }
        guard offset == 0 else { return Page(items: [], next: nil, total: 0) }
        let n = Int(id.split(separator: "-").last ?? "") ?? 1
        let picks = [(0, 1), (0, 2), (n + 2, 1), (n + 4, 3), (n + 6, 2), (n + 2, 2), (n + 8, 1), (0, 3)]
        let items: [PlaylistItem] = picks.map { a, t in
            Self.decode(#"{"added_at": "2014-09-01T00:00:00Z", "track": \#(Self.trackJSON(album: a, number: t))}"#)
        }
        return Page(items: items, next: nil, total: items.count)
    }

    func addItems(playlistID: String, uris: [String], position: Int?) async throws -> String { "s" }
    func reorder(playlistID: String, rangeStart: Int, insertBefore: Int, snapshotID: String?) async throws -> String { "s" }
}
#endif
