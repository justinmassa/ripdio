import Foundation

extension SpotifyResolver: StationTrackResolving {
    public func resolveStationTrack(artist: String, title: String) async -> StationTrackResolution {
        switch await resolveTrack(artist: artist, title: title) {
        case .found(let t):
            // Local files and unplayable songs can't be sent to Connect.
            if t.isPlayable == false || t.uri.hasPrefix("spotify:local:") { return .miss }
            return .found(StationTrack(uri: t.uri, artist: artist))
        case .miss: return .miss
        case .failed: return .failed
        }
    }
}

extension LastFM: StationLastFM {
    public func similarArtistNames(_ artist: String, limit: Int) async throws -> [String] {
        try await similarArtists(artist, limit: limit).map(\.name)
    }
    public func topTrackNames(_ artist: String, limit: Int) async throws -> [String] {
        try await artistTopTracks(artist, limit: limit).map(\.name)
    }
}

/// The Spotify reads `SpotifyStationCatalog` needs.
public protocol StationSpotify: Sendable {
    func artistAlbums(id: String, groups: [AlbumGroup], offset: Int) async throws -> Page<Album>
    func albumTracks(id: String, offset: Int) async throws -> Page<Track>
}
extension SpotifyAPI: StationSpotify {}

/// An artist's own songs from Spotify: the songs on their first few albums and singles.
/// Every call goes through the shared limiter. Used when there is no Last.fm key.
public actor SpotifyStationCatalog: StationCatalog {
    private let spotify: any StationSpotify
    private let artistID: @Sendable (String) async -> String?
    private let limiter: RequestLimiter
    private let albumLimit: Int

    /// - Parameter artistID: finds a Spotify artist ID from a name (`SpotifyResolver.artist`).
    public init(spotify: any StationSpotify, artistID: @escaping @Sendable (String) async -> String?,
                limiter: RequestLimiter = RequestLimiter(permits: 4), albumLimit: Int = 6) {
        self.spotify = spotify
        self.artistID = artistID
        self.limiter = limiter
        self.albumLimit = albumLimit
    }

    public func tracks(byArtist name: String) async throws -> [StationTrack] {
        guard let id = await artistID(name) else { return [] }
        try Task.checkCancellation()
        let spotify = self.spotify
        let albums = try await limiter.run { try await spotify.artistAlbums(id: id, groups: [.album, .single], offset: 0) }
        // Albums are fetched together (the limiter keeps four in flight) and kept in album order.
        let wanted = Array(albums.items.prefix(albumLimit))
        let pages = try await withThrowingTaskGroup(of: (Int, [Track]).self) { group in
            for (i, album) in wanted.enumerated() {
                group.addTask {
                    do {
                        return (i, try await self.limiter.run { try await spotify.albumTracks(id: album.id, offset: 0) }.items)
                    } catch {
                        if isCancellation(error) { throw CancellationError() }
                        return (i, [])   // one album failing leaves the others
                    }
                }
            }
            var all = [[Track]](repeating: [], count: wanted.count)
            for try await (i, tracks) in group { all[i] = tracks }
            return all
        }
        let out = pages.flatMap { $0 }
            .filter { $0.isPlayable != false && !$0.uri.hasPrefix("spotify:local:") }
            .map { StationTrack(uri: $0.uri, artist: name) }
        return out
    }
}
