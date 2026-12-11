import Foundation

// Decoded with `SpotifyAPI.decoder` (convertFromSnakeCase). Types whose JSON shape differs from
// the flat model (Album.upc, Playlist owner/count, Track.id for local files) read the flat key
// first, then the Spotify shape, so encoding a model and decoding it again round-trips.

public struct SpotifyImage: Codable, Sendable, Hashable {
    public let url: String
    public let width: Int?
    public let height: Int?

    public init(url: String, width: Int? = nil, height: Int? = nil) {
        self.url = url; self.width = width; self.height = height
    }
}

public struct ArtistRef: Codable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let uri: String

    public init(id: String, name: String, uri: String) {
        self.id = id; self.name = name; self.uri = uri
    }
}

public struct Artist: Codable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let uri: String
    public let images: [SpotifyImage]
    public let genres: [String]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        uri = try c.decode(String.self, forKey: .uri)
        images = try c.decodeIfPresent([SpotifyImage].self, forKey: .images) ?? []
        genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
    }
}

/// Album as embedded in a track.
public struct AlbumRef: Codable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let uri: String
    public let images: [SpotifyImage]

    public init(id: String, name: String, uri: String, images: [SpotifyImage]) {
        self.id = id; self.name = name; self.uri = uri; self.images = images
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        uri = try c.decode(String.self, forKey: .uri)
        images = try c.decodeIfPresent([SpotifyImage].self, forKey: .images) ?? []
    }
}

public struct Album: Codable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let uri: String
    public let artists: [ArtistRef]
    public let images: [SpotifyImage]
    public let releaseDate: String
    public let totalTracks: Int
    public let upc: String?
    public let albumType: String

    private enum CodingKeys: String, CodingKey {
        case id, name, uri, artists, images, releaseDate, totalTracks, upc, albumType, externalIds
    }
    private struct ExternalIDs: Decodable { let upc: String? }

    public init(id: String, name: String, uri: String, artists: [ArtistRef], images: [SpotifyImage],
                releaseDate: String = "", totalTracks: Int = 0, upc: String? = nil, albumType: String = "album") {
        self.id = id; self.name = name; self.uri = uri; self.artists = artists; self.images = images
        self.releaseDate = releaseDate; self.totalTracks = totalTracks; self.upc = upc; self.albumType = albumType
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        uri = try c.decode(String.self, forKey: .uri)
        artists = try c.decodeIfPresent([ArtistRef].self, forKey: .artists) ?? []
        images = try c.decodeIfPresent([SpotifyImage].self, forKey: .images) ?? []
        releaseDate = try c.decodeIfPresent(String.self, forKey: .releaseDate) ?? ""
        totalTracks = try c.decodeIfPresent(Int.self, forKey: .totalTracks) ?? 0
        albumType = try c.decodeIfPresent(String.self, forKey: .albumType) ?? "album"
        let flat = try c.decodeIfPresent(String.self, forKey: .upc)
        upc = try flat ?? c.decodeIfPresent(ExternalIDs.self, forKey: .externalIds)?.upc
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(name, forKey: .name); try c.encode(uri, forKey: .uri)
        try c.encode(artists, forKey: .artists); try c.encode(images, forKey: .images)
        try c.encode(releaseDate, forKey: .releaseDate); try c.encode(totalTracks, forKey: .totalTracks)
        try c.encode(albumType, forKey: .albumType); try c.encodeIfPresent(upc, forKey: .upc)
    }
}

public struct Track: Codable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let uri: String
    public let durationMs: Int
    public let trackNumber: Int
    public let explicit: Bool
    public let artists: [ArtistRef]
    public let album: AlbumRef?
    public let isPlayable: Bool?

    public init(id: String, name: String, uri: String, durationMs: Int, trackNumber: Int, explicit: Bool,
                artists: [ArtistRef], album: AlbumRef?, isPlayable: Bool?) {
        self.id = id; self.name = name; self.uri = uri; self.durationMs = durationMs
        self.trackNumber = trackNumber; self.explicit = explicit; self.artists = artists
        self.album = album; self.isPlayable = isPlayable
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        uri = try c.decode(String.self, forKey: .uri)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? uri  // local files have a null id
        durationMs = try c.decode(Int.self, forKey: .durationMs)
        trackNumber = try c.decodeIfPresent(Int.self, forKey: .trackNumber) ?? 0
        explicit = try c.decodeIfPresent(Bool.self, forKey: .explicit) ?? false
        artists = try c.decodeIfPresent([ArtistRef].self, forKey: .artists) ?? []
        album = try c.decodeIfPresent(AlbumRef.self, forKey: .album)
        isPlayable = try c.decodeIfPresent(Bool.self, forKey: .isPlayable)
    }
}

