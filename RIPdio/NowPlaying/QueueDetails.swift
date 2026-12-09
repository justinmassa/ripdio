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
    /// Items whose failed load was already retried: a load that fails is tried once more after
    /// `retryDelay`, never again (F17).
    @ObservationIgnored private var retried: Set<UUID> = []
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private let retryDelay: Duration

    init(catalog: any CatalogAPI, retryDelay: Duration = .seconds(30)) {
        self.catalog = catalog
        self.retryDelay = retryDelay
    }

    /// The details for `uri` if they were loaded for `item`; nil otherwise (never a made-up song).
    func track(for uri: String, in item: QueueItem) -> Track? {
        detailsFor == item.id ? details[uri] : nil
    }

    /// True once `item`'s load has finished, found songs or not (a failed load counts).
    func isSettled(for item: QueueItem) -> Bool {
        detailsFor == item.id
    }

    /// True once `item`'s songs are known.
    func hasSongs(for item: QueueItem) -> Bool {
        detailsFor == item.id && !details.isEmpty
    }

    /// Fetches song names and lengths for an album or playlist. Single songs and stations get
    /// none: only what Spotify reports as playing is known for them. A load that fails (an error,
    /// not an empty answer) is tried once more after `retryDelay` while the item is still the one
    /// asked for; after that the item keeps no details until it changes. Nil clears the store.
    func load(for item: QueueItem?) async {
        guard let item else {
            inFlight?.task.cancel()
            inFlight = nil
            retryTask?.cancel()
            retryTask = nil
            details = [:]
            detailsFor = nil
            return
        }
        guard detailsFor != item.id else { return }
        if let inFlight, inFlight.id == item.id {
            await inFlight.task.value
            return
        }
        // A newer item: the older fetch's result (and its retry) would be thrown away anyway.
        inFlight?.task.cancel()
        retryTask?.cancel()
        retryTask = nil
        let id = item.id
        let kind = item.kind
        let task = Task { [weak self, catalog] in
            var tracks: [Track] = []
            var failed = false
            do {
                switch kind {
                case .album(let albumID): tracks = try await catalog.allAlbumTracks(id: albumID)
                case .playlist(let playlistID): tracks = try await catalog.allPlaylistItems(id: playlistID).compactMap(\.track)
                case .track, .station: break
                }
            } catch {
                failed = true
            }
            // Only the item most recently asked for may fill the store.
            guard let self, !Task.isCancelled, self.inFlight?.id == id else { return }
            self.details = Dictionary(tracks.map { ($0.uri, $0) }, uniquingKeysWith: { first, _ in first })
            self.detailsFor = id
            self.inFlight = nil
            if failed { self.scheduleRetry(item) }
        }
        inFlight = (id, task)
        await task.value
    }

    /// Once per item: wait, then load again if the item is still the one shown without songs.
    private func scheduleRetry(_ item: QueueItem) {
        guard retried.insert(item.id).inserted else { return }
        let delay = retryDelay
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, self.detailsFor == item.id, self.details.isEmpty,
                  self.inFlight == nil else { return }
            self.detailsFor = nil
            await self.load(for: item)
        }
    }
}
