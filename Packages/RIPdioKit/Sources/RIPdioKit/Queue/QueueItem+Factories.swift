import Foundation

extension QueueItem {
    /// A whole album; `tracks` should be every page of the album's tracks.
    public static func from(album: Album, tracks: [Track]) -> QueueItem {
        QueueItem(kind: .album(id: album.id), title: album.name,
                  subtitle: album.artists.map(\.name).joined(separator: ", "),
                  artURL: artURL(album.images),
                  trackURIs: playable(tracks))
    }

    /// A playlist; removed items, episodes and local files (which Connect can't play) are skipped.
    public static func from(playlist: Playlist, items: [PlaylistItem]) -> QueueItem {
        QueueItem(kind: .playlist(id: playlist.id), title: playlist.name,
                  subtitle: "by \(playlist.ownerName)",
                  artURL: artURL(playlist.images),
                  trackURIs: playable(items.compactMap(\.track)))
    }

    /// One song. Subtitle is Rdio's "Artist – Album" (en dash).
    public static func from(track: Track) -> QueueItem {
        let artist = track.artists.map(\.name).joined(separator: ", ")
        let subtitle = track.album.map { "\(artist) \u{2013} \($0.name)" } ?? artist
        return QueueItem(kind: .track(id: track.id), title: track.name, subtitle: subtitle,
                         artURL: artURL(track.album?.images ?? []), trackURIs: playable([track]))
    }

    /// Spotify lists images largest first.
    static func artURL(_ images: [SpotifyImage]) -> URL? {
        images.first.flatMap { URL(string: $0.url) }
    }

    private static func playable(_ tracks: [Track]) -> [String] {
        tracks.map(\.uri).filter { !$0.hasPrefix("spotify:local:") }
    }
}