public struct Playlist: Codable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let uri: String
    public let ownerID: String
    public let ownerName: String
    public let collaborative: Bool
    public let images: [SpotifyImage]
    public let snapshotID: String
    public let trackCount: Int

    private enum CodingKeys: String, CodingKey {
        case id, name, uri, collaborative, images, owner, items, tracks
        case ownerID = "ownerId", ownerName, snapshotID = "snapshotId", trackCount
    }
    /// Spotify sends `"id": null` for the owner of some followed playlists (seen live: an owner
    /// account that is gone, `"href": ".../users/null"`); one of those failed the whole page.
    private struct Owner: Decodable { let id: String?; let displayName: String? }
    /// The byline for a playlist whose owner Spotify doesn't name.
    public static let unknownOwnerName = "Unknown"
    private struct Total: Decodable { let total: Int? }

    private init(_ p: Playlist, snapshotID: String) {
        id = p.id; name = p.name; uri = p.uri; ownerID = p.ownerID; ownerName = p.ownerName
        collaborative = p.collaborative; images = p.images; trackCount = p.trackCount
        self.snapshotID = snapshotID
    }

    /// The same playlist at another version (an edit RIPdio made handed back a new snapshot ID).
    public func withSnapshotID(_ snapshotID: String) -> Playlist { Playlist(self, snapshotID: snapshotID) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        uri = try c.decode(String.self, forKey: .uri)
        collaborative = try c.decodeIfPresent(Bool.self, forKey: .collaborative) ?? false
        images = try c.decodeIfPresent([SpotifyImage].self, forKey: .images) ?? []  // null when empty
        snapshotID = try c.decodeIfPresent(String.self, forKey: .snapshotID) ?? ""
        if let flat = try c.decodeIfPresent(String.self, forKey: .ownerID) {
            ownerID = flat
            ownerName = try c.decodeIfPresent(String.self, forKey: .ownerName) ?? flat
        } else {
            let o = try c.decodeIfPresent(Owner.self, forKey: .owner)
            ownerID = o?.id ?? ""
            ownerName = o?.displayName ?? o?.id ?? Self.unknownOwnerName
        }
        // Feb 2026 renamed the playlist `tracks` object to `items`; accept either.
        if let n = try c.decodeIfPresent(Int.self, forKey: .trackCount) {
            trackCount = n
        } else {
            let t = try c.decodeIfPresent(Total.self, forKey: .items) ?? c.decodeIfPresent(Total.self, forKey: .tracks)
            trackCount = t?.total ?? 0
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(name, forKey: .name); try c.encode(uri, forKey: .uri)
        try c.encode(collaborative, forKey: .collaborative); try c.encode(images, forKey: .images)
        try c.encode(ownerID, forKey: .ownerID); try c.encode(ownerName, forKey: .ownerName)
        try c.encode(snapshotID, forKey: .snapshotID); try c.encode(trackCount, forKey: .trackCount)
    }
}

/// One row of a playlist. `track` is nil for removed items and for podcast episodes.
public struct PlaylistItem: Codable, Sendable, Hashable {
    public let addedAt: String?
    public let track: Track?

    private enum CodingKeys: String, CodingKey { case addedAt, track, item }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        addedAt = try c.decodeIfPresent(String.self, forKey: .addedAt)
        // Feb 2026 renamed `track` to `item`; episodes don't fit Track and decode to nil.
        track = (try? c.decodeIfPresent(Track.self, forKey: .item))
            ?? (try? c.decodeIfPresent(Track.self, forKey: .track))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(addedAt, forKey: .addedAt)
        try c.encodeIfPresent(track, forKey: .track)
    }
}

public struct SavedAlbum: Codable, Sendable, Hashable {
    public let addedAt: String
    public let album: Album
}

public struct SavedTrack: Codable, Sendable, Hashable {
    public let addedAt: String
    public let track: Track
}

public struct ContextRef: Codable, Sendable, Hashable {
    public let uri: String
    public let type: String?
}

public struct PlayHistory: Codable, Sendable, Hashable {
    public let track: Track
    public let playedAt: String
    public let context: ContextRef?
}

public struct SpotifyUser: Codable, Sendable, Hashable {
    public let id: String
    public let displayName: String?
    public let product: String?
    public let images: [SpotifyImage]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        product = try c.decodeIfPresent(String.self, forKey: .product)
        images = try c.decodeIfPresent([SpotifyImage].self, forKey: .images) ?? []
    }
}

public struct Page<T: Codable & Sendable>: Codable, Sendable {
    public let items: [T]
    public let next: URL?
    public let total: Int
    /// Cursor for `GET /me/following` (cursor-paged, not offset-paged).
    public let cursorAfter: String?
    /// Rows Spotify sent on this page, null ones included. `items` drops nulls, but Spotify's
    /// `total` and offsets count them, so paging and completeness use this.
    public let rows: Int

    public init(items: [T], next: URL?, total: Int, cursorAfter: String? = nil, rows: Int? = nil) {
        self.items = items; self.next = next; self.total = total; self.cursorAfter = cursorAfter
        self.rows = rows ?? items.count
    }

    private enum CodingKeys: String, CodingKey { case items, next, total, cursors, cursorAfter }
    private struct Cursors: Decodable { let after: String? }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Search results can contain null entries (playlists especially); a malformed non-null entry still throws.
        let raw = try c.decode([T?].self, forKey: .items)
        rows = raw.count
        items = raw.compactMap { $0 }
        next = try c.decodeIfPresent(URL.self, forKey: .next)
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? items.count
        cursorAfter = try c.decodeIfPresent(String.self, forKey: .cursorAfter)
            ?? c.decodeIfPresent(Cursors.self, forKey: .cursors)?.after
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(items, forKey: .items); try c.encodeIfPresent(next, forKey: .next)
        try c.encode(total, forKey: .total); try c.encodeIfPresent(cursorAfter, forKey: .cursorAfter)
    }
}

public enum SearchType: String, Sendable, CaseIterable { case album, artist, track, playlist }

public struct SearchResults: Codable, Sendable {
    public let albums: Page<Album>?
    public let artists: Page<Artist>?
    public let tracks: Page<Track>?
    public let playlists: Page<Playlist>?
}

public enum TimeRange: String, Sendable { case shortTerm = "short_term", mediumTerm = "medium_term", longTerm = "long_term" }

public enum RepeatMode: String, Codable, Sendable { case off, context, track }

public enum AlbumGroup: String, Sendable { case album, single, appearsOn = "appears_on", compilation }
