import Foundation
import Observation
import RIPdioKit

/// Spotify's song details (name, length) for the current queue item, by URI: the queue itself only
/// stores URIs. One instance lives on `AppModel` and is read by both now playing's Up next list and
/// the mini player's flip side, so showing both never asks Spotify twice for the same item.
@MainActor @Observable
final class QueueDetails {
    @ObservationIgnored private let catalog: any CatalogAPI
    private var details: [String: Track] = [:]
    /// The item `details` belongs to; set once its load has finished, even a failed one.
    private var detailsFor: UUID?
    /// The load in progress, so a second view asking for the same item waits for it instead of
    /// fetching again.
    @ObservationIgnored private var inFlight: (id: UUID, task: Task<Void, Never>)?

    init(catalog: any CatalogAPI) {
        self.catalog = catalog
    }

    /// The details for `uri` if they were loaded for `item`; nil otherwise (never a made-up song).
    func track(for uri: String, in item: QueueItem) -> Track? {
        detailsFor == item.id ? details[uri] : nil
    }

    /// True once `item`'s load has finished, found songs or not (a failed load counts).
    func isSettled(for item: QueueItem) -> Bool {
        detailsFor == item.id
    }

    /// Fetches song names and lengths for an album or playlist. Single songs and stations get
    /// none: only what Spotify reports as playing is known for them. A failed load leaves the
    /// item with no details (and isn't retried until the item changes). Nil clears the store.
    func load(for item: QueueItem?) async {
        guard let item else {
            inFlight?.task.cancel()
            inFlight = nil
            details = [:]
            detailsFor = nil
            return
        }
        guard detailsFor != item.id else { return }
        if let inFlight, inFlight.id == item.id {
            await inFlight.task.value
            return
        }
        // A newer item: the older fetch's result would be thrown away anyway.
        inFlight?.task.cancel()
        let id = item.id
        let kind = item.kind
        let task = Task { [weak self, catalog] in
            var tracks: [Track] = []
            switch kind {
            case .album(let albumID): tracks = (try? await catalog.allAlbumTracks(id: albumID)) ?? []
            case .playlist(let playlistID): tracks = ((try? await catalog.allPlaylistItems(id: playlistID)) ?? []).compactMap(\.track)
            case .track, .station: break
            }
            // Only the item most recently asked for may fill the store.
            guard let self, !Task.isCancelled, self.inFlight?.id == id else { return }
            self.details = Dictionary(tracks.map { ($0.uri, $0) }, uniquingKeysWith: { first, _ in first })
            self.detailsFor = id
            self.inFlight = nil
        }
        inFlight = (id, task)
        await task.value
    }
}
