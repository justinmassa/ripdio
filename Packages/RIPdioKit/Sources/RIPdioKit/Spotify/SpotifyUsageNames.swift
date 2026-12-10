import Foundation

/// Plain names for Settings' Spotify usage lines (F07, F60, F75): the quota's block keys
/// ("library", "player", "/artists/{id}/albums") and its per-endpoint counts ("/search") read as
/// what the person uses ("artist pages", "search"), never as API paths.
public enum SpotifyUsageNames {
    public struct CountRow: Equatable, Sendable {
        public let name: String
        public let count: Int
    }

    public struct BlockRow: Equatable, Sendable {
        public let name: String
        public let until: Date
    }

    /// A block key or an endpoint as words. Keys saved by older builds have no leading slash.
    public static func plain(_ key: String) -> String {
        switch key {
        case "library": return "your library"
        // The player group's block: songs still start over AppleScript, with Spotify's window
        // flashing up, so what is lost is starting them without it (second review M4).
        case "player": return "starting songs without Spotify\u{2019}s window"
        case "search": return "search"
        default: break
        }
        let path = key.hasPrefix("/") ? key : "/" + key
        let folded = SpotifyQuota.endpoint(path)
        switch folded {
        case "/me": return "your profile"
        case "/me/tracks": return "Liked Songs"
        case "/me/albums": return "saved albums"
        case "/me/following": return "followed artists"
        case "/me/library", "/me/library/contains": return "hearts"
        case "/me/playlists": return "your playlists"
        case "/me/top/artists", "/me/top/tracks": return "your top artists and songs"
        case "/me/player/recently-played": return "recently played"
        case "/me/player/play": return "starting songs"
        case "/search": return "search"
        case "/albums", "/albums/{id}": return "albums"
        case "/albums/{id}/tracks": return "album songs"
        case "/artists/{id}", "/artists/{id}/albums", "/artists/{id}/top-tracks": return "artist pages"
        case "/playlists/{id}/items", "/playlists/{id}/tracks": return "playlist songs"
        case "/playlists/{id}": return "playlists"
        default: break
        }
        if folded == "/me/player" || folded.hasPrefix("/me/player/") { return "playback controls" }
        // Anything else: its path as words, IDs left out.
        let words = folded.split(separator: "/")
            .filter { $0 != "{id}" && $0 != "me" }
            .map { $0.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ") }
        return words.isEmpty ? "other requests" : words.joined(separator: " ")
    }

    /// Today's counts by plain name (endpoints that share a name are added up), biggest first,
    /// then by name.
    public static func counts(_ byEndpoint: [String: Int]) -> [CountRow] {
        var merged: [String: Int] = [:]
        for (endpoint, n) in byEndpoint { merged[plain(endpoint), default: 0] += n }
        return merged.map { CountRow(name: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    /// Spent allowances by plain name (the latest end when two share a name), sorted by name.
    public static func blocks(_ byKey: [String: Date]) -> [BlockRow] {
        var merged: [String: Date] = [:]
        for (key, until) in byKey { merged[plain(key)] = max(merged[plain(key)] ?? .distantPast, until) }
        return merged.map { BlockRow(name: $0.key, until: $0.value) }.sorted { $0.name < $1.name }
    }
}
