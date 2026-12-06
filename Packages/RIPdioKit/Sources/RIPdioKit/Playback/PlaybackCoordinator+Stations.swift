import Foundation

/// Stations: topping up a station item before it runs out, and the recent-stations list.
extension PlaybackCoordinator {
    /// Starts a refill for the current or queued station that is down to its last few tracks.
    /// The fetch runs on its own task, so playback never waits for it; only the append joins the
    /// serial action chain. Called after every change to the queue or the playing track.
    func refillStationsIfNeeded() {
        guard let refiller = stationRefiller else { return }
        for item in [queue.current].compactMap({ $0 }) + queue.upNext {
            guard case .station(let seed) = item.kind, refillTasks[item.id] == nil,
                  let remaining = queue.remainingTracks(inItem: item.id),
                  remaining <= Self.stationRefillThreshold else { continue }
            let id = item.id
            let exclude = Set(item.trackURIs)
            refillTasks[id] = Task { [weak self] in
                // Spawned from the chain: background work keeps SpotifyAPI's one Retry-After wait.
                let uris = await SpotifyAPI.$failFastOnRateLimit.withValue(false) {
                    (try? await refiller(seed, exclude)) ?? []
                }
                guard let self else { return }
                let append = self.enqueue { c in
                    c.refillTasks[id] = nil
                    guard !uris.isEmpty else { return }
                    c.queue.appendTracks(uris, toItem: id, using: &c.rng)
                    c.scheduleSave()
                }
                await append.value
            }
        }
    }

    /// The artist of the last song played, for AutoPlay's seed.
    public var lastPlayedArtist: String? {
        if let name = nowPlaying?.artists.first?.name { return name }
        switch queue.history.first?.kind {
        case .album, .playlist, .track: return nil
        case .station(let seed): return seed.kind.seedArtist
        case nil: return nil
        }
    }

    /// Stations started lately, most recent first, one per seed (an AutoPlay run counts as its
    /// artist's station). From the play log, which keeps the last 500 starts.
    public func recentStations(limit: Int) -> [StationSeed] {
        var seen = Set<StationKind>()
        var out: [StationSeed] = []
        for played in playLog.recentPlayed(limit: Self.playLogScan) {
            guard case .station(var seed) = played.item.kind else { continue }
            if case .autoPlay(let name) = seed.kind { seed.kind = .artist(name: name) }
            guard seen.insert(seed.kind).inserted else { continue }
            out.append(seed)
            if out.count == limit { break }
        }
        return out
    }
    static let playLogScan = 500
}
