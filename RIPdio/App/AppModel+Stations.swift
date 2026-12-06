import Foundation
import RIPdioKit

extension AppModel {
    /// Stations over the real services. The Last.fm key is read on each use, so adding one in
    /// Settings turns similar-artist mixing on without a relaunch; without one, stations are built
    /// from the artist's own Spotify albums and the library.
    static func liveStations(api: SpotifyAPI, library: LibraryStore, limiter: RequestLimiter,
                             resolver: SpotifyResolver) -> StationBuilder {
        let keychain = KeychainStore(service: keychainService)
        let catalog = SpotifyStationCatalog(spotify: api, artistID: { await resolver.artist($0)?.id },
                                            limiter: limiter)
        return StationBuilder(
            lastFM: {
                guard let key = keychain.get(.lastfmAPIKey), !key.isEmpty else { return nil }
                return LastFM(apiKey: key)
            },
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
            })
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

    /// Builds a station and plays it. The latest request wins; if nothing can be found the error
    /// strip says so and nothing is queued.
    func startStation(_ kind: StationKind, gesture: PlayGesture = .plain) {
        stationTask?.cancel()
        let seed = StationSeed(kind: kind, adventurousness: adventurousness)
        isBuildingStation = true
        stationTask = Task {
            defer { if !Task.isCancelled { isBuildingStation = false } }
            do {
                let uris = try await stationBuilder.nextBatch(for: seed, size: Self.stationBatchSize, exclude: [])
                guard !Task.isCancelled else { return }
                guard !uris.isEmpty else { throw StationError.empty }
                actionError = nil
                coordinator.play(.station(seed, trackURIs: uris), gesture: gesture)
            } catch is CancellationError {
                return
            } catch {
                actionError = UserFacingError(message: "Couldn\u{2019}t build this station.")
            }
        }
    }
}
