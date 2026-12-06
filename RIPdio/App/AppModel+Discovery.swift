import Foundation
import RIPdioKit

extension AppModel {
    /// Discovery over the real services. The Last.fm key is read from the Keychain on each use,
    /// so adding one in Settings turns the Last.fm sections on without a relaunch.
    static func liveDiscovery(api: SpotifyAPI, library: LibraryStore) -> DiscoveryModel {
        let keychain = KeychainStore(service: keychainService)
        let lastFM: @Sendable () -> LastFM? = {
            guard let key = keychain.get(.lastfmAPIKey), !key.isEmpty else { return nil }
            return LastFM(apiKey: key)
        }
        // One limiter for every Spotify call discovery makes: resolver searches and artist polls.
        let limiter = RequestLimiter(permits: 4)
        let resolver = SpotifyResolver(search: api, limiter: limiter)
        let newThisWeek = SpotifyNewReleases(search: api, limiter: limiter, listeners: { lastFM() })
        let apple = AppleNewReleases()
        let country = (Locale.current.region?.identifier ?? "US").lowercased()
        let service = DiscoveryService(
            spotify: api,
            lastFM: { lastFM() },
            resolver: resolver,
            library: {
                await MainActor.run {
                    LibrarySnapshot(savedAlbums: library.albums, followedArtists: library.artists,
                                    playlists: library.playlists)
                }
            },
            playLog: PlayLog(),
            outThisWeek: { try await newThisWeek.albums() },
            popularNew: { try await apple.albums(country: country) },
            limiter: limiter)
        return DiscoveryModel(source: service, cache: DiscoveryCache(), lastFMKeyExists: { lastFM() != nil },
                              spotifyReady: { !(keychain.get(.spotifyClientID) ?? "").isEmpty })
    }
}
