import Foundation
import os

let playbackLog = Logger(subsystem: "app.ripdio", category: "playback")

/// Polling: the coordinator notices track ends, takeovers in the Spotify app and other devices
/// by reading the player state. Spotify caps a development app's Web API requests per day.
///
/// With the AppleScript engine (`stateIsLocal`) the state is read from the Spotify app on this
/// Mac at no request cost: every second while playing, every 5 seconds otherwise, and Spotify's
/// Retry-After never holds those reads back. Other devices are invisible to AppleScript, so
/// `GET /me/player` is probed only as `RemoteProbePolicy` allows: at launch, on activation while
/// nothing plays here, once 3 s after an unexpected local stop, and every 60 s while another
/// device plays and RIPdio is the active app.
///
/// With the Connect engine (the user said no to controlling Spotify) every read is a request,
/// so it asks as rarely as it can: once a second only while a play is landing, else just before
/// the playing song should end (and at least every 15 seconds), every 15 seconds while another
/// device plays, and every 30 seconds when nothing plays. After a 429, not until Retry-After.
///
/// Between polls the UI counts the position on from `progressStamp`. Polling stops when the
/// sign-in is gone; the next sign-in starts it again.
extension PlaybackCoordinator {
    static let maxPlayingPoll = 15
    static let idlePoll = 30
    static let localPlayingPoll = 1      // seconds
    static let localIdlePoll = 5

    var pollInterval: Duration {
        if engineIsLocal == true { return localPollInterval }
        if let until = pollBackoffUntil {
            let left = until.timeIntervalSince(now())
            if left > 0 { return .seconds(Int(left.rounded(.up))) }
        }
        if now().timeIntervalSince(graceStart) < Self.graceSeconds + 1 { return .seconds(1) }
        if case .remote = mode { return .seconds(Self.maxPlayingPoll) }
        guard isPlaying else { return .seconds(Self.idlePoll) }
        guard lastDuration > 0 else { return .seconds(5) }
        // Land a poll inside the last two seconds, where `atTrackEnd` sees it.
        let untilEnd = (Double(lastDuration - lastProgress) - 1_500) / 1_000
        return .seconds(min(max(Int(untilEnd.rounded(.down)), 1), Self.maxPlayingPoll))
    }

    private var localPollInterval: Duration {
        var seconds = Double(mode == .local && isPlaying ? Self.localPlayingPoll : Self.localIdlePoll)
        // Wake for the probe after an unexpected stop (held back past a Retry-After).
        if let due = pendingStopProbe {
            let at = max(due, pollBackoffUntil ?? due)
            seconds = min(seconds, max(1, at.timeIntervalSince(now()).rounded(.up)))
        }
        return .seconds(Int(seconds))
    }

    /// RIPdio became (or stopped being) the active app. Remote polling runs only while active;
    /// activation probes for another device as `RemoteProbePolicy` allows.
    public func setAppActive(_ active: Bool) {
        appActive = active
        guard active, pollTask != nil else { return }
        enqueue { c in
            guard await c.engine.stateIsLocal() else { return }
            let webAllowed = c.pollBackoffUntil.map { c.now() >= $0 } ?? true
            guard webAllowed, c.probePolicy.shouldProbe(.appActivated, now: c.now(), mode: c.mode,
                                                        localPlaying: c.mode == .local && c.isPlaying,
                                                        appActive: true) else { return }
            await c.probeRemote()
        }
    }

    /// The position to show now: the last known one, counted on while playing.
    public func displayProgressMs(at date: Date) -> Int {
        guard isPlaying else { return progressMs }
        let elapsed = Int(max(0, date.timeIntervalSince(progressStamp)) * 1_000)
        let duration = nowPlaying?.durationMs ?? Int.max
        return min(progressMs + elapsed, duration)
    }

    /// A play was just sent: poll now and every second while it lands, instead of finishing a
    /// long sleep first.
    func kickPoll() {
        guard pollTask != nil else { return }
        pollTask?.cancel()
        pollTask = nil
        start()
    }

