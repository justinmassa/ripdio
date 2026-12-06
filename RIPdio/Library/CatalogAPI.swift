import Foundation
import RIPdioKit

/// Every Spotify call the library screens make, so `-RIPdioPreview` can stand in a fake.
protocol CatalogAPI: LibraryAPI {
    func album(id: String) async throws -> Album
    func albumTracks(id: String, offset: Int) async throws -> Page<Track>
    func artist(id: String) async throws -> Artist
    func artistAlbums(id: String, groups: [AlbumGroup], offset: Int) async throws -> Page<Album>
    func search(_ q: String, types: [SearchType], offset: Int) async throws -> SearchResults
    func playlistItems(id: String, offset: Int) async throws -> Page<PlaylistItem>
    @discardableResult
    func addItems(playlistID: String, uris: [String], position: Int?) async throws -> String
    @discardableResult
    func reorder(playlistID: String, rangeStart: Int, insertBefore: Int, snapshotID: String?) async throws -> String
}

extension SpotifyAPI: CatalogAPI {}

extension CatalogAPI {
    /// Every track on an album (Spotify pages them 50 at a time).
    func allAlbumTracks(id: String) async throws -> [Track] {
        try await collect { try await albumTracks(id: id, offset: $0) }
    }

    /// Every row of a playlist, nil-track rows included so positions match Spotify's.
    func allPlaylistItems(id: String) async throws -> [PlaylistItem] {
        try await collect { try await playlistItems(id: id, offset: $0) }
    }

    func allArtistAlbums(id: String, groups: [AlbumGroup]) async throws -> [Album] {
        try await collect(limit: 500) { try await artistAlbums(id: id, groups: groups, offset: $0) }
    }

    private func collect<T>(limit: Int = 10_000, _ fetch: (Int) async throws -> Page<T>) async throws -> [T] {
        var out: [T] = []
        while out.count < limit {
            let page = try await fetch(out.count)
            out += page.items
            if page.next == nil || page.items.isEmpty { break }
        }
        return out
    }
}

/// open.spotify.com links for "Open in Spotify".
enum SpotifyLink {
    /// "spotify:album:ID" → https://open.spotify.com/album/ID
    static func url(for uri: String) -> URL? {
        let parts = uri.split(separator: ":")
        guard parts.count == 3, parts[0] == "spotify" else { return nil }
        return URL(string: "https://open.spotify.com/\(parts[1])/\(parts[2])")
    }
}
