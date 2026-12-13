import Foundation
import RIPdioKit

/// The app's one set of ListenBrainz and MusicBrainz clients, shared by discovery, stations,
/// rAIdio and Recommendations. The MusicBrainz lookup and the station source keep disk caches,
/// so there is one of each. The ListenBrainz token is read from the Keychain on each use; when it
/// changes (added or removed in Settings) the client and the station source are rebuilt, so the
/// token applies without a relaunch.
final class ListenBrainzHub: @unchecked Sendable {
    let musicBrainz: MusicBrainzLookup
    /// Public reads (sitewide charts, popularity): no token, so nothing personal is attached.
    let publicClient = ListenBrainz()
    private let token: @Sendable () -> String?
    private let lock = NSLock()
    private var current: (token: String?, client: ListenBrainz, stations: ListenBrainzStationSource)?

    init(token: @escaping @Sendable () -> String?, musicBrainz: MusicBrainzLookup = MusicBrainzLookup()) {
        self.token = token
        self.musicBrainz = musicBrainz
    }

    private func pair() -> (client: ListenBrainz, stations: ListenBrainzStationSource) {
        let t = token().map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        return lock.withLock {
            if let current, current.token == t { return (current.client, current.stations) }
            let client = ListenBrainz(token: t)
            let stations = ListenBrainzStationSource(listenBrainz: client, artists: musicBrainz)
            current = (t, client, stations)
            return (client, stations)
        }
    }

    /// The user's client (with their token when one is saved).
    var client: ListenBrainz { pair().client }
    var stations: ListenBrainzStationSource { pair().stations }

    /// rAIdio's tools and the taste profile read through this, so a new token applies at once.
    var raidio: any RAIdioListenBrainz { Source(hub: self) }

    private struct Source: RAIdioListenBrainz {
        let hub: ListenBrainzHub
        private var inner: RAIdioListenBrainzSource {
            let p = hub.pair()
            return RAIdioListenBrainzSource(listenBrainz: p.client, stations: p.stations)
        }
        func similarArtists(to name: String, limit: Int) async throws -> [String] {
            try await inner.similarArtists(to: name, limit: limit)
        }
        func topTracks(of artist: String, limit: Int) async throws -> [String] {
            try await inner.topTracks(of: artist, limit: limit)
        }
        func userTopArtists(user: String, range: LBRange, count: Int) async throws -> [LBArtist] {
            try await inner.userTopArtists(user: user, range: range, count: count)
        }
        func recentListens(user: String, count: Int) async throws -> [LBListen] {
            try await inner.recentListens(user: user, count: count)
        }
        func userTopReleaseGroups(user: String, range: LBRange, count: Int) async throws -> [LBReleaseGroup] {
            try await inner.userTopReleaseGroups(user: user, range: range, count: count)
        }
    }

    /// ListenBrainz's own recommendations (the fallback without an AI key).
    struct CF: CFRecommending {
        let hub: ListenBrainzHub
        func albums(user: String, offset: Int, count: Int) async throws -> (picks: [RecommendationPick], total: Int) {
            try await ListenBrainzCF(listenBrainz: hub.client).albums(user: user, offset: offset, count: count)
        }
    }
}

