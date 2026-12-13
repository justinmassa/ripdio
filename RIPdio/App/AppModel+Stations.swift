import Foundation
import OSLog
import RIPdioKit

private let stationLog = Logger(subsystem: "app.ripdio", category: "stations")

extension AppModel {
    /// Stations over the real services: similar artists and top songs from ListenBrainz (no account
    /// needed for similar artists; top songs use the token when one is saved). Whatever ListenBrainz
    /// can't answer falls back to the artist's own Spotify songs and the library. Label stations
    /// draw from the label's newest albums (MusicBrainz, through the shared lookup), found on
    /// Spotify with the shared resolver and limiter.
    static func liveStations(api: SpotifyAPI, library: LibraryStore, limiter: RequestLimiter,
                             resolver: SpotifyResolver, listenBrainz hub: ListenBrainzHub,
                             artistAlbums: ArtistAlbumsCache) -> StationBuilder {
        let catalog = SpotifyStationCatalog(spotify: api, artistID: { await resolver.artist($0)?.id },
                                            limiter: limiter, artistAlbums: artistAlbums)
        let labels = LabelStation(
            pool: { [fetcher = LabelFetcher(source: hub.musicBrainz)] in
                try await fetcher.pool(labelID: $0, target: LabelStation.poolSize)
            },
            resolver: resolver, spotify: api, limiter: limiter)
        return StationBuilder(
            similarity: { hub.stations },
            resolver: resolver,
            catalog: catalog,
            library: {
                await MainActor.run {
                    var names = library.artists.map(\.name)
                    names += library.albums.compactMap { $0.artists.first?.name }
                    names += library.tracks.compactMap { $0.artists.first?.name }
                    let songs = library.tracks.compactMap { t -> StationTrack? in
                        guard let artist = t.artists.first?.name, !t.uri.hasPrefix("spotify:local:") else { return nil }
                        return StationTrack(uri: t.uri, artist: artist)
                    }
                    return StationLibrary(artists: names, tracks: songs)
                }
            },
            labels: labels)
    }

    /// Hooks AutoPlay and station refills into the coordinator.
    func wireStations(_ builder: StationBuilder) {
        coordinator.stationRefiller = { seed, exclude in
            // The slider applies to refills too, so moving it changes what plays next.
            var seed = seed
            seed.adventurousness = Settings().adventurousness
            return try await builder.nextBatch(for: seed, size: Self.stationBatchSize, exclude: exclude)
        }
        coordinator.autoPlayProvider = { [coordinator] in
            let (artist, exclude) = await MainActor.run { (coordinator.lastPlayedArtist, coordinator.autoPlayExclusions) }
            guard let artist else { return nil }
            let seed = StationSeed(kind: .autoPlay(fromArtist: artist), adventurousness: Settings().adventurousness)
            // Runs off the playback chain; the coordinator drops the result if the user acted meanwhile.
            guard let uris = try? await builder.nextBatch(for: seed, size: Self.stationBatchSize, exclude: exclude),
                  !uris.isEmpty else { return nil }
            return QueueItem.station(seed, trackURIs: uris)
        }
    }

    static let stationBatchSize = 10

    /// Builds a station and plays it. The latest request wins. Whatever stops it is said on screen
    /// (`StationMessages`) and logged: You FM checks the library first, since it is made from it.
    func startStation(_ kind: StationKind, gesture: PlayGesture = .plain) {
        stationTask?.cancel()
        let seed = StationSeed(kind: kind, adventurousness: adventurousness)
        let name = kind.displayTitle
        stationLog.notice("station start: \(name, privacy: .private) (adventurousness \(seed.adventurousness, format: .fixed(precision: 2)))")
        if kind == .youFM, let blocker = StationMessages.youFMBlocker(
            libraryIsEmpty: library.tracks.isEmpty && library.albums.isEmpty && library.artists.isEmpty,
            isLoading: library.isLoading,
            libraryBlockedUntil: SpotifyQuota.persistent.blockedUntil(path: "/me/tracks"),
            loadError: library.loadError, signedIn: isSignedIn || isPreview,
            libraryLoaded: library.tracksComplete || library.albumsComplete) {
            stationLog.notice("station not started: \(blocker.message, privacy: .public)")
            isBuildingStation = false
            actionError = blocker
            return
        }
        isBuildingStation = true
        actionError = nil
        stationTask = Task {
            defer { if !Task.isCancelled { isBuildingStation = false } }
            do {
                let uris = try await stationBuilder.nextBatch(for: seed, size: Self.stationBatchSize, exclude: [])
                guard !Task.isCancelled else { return }
                guard !uris.isEmpty else { throw StationError.empty }
                stationLog.notice("station built: \(uris.count) songs")
                actionError = nil
                coordinator.play(.station(seed, trackURIs: uris), gesture: gesture)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let shown = StationMessages.failure(error, kind: kind)
                stationLog.error("station failed: \(String(describing: error), privacy: .public); shown: \(shown.message, privacy: .public)")
                actionError = shown
            }
        }
    }
}
