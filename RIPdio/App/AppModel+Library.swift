import AppKit
import Foundation
import RIPdioKit

/// Anything the "+" menu, a play button or a drag can act on.
enum ActionTarget: Hashable {
    case album(Album)
    case track(Track)
    case playlist(Playlist)
    case artist(Artist)

    var uri: String {
        switch self {
        case .album(let a): a.uri
        case .track(let t): t.uri
        case .playlist(let p): p.uri
        case .artist(let a): a.uri
        }
    }

    /// Albums and songs can be hearted; Spotify has no "save" for playlists or artists here.
    var canFavorite: Bool {
        switch self {
        case .album, .track: true
        case .playlist, .artist: false
        }
    }

    var canQueue: Bool { if case .artist = self { false } else { true } }

    /// The artist a station started from this item is built around (an album's or song's first
    /// artist); nil for playlists, which have no single artist.
    var stationArtist: String? {
        switch self {
        case .album(let a): a.artists.first?.name
        case .track(let t): t.artists.first?.name
        case .artist(let a): a.name
        case .playlist: nil
        }
    }
}

/// The open "+" menu and where its button sits, in window coordinates.
struct ActionMenuRequest: Identifiable, Equatable {
    let id = UUID()
    let target: ActionTarget
    let anchor: CGRect
}

extension AppModel {
    // MARK: Playing

    /// Plays an album, playlist or song. Pass `PlayGesture.current()` read at the click.
    /// `startingAt` (a song URI on an album or playlist page) starts there and plays on through.
    func play(_ target: ActionTarget, gesture: PlayGesture, shuffle: Bool = false, startingAt uri: String? = nil) {
        Task {
            do {
                let item = try await queueItem(for: target, startingAt: uri)
                guard !item.trackURIs.isEmpty else {
                    actionError = UserFacingError(message: "There's nothing playable in \u{201C}\(item.title)\u{201D}.")
                    return
                }
                coordinator.play(item, gesture: gesture)
                if shuffle { coordinator.setShuffle(true) }
            } catch {
                actionError = UserFacingError(error, fallback: "Couldn't load that to play. Try again.")
            }
        }
    }

    func queueItem(for target: ActionTarget, startingAt uri: String? = nil) async throws -> QueueItem {
        switch target {
        case .album(let a):
            return .from(album: a, tracks: try await catalog.allAlbumTracks(id: a.id), startingAt: uri)
        case .track(let t): return .from(track: t)
        case .playlist(let p):
            return .from(playlist: p, items: try await catalog.allPlaylistItems(id: p.id), startingAt: uri)
        case .artist: throw SpotifyError.notFound   // stations come in a later task
        }
    }

    // MARK: Favorites and playlists

    /// Hearts or un-hearts; Favorites gains or loses the album or song once Spotify agrees.
    func toggleFavorite(_ target: ActionTarget) {
        Task {
            // Blocked: skip the album lookup too; the store says why nothing happened.
            if library.heartsBlockedUntil != nil { await library.toggleSaved(uri: target.uri); return }
            switch target {
            case .album(let a):
                // Discovery tiles can hold a partial album (no track count, sometimes no artists);
                // Favorites gets the full one.
                let full = a.totalTracks == 0 ? ((try? await catalog.album(id: a.id)) ?? a) : a
                await library.toggleSaved(full)
            case .track(let t): await library.toggleSaved(t)
            default: await library.toggleSaved(uri: target.uri)
            }
        }
    }

    /// Spotify track URIs for dropped or chosen items: albums and playlists expand to their songs.
    func trackURIs(for uris: [String]) async throws -> [String] {
        var out: [String] = []
        for uri in uris {
            let parts = uri.split(separator: ":")
            guard parts.count == 3, parts[0] == "spotify" else { continue }
            let id = String(parts[2])
            switch parts[1] {
            case "track": out.append(uri)
            case "album": out += try await catalog.allAlbumTracks(id: id).map(\.uri)
            case "playlist": out += try await catalog.allPlaylistItems(id: id).compactMap(\.track?.uri)
            default: continue
            }
        }
        return out.filter { !$0.hasPrefix("spotify:local:") }
    }

    /// Adds songs to the end of a playlist, reporting failure in the error strip.
    func addToPlaylist(_ playlistID: String, uris: [String]) {
        let name = playlists.first { $0.id == playlistID }?.name ?? "the playlist"
        Task {
            do {
                let tracks = try await trackURIs(for: uris)
                guard !tracks.isEmpty else {
                    actionError = UserFacingError(message: "Nothing to add to \u{201C}\(name)\u{201D}.")
                    return
                }
                // Spotify takes at most 100 per request.
                for start in stride(from: 0, to: tracks.count, by: 100) {
                    let snapshot = try await catalog.addItems(playlistID: playlistID,
                                                              uris: Array(tracks[start..<min(start + 100, tracks.count)]),
                                                              position: nil)
                    // The playlist's cached rows are for the old version; the page reloads it.
                    library.noteSnapshot(snapshot, playlistID: playlistID)
                }
                playlistEdits += 1
            } catch {
                actionError = UserFacingError(message: "Couldn't add to \u{201C}\(name)\u{201D}. Try again.")
            }
        }
    }

    func openInSpotify(_ uri: String) {
        if let url = SpotifyLink.url(for: uri) { NSWorkspace.shared.open(url) }
    }

    func open(_ target: ActionTarget) {
        switch target {
        case .album(let a): navigate(.album(id: a.id))
        case .playlist(let p): navigate(.playlist(id: p.id))
        case .artist(let a): navigate(.artist(id: a.id))
        case .track(let t): if let al = t.album { navigate(.album(id: al.id)) }
        }
    }

    var editablePlaylists: [SidebarPlaylist] { playlists.filter(\.editable) }
}