    public func start() {
        guard pollTask == nil else { return }
        // The launch probe: once per sign-in, not on every `kickPoll` restart.
        if !launchProbeArmed { launchProbeArmed = true; launchProbePending = true }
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
        let localEngine = await engine.stateIsLocal()
        engineIsLocal = localEngine
        if localEngine {
            await pollLocal()
            return
        }
        launchProbePending = false
        pendingStopProbe = nil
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
            await handleNoState()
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
            mirrorRemote(state, device: device)
            return
        }
        await handlePlayerState(state, inGrace: inGrace, adoptRelinks: false)
    }

    /// Nothing playing on this Mac. Spotify can answer 204 (no player) right after a single-track
    /// play ends, and a stopped Spotify app reads as nothing. Only while playing: a song the user
    /// paused near its end must not start the next one later.
    func handleNoState() async {
        if mode == .local, isPlaying, !suspended, !stopped, !awaitingSentURI, sentURI != nil, atTrackEnd {
            playbackLog.notice("no state at end -> advance")
            await advanceAndPlay()
            return
        }
        isPlaying = false
    }

    /// A state from this Mac: track ends, takeovers in the Spotify app, and the now-playing view.
    /// `adoptRelinks`: a song matching the sent one by name and artist under another URI is the
    /// sent song (Spotify played a region-relinked copy; the AppleScript engine accepted it).
    func handlePlayerState(_ state: PlaybackState, inGrace: Bool, adoptRelinks: Bool) async {
        mode = .local
        if adoptRelinks, !sentSeen, let item = state.item, let sent = sentURI, item.uri != sent,
           let expected = sentExpected, expected.matches(item) {
            sentURI = item.uri
        }
        let uri = state.item?.uri
        if let uri, uri == sentURI { sentSeen = true }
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
            playbackLog.notice("different track \(uri, privacy: .public) (sent \(self.sentURI ?? "-", privacy: .public)) atEnd=\(atEnd) playing=\(state.isPlaying) progress=\(progress)")
            // A different track appeared. Natural end (Spotify Autoplay, or its own next) if our
            // track was at its end on the last poll; otherwise the user took over in Spotify.
            reflect(state)
            if atEnd { await advanceAndPlay() } else { suspended = true }
            return
        }
        if !state.isPlaying && progress == 0 && atEnd {
            playbackLog.notice("stopped at end -> advance")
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
            let shown = shownTrack(item)
            if nowPlaying != shown { nowPlaying = shown }
            if item.uri == sentURI, !stopped {
                lastProgress = progressMs
                lastDuration = item.durationMs
            }
        }
    }
}

// MARK: - Local polling (AppleScript engine)

