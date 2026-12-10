import Foundation
import os

let playbackLog = Logger(subsystem: "app.ripdio", category: "playback")

/// Polling: the coordinator notices track ends, takeovers in the Spotify app and other devices
/// by reading the player state. Spotify caps a development app's Web API requests per day.
///
/// With the AppleScript engine (`stateIsLocal`) the state is read from the Spotify app on this
/// Mac at no request cost: every second while playing, every 5 seconds otherwise, and Spotify's
/// Retry-After never holds those reads back. Other devices are invisible to AppleScript, and
/// RIPdio doesn't ask the Web API about them (owner, 2026-12-08): playback that moved to a
/// phone reads as a pause here; Controls > "Move Spotify to This Mac" brings it back.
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
        .seconds(mode == .local && isPlaying ? Self.localPlayingPoll : Self.localIdlePoll)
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
        syncActivity()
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
        if let until = pollBackoffUntil {
            if now() < until { return }
            pollBackoffUntil = nil
        }
        if retryPending {
            await retryRateLimitedPlay()
            return
        }
        let generation = playGeneration
        let volumeAsked = volumeGeneration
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
        // Only this Mac's volume: the slider sets this Mac's, never another device's.
        if local { noteVolume(state, asked: volumeAsked) }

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
        lastSeenURI = nil
        if adCutShort() { return }
        if await endAdBreak(showing: nil) { return }
        if awaitingSentURI, !sentSeen, sentURI != nil, !suspended, !stopped,
           now().timeIntervalSince(graceStart) >= Self.graceSeconds {
            // Still nothing playing well after the play: it never landed.
            landingDidFail()
            return
        }
        if mode == .local, isPlaying, !suspended, !stopped, !awaitingSentURI, sentURI != nil, atTrackEnd {
            playbackLog.notice("no state at end -> advance")
            await advanceAndPlay()
            return
        }
        isPlaying = false
        // Spotify stopped or quit before the song's end: the time from now on isn't the song
        // playing, so a later read can't count it as ended (second review I-4).
        lastReadPlaying = false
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
        lastSeenURI = uri
        if let uri, uri == sentURI { sentSeen = true }
        // A play that "never landed" landed late after all: carry on as normal.
        if landingFailed, let uri, uri == sentURI {
            landingFailed = false
            stopped = false
            if lastError == UserFacingError(PlaybackEngineError.spotifyNotReady) { lastError = nil }
        }
        // An ad (a free account) is never a song end or a takeover: wait it out, send nothing.
        if PlaybackEngineError.isAd(uri), sentURI != nil, !suspended, !stopped {
            if !inAdBreak { playbackLog.notice("ad playing; waiting for it to end") }
            inAdBreak = true
            awaitingSentURI = false
            // Only a believable ad length is used: Spotify's duration unit isn't settled for an
            // ad (no catalog length to compare), so 30 s can read as 30 ms or 8 hours. Otherwise a
            // stop during the ad counts as its end, as before.
            if let ad = state.item, Self.plausibleAdMs.contains(ad.durationMs) {
                adEndsAt = now().addingTimeInterval(Double(max(0, ad.durationMs - (state.progressMs ?? 0))) / 1_000)
            } else {
                adEndsAt = nil
            }
            reflect(state)
            return
        }
        if await endAdBreak(showing: state) { return }
        // Within the grace window after a play, ignore every state that isn't the track we sent.
        if awaitingSentURI {
            if uri == sentURI {
                awaitingSentURI = false
            } else if !inGrace {
                awaitingSentURI = false
                // Spotify never moved off the song it had: not the song's fault, and not a takeover.
                // With no read before the play (Spotify was closed and just launched), a paused
                // song is the one it restored, not the user's pick (second review M-1).
                let didntMove = uri == prePlayURI || (prePlayURI == nil && !state.isPlaying)
                if !sentSeen, didntMove, sentURI != nil, !suspended, !stopped {
                    landingDidFail()
                    reflect(state)
                    return
                }
            } else {
                return
            }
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
            if atEnd {
                await advanceAndPlay()
            } else {
                suspendedAtMs = lastProgress
                suspended = true
            }
            return
        }
        if atEnd && restarted(progress) {
            // Paused at 0 (a single-song play ending), or the same song starting over (Spotify's
            // own repeat, on despite RIPdio turning it off): the song ended.
            playbackLog.notice("back at the start at end (playing=\(state.isPlaying)) -> advance")
            await advanceAndPlay()
            return
        }
        reflect(state)
    }

    /// Ad lengths RIPdio believes (5 s to 2 min).
    nonisolated static let plausibleAdMs = 5_000...120_000

    /// Spotify stopped (or quit) well before the ad's end (second review M-2): not the ad ending,
    /// so nothing is replayed, which would launch Spotify again. The queue's song waits for Play,
    /// from its top when the ad came before it; the queue moves on when it came after the song.
    func adCutShort() -> Bool {
        guard inAdBreak, let ends = adEndsAt,
              now() < ends.addingTimeInterval(-Double(Self.trackEndMarginMs) / 1_000) else { return false }
        playbackLog.notice("Spotify stopped during an ad; the queue waits for Play")
        inAdBreak = false
        adEndsAt = nil
        isPlaying = false
        if sentSeen, queue.advance(using: &rng) != nil { scheduleSave() }
        stopped = true
        failedPlayStartMs = 0
        progressMs = 0
        return true
    }

    /// The ad is over (`state` isn't one; nil: Spotify stopped). True when handled here: the
    /// sent song plays again if the ad swallowed it, else the queue moves on (the ad came at the
    /// end of the song). False when there was no ad, or the sent song is playing now.
    func endAdBreak(showing state: PlaybackState?) async -> Bool {
        guard inAdBreak else { return false }
        inAdBreak = false
        adEndsAt = nil
        guard let sent = sentURI, !suspended, !stopped, state?.item?.uri != sent else { return false }
        if let state { reflect(state) }
        if sentSeen {
            playbackLog.notice("ad over -> advance")
            await advanceAndPlay()
        } else {
            playbackLog.notice("ad over -> play \(sent, privacy: .public)")
            await playCurrent()
        }
        return true
    }

    /// Our track has reached its end by now (within `trackEndMarginMs`): the last read position,
    /// plus the time since that read while it was playing. A late read (App Nap, a slow script, a
    /// busy Mac) still sees the end; a song paused near its end doesn't count on.
    var atTrackEnd: Bool {
        guard lastDuration > 0 else { return false }
        let since = min(max(0, now().timeIntervalSince(lastReadAt)), Self.longestLateRead)
        let elapsed = lastReadPlaying ? since * 1_000 : 0
        return Double(lastProgress) + elapsed >= Double(lastDuration - Self.trackEndMarginMs)
    }
    static let trackEndMarginMs = 3_000
    /// A read later than this isn't counted as the song playing on: polls are a second apart
    /// while RIPdio drives playback, so a gap this long means Spotify was gone or the Mac slept.
    static let longestLateRead: TimeInterval = 60

    /// The sent song's position went back to (about) its start since the last read: no later
    /// than that read plus the margin, and before where it was then. A scrub back near the end
    /// lands far later than that.
    func restarted(_ progress: Int) -> Bool {
        let sinceRead = max(0, now().timeIntervalSince(lastReadAt)) * 1_000
        return progress < lastProgress && Double(progress) <= sinceRead + Double(Self.trackEndMarginMs)
    }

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
                lastReadAt = now()
                lastReadPlaying = state.isPlaying
            }
        }
    }
}