extension AppModel {
    /// Discovery over the real services: ListenBrainz and MusicBrainz for Trending Everyone, Browse,
    /// label pages and the New Releases ranking; Spotify for everything that is the user's own; and the
    /// Recommendations feed on the user's AI key (shared `requestGuard`) or ListenBrainz.
    static func liveDiscovery(api: SpotifyAPI, library: LibraryStore, limiter: RequestLimiter,
                              resolver: SpotifyResolver, listenBrainz hub: ListenBrainzHub,
                              corpus: SpotifyNameCorpus, requestGuard: RAIdioRequestGuard,
                              artistAlbums: ArtistAlbumsCache) -> DiscoveryModel {
        let keychain = KeychainStore(service: keychainService)
        let ranks = SitewideArtistRanks(listenBrainz: hub.publicClient)
        let newThisWeek = SpotifyNewReleases(search: api, limiter: limiter, ranks: { ranks })
        let apple = AppleNewReleases()
        let country = (Locale.current.region?.identifier ?? "US").lowercased()
        let snapshot: @Sendable () async -> LibrarySnapshot = {
            await MainActor.run {
                LibrarySnapshot(savedAlbums: library.albums, followedArtists: library.artists,
                                playlists: library.playlists,
                                // Known to be empty, or something is there: not "still loading" (F76).
                                isLoaded: library.isKnown)
            }
        }
        let service = DiscoveryService(
            spotify: api,
            listenBrainz: hub.publicClient,
            genres: hub.musicBrainz,
            resolver: resolver,
            library: snapshot,
            playLog: PlayLog(),
            outThisWeek: { try await newThisWeek.albums() },
            popularNew: { try await apple.albums(country: country) },
            limiter: limiter,
            artistAlbums: artistAlbums,
            artistAlbumsBlockedUntil: { [quota = api.quota] in
                quota.blockedUntil(path: DiscoveryService.artistAlbumsEndpoint)
            },
            // Label pages: the same MusicBrainz lookup (one throttle, one cache).
            labels: hub.musicBrainz)
        let inputs: @Sendable () -> RecommendationInputs = { recommendationInputs(keychain: keychain) }
        let agent = RecommendationAgent(
            makeProvider: { checker in
                let s = Settings()
                return try LLMProviders.make(kind: s.aiProvider, model: s.aiModel, compatibleBaseURL: s.compatibleBaseURL,
                                             key: { keychain.get($0) }, checker: checker)
            },
            requestGuard: requestGuard,
            spotifyNames: { corpus.names })
        let cache = DiscoveryCache()
        let feed = RecommendationFeed(
            fileURL: cache.fileURL(DiscoveryCache.Key.recommendationsFeed),
            taste: TasteProfileBuilder(listenBrainz: hub.raidio),
            agent: { inputs().aiConfigured ? agent : nil },
            cf: ListenBrainzHub.CF(hub: hub),
            lazy: LazyResolver(resolver: resolver),
            library: snapshot,
            inputs: inputs,
            requestGuard: requestGuard,
            // Not signed in: no AI batch is bought; the page shows the sign-in message.
            spotifySignedIn: { !(keychain.get(.spotifyRefreshToken) ?? "").isEmpty })
        return DiscoveryModel(source: service, recommendations: feed, cache: cache,
                              recommendationInputs: inputs,
                              spotifyReady: { !(keychain.get(.spotifyClientID) ?? "").isEmpty },
                              artistPagesBlocked: { [quota = api.quota] in
                                  quota.blockedUntil(path: DiscoveryService.artistAlbumsEndpoint) != nil
                              },
                              libraryLoaded: { library.isKnown })
    }

    /// What Recommendations decides on, read fresh from Settings and the Keychain.
    nonisolated static func recommendationInputs(keychain: KeychainStore) -> RecommendationInputs {
        let s = Settings()
        let configured = isAIProviderSetUp(settings: s) { keychain.get($0) }
        let model = s.aiModel.trimmingCharacters(in: .whitespacesAndNewlines)
        var identity = s.aiProvider.rawValue + "/" + (model.isEmpty ? LLMProviders.defaultModel(for: s.aiProvider) ?? "" : model)
        if s.aiProvider == .compatible { identity += "@" + (s.compatibleBaseURL?.absoluteString ?? "") }
        return RecommendationInputs(username: s.listenBrainzUsername, taste: s.tasteDescription,
                                    aiConfigured: configured, aiIdentity: identity,
                                    disclosureAccepted: s.raidioDisclosureAccepted)
    }
}

extension LibraryStore {
    /// Something is in the library, or a load finished knowing it is empty: not "still loading".
    /// "New from your artists" waits for this (F76).
    var isKnown: Bool { !artists.isEmpty || !albums.isEmpty || (albumsComplete && loadError == nil) }
}