extension PlaybackCoordinator {
    /// One local read and the reaction to it. Web API calls (probes, a rate-limited play's retry)
    /// wait out Retry-After; the local read never does.
    func pollLocal() async {
        let webAllowed: Bool
        if let until = pollBackoffUntil, now() < until {
            webAllowed = false
        } else {
            pollBackoffUntil = nil
            webAllowed = true
        }
        if retryPending {
            if webAllowed { await retryRateLimitedPlay() }
            return
        }
        transferring = false   // a local read is this Mac by definition
        if launchProbePending, webAllowed {
            await probeRemote()
            if case .remote = mode { return }
        }
        if case .remote = mode {
            if webAllowed, probePolicy.shouldProbe(.remoteTick, now: now(), mode: mode,
                                                   localPlaying: false, appActive: appActive) {
                await probeRemote()
            }
            if case .remote = mode { return }
        }

        let generation = playGeneration
        let state: PlaybackState?
        do {
            state = try await engine.state()
            if pollErrorActive { lastError = nil; pollErrorActive = false }
        } catch {
            lastError = UserFacingError(error)
            pollErrorActive = true
            return
        }
        guard generation == playGeneration else { return }

        if let due = pendingStopProbe, now() >= due {
            if state?.isPlaying == true {
                pendingStopProbe = nil   // playing here again: nothing moved
            } else if webAllowed {
                pendingStopProbe = nil
                await probeRemote()
                if case .remote = mode { return }
            }
        }

        // For spotting an unexpected stop: what the previous read showed.
        let wasPlaying = isPlaying
        let previousAtEnd = (sentURI != nil && atTrackEnd)
            || (nowPlaying.map { $0.durationMs > 0 && progressMs >= $0.durationMs - 2_000 } ?? false)
        let playsBefore = playGeneration

        let inGrace = now().timeIntervalSince(graceStart) < Self.graceSeconds
        if let state {
            await handlePlayerState(state, inGrace: inGrace, adoptRelinks: true)
        } else {
            await handleNoState()
        }

        // Paused or stopped mid-song without RIPdio asking (its own pause has already cleared
        // `isPlaying`), and not a track end: usually playback moved to another device. Probe
        // once, a few seconds on, when Spotify's Web API has caught up.
        let midSong = state?.item.map { (state?.progressMs ?? 0) < $0.durationMs - 2_000 } ?? true
        if playsBefore == playGeneration, wasPlaying, state?.isPlaying != true, !previousAtEnd, midSong,
           probePolicy.shouldProbe(.unexpectedLocalStop, now: now(), mode: mode, localPlaying: false, appActive: appActive) {
            playbackLog.notice("unexpected stop; probing in 3 s. state=\(String(describing: state?.isPlaying), privacy: .public) uri=\(state?.item?.uri ?? "-", privacy: .public) progress=\(state?.progressMs ?? -1)")
            pendingStopProbe = now().addingTimeInterval(RemoteProbePolicy.unexpectedStopDelay)
        }
    }

    /// Asks Spotify's Web API what plays anywhere. Another device playing switches to remote mode
    /// (and, once remote, mirrors it); this Mac or nothing returns to local mode. A failed probe
    /// changes nothing but a Retry-After.
    func probeRemote() async {
        probePolicy.lastProbe = now()
        launchProbePending = false
        let generation = playGeneration
        let state: PlaybackState?
        do {
            state = try await engine.remoteState()
        } catch {
            if case SpotifyError.rateLimited(let retryAfter, _) = error {
                pollBackoffUntil = now().addingTimeInterval(min(Double(max(retryAfter, 1)), Self.maxPollBackoff))
            }
            return
        }
        guard generation == playGeneration else { return }
        playbackLog.notice("probe: device=\(state?.device?.name ?? "-", privacy: .public) id=\(state?.device?.id ?? "-", privacy: .public) playing=\(state?.isPlaying ?? false) uri=\(state?.item?.uri ?? "-", privacy: .public)")
        if let state, let device = state.device, !(await engine.isLocalDevice(device)) {
            let remote: Bool = if case .remote = mode { true } else { false }
            if remote || state.isPlaying {
                pendingStopProbe = nil
                mirrorRemote(state, device: device)
            }
            return
        }
        if case .remote = mode {
            mode = .local
            isPlaying = false
        }
    }

    /// Another device is in charge: mirror it and never send play commands.
    func mirrorRemote(_ state: PlaybackState, device: Device) {
        playbackLog.notice("mirror remote \(device.name, privacy: .public) playing=\(state.isPlaying)")
        mode = .remote(deviceName: device.name)
        isPlaying = state.isPlaying
        progressMs = state.progressMs ?? progressMs
        remoteProgress = progressMs
        if let item = state.item { nowPlaying = item }
    }

    /// What now playing shows for a state's song: the full song RIPdio knows (with its album ID)
    /// in place of the Spotify app's partial one. A relinked song shows the queue's song. A known
    /// song without an album ID (album-track listings carry no album) doesn't replace the app's.
    func shownTrack(_ item: Track) -> Track {
        guard trackLookup != nil, item.album?.id.isEmpty ?? true else { return item }
        let withAlbum: (Track?) -> Track? = { t in (t?.album?.id.isEmpty ?? true) ? nil : t }
        if item.uri == sentURI, let queued = sentQueueURI, let known = withAlbum(lookup(queued)) { return known }
        return withAlbum(lookup(item.uri)) ?? item
    }
}
