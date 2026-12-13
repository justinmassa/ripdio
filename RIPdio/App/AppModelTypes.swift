import Foundation
import RIPdioKit

/// Every place the main content area can show. Later tasks add a view for each.
enum Route: Hashable {
    case home, trending, newReleases, recommendations, browse, stations
    case favorites, playlist(id: String), playlists
    case album(id: String), artist(id: String), search(String)
    /// One Browse genre or mood.
    case tag(String)
    /// A record label's page (MusicBrainz): its albums, newest first, and its station.
    case label(RecordLabel)
    case raidio, settings
    /// "How RIPdio works": what each service does, what stays on this Mac, credits.
    case howItWorks

    var title: String {
        switch self {
        case .home: "Home"
        case .trending: "Trending"
        case .newReleases: "New Releases"
        case .recommendations: "Recommendations"
        case .browse: "Browse"
        case .stations: "Stations"
        case .favorites: "Favorites"
        case .playlist: "Playlist"
        case .playlists: "Playlists"
        case .album: "Album"
        case .artist: "Artist"
        case .search(let q): q.isEmpty ? "Search" : "Search for \u{201C}\(q)\u{201D}"
        case .tag(let t): t
        case .label(let l): l.name
        case .raidio: "rAIdio"
        case .settings: "Settings"
        case .howItWorks: "How RIPdio works"
        }
    }
}

/// A playlist as the sidebar lists it.
struct SidebarPlaylist: Identifiable, Hashable {
    let id: String
    let name: String
    /// Owned or collaborative: songs can be dropped on it and it's offered in "Add to playlist".
    var editable = true
}

/// Loads cached art bytes; handed to views through the environment.
struct ArtDataLoader: Sendable {
    let load: @Sendable (URL) async throws -> Data
}

/// The one token source behind `SpotifyAPI`. Onboarding and Settings swap the `SpotifyAuth` in
/// when a Client ID is saved, so the app never needs a relaunch.
final class SpotifyTokenSwitch: SpotifyTokenProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _auth: SpotifyAuth?

    init(_ auth: SpotifyAuth?) { _auth = auth }

    var auth: SpotifyAuth? {
        get { lock.withLock { _auth } }
        set { lock.withLock { _auth = newValue } }
    }

    func accessToken() async throws -> String {
        guard let auth else { throw SpotifyAuthError.notSignedIn }
        return try await auth.accessToken()
    }

    func invalidateAccessToken() async { await auth?.invalidateAccessToken() }
}