// MARK: - Local polling (AppleScript engine)

extension PlaybackCoordinator {
    /// One local read and the reaction to it. A rate-limited play's retry waits out
    /// Retry-After; the local read never does.
    func pollLocal() async {
        if retryPending {
            if pollBackoffUntil.map({ now() >= $0 }) ?? true {
                pollBackoffUntil = nil
                await retryRateLimitedPlay()
            }
            return
        }
        transferring = false   // a local read is this Mac by definition
        if case .remote = mode { mode = .local }

        let generation = playGeneration
        let volumeAsked = volumeGeneration
        let state: PlaybackState?
        do {
            state = try await engine.state()
            if pollErrorActive { lastError = nil; pollErrorActive = false }
        } catch {
            lastError = UserFacingError(error)
            pollErrorActive = true
            return
        }
        noteVolume(state, asked: volumeAsked)
        guard generation == playGeneration else { return }

        let inGrace = now().timeIntervalSince(graceStart) < Self.graceSeconds
        if let state {
            await handlePlayerState(state, inGrace: inGrace, adoptRelinks: true)
        } else {
            await handleNoState()
        }
    }

    /// Takes the volume a read of this Mac carries, unless the person set one here since the read
    /// was sent or within `userVolumeHold`: Spotify may not have applied theirs yet.
    func noteVolume(_ state: PlaybackState?, asked: Int) {
        guard let volume = state?.device?.volumePercent, asked == volumeGeneration,
              now().timeIntervalSince(userVolumeAt) >= Self.userVolumeHold,
              volume != volumePercent else { return }
        volumePercent = volume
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
