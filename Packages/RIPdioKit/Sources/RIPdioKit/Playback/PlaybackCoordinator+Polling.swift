import Foundation

/// Polling: the coordinator notices track ends, takeovers in the Spotify app and other devices
/// by asking Spotify for the player state (every second while playing, every five otherwise,
/// and after a 429 not until Spotify's Retry-After has passed). Polling stops when the sign-in is
/// gone; the next sign-in starts it again.
extension PlaybackCoordinator {
    var pollInterval: Duration {
        if let until = pollBackoffUntil {
            let left = until.timeIntervalSince(now())
            if left > 0 { return .seconds(Int(left.rounded(.up))) }
        }
        return isPlaying ? .seconds(1) : .seconds(5)
    }

    public func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.tick()
                let interval = self.pollInterval
                await self.sleep(interval)
            }
        }
    }

    public func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// One poll plus the reaction to it. Runs in the same serial chain as user actions.
    func tick() async {
        let task = enqueue { await $0.pollOnce() }
        await task.value
    }

    func pollOnce() async {
        if let until = pollBackoffUntil {
            if now() < until { return }
            pollBackoffUntil = nil
        }
        if retryPending {
            await retryRateLimitedPlay()
            return
        }
        let generation = playGeneration
        let state: PlaybackState?
        do {
            state = try await engine.state()
            if pollErrorActive { lastError = nil; pollErrorActive = false }
        } catch {
            lastError = UserFacingError(error)
            pollErrorActive = true
            if case SpotifyError.rateLimited(let retryAfter, _) = error {
                pollBackoffUntil = now().addingTimeInterval(min(Double(max(retryAfter, 1)), Self.maxPollBackoff))
            } else if UserFacingError.isSignInRequired(error) {
                // Signed out or revoked: asking again every few seconds can't help. The queue is kept.
                stop()
            }
            return
        }
        guard generation == playGeneration else { return }   // fetched before the latest play
        guard let state else {
            // Spotify can answer 204 (no player) right after a single-track play ends. Only while
            // playing: a song the user paused near its end must not start the next one later.
            if mode == .local, isPlaying, !suspended, !stopped, !awaitingSentURI, sentURI != nil, atTrackEnd {
                await advanceAndPlay()
                return
            }
            isPlaying = false
            return
        }

        let inGrace = now().timeIntervalSince(graceStart) < Self.graceSeconds
        let local = await isLocal(state.device)

        // Right after "play here", Spotify may still report the old device.
        if transferring {
            if local || !inGrace { transferring = false } else { return }
        }
        // Another device is in charge: mirror it and never send play commands.
        if !local, let device = state.device {
            mode = .remote(deviceName: device.name)
            isPlaying = state.isPlaying
            progressMs = state.progressMs ?? progressMs
            remoteProgress = progressMs
            if let item = state.item { nowPlaying = item }
            return
        }
        mode = .local

        let uri = state.item?.uri
        // Within the grace window after a play, ignore every state that isn't the track we sent.
        if awaitingSentURI {
            if uri == sentURI || !inGrace { awaitingSentURI = false } else { return }
        }
        if suspended || sentURI == nil || stopped {
            reflect(state)
            return
        }

        let progress = state.progressMs ?? 0
        let atEnd = atTrackEnd
        if let uri, uri != sentURI {
            // A different track appeared. Natural end (Spotify Autoplay, or its own next) if our
            // track was at its end on the last poll; otherwise the user took over in Spotify.
            reflect(state)
            if atEnd { await advanceAndPlay() } else { suspended = true }
            return
        }
        if !state.isPlaying && progress == 0 && atEnd {
            await advanceAndPlay()
            return
        }
        reflect(state)
    }

    /// Our track was within two seconds of its end on the last poll.
    var atTrackEnd: Bool { lastDuration > 0 && lastProgress >= lastDuration - 2_000 }

    /// The Mac is the device the engine prepared (by ID: Spotify's name for it can differ from
    /// the computer's name, and two Macs can share a name). Before the first prepare, or when
    /// Spotify sends no ID, fall back to the name.
    func isLocal(_ device: Device?) async -> Bool {
        guard let device else { return true }
        if let prepared = await engine.preparedDeviceID(), let id = device.id { return id == prepared }
        return device.name == localDeviceName
    }

    func retryRateLimitedPlay() async {
        retryPending = false
        await playCurrent(startMs: retryStartMs)
    }

    func reflect(_ state: PlaybackState) {
        isPlaying = state.isPlaying
        progressMs = state.progressMs ?? 0
        if let item = state.item {
            nowPlaying = item
            if item.uri == sentURI, !stopped {
                lastProgress = progressMs
                lastDuration = item.durationMs
            }
        }
    }
}
