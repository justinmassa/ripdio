import Foundation
import Observation

public enum PlaybackMode: Sendable, Equatable {
    case local
    case remote(deviceName: String)
}

public enum PlayGesture: Sendable, Equatable {
    case plain      // playNow
    case command    // playNowThenResume
    case shift      // addToTop
    case later      // playLater
}

/// Owns RIPdio's queue and drives Spotify one track at a time, noticing track ends by polling.
@MainActor @Observable
public final class PlaybackCoordinator {
    public internal(set) var queue: QueueModel
    public internal(set) var nowPlaying: Track?
    public internal(set) var progressMs: Int = 0 {
        didSet { progressStamp = now() }
    }
    /// When `progressMs` was last set; polls are seconds apart, so the UI counts on from here.
    @ObservationIgnored public private(set) var progressStamp = Date()
    public internal(set) var isPlaying = false
    public internal(set) var mode: PlaybackMode = .local
    public internal(set) var lastError: UserFacingError?
    /// Spotify's volume on this Mac, 0...100, as last read (nil until a read carries one). A
    /// change made in the Spotify app shows here on the next poll; `setVolume` sets it at once.
    public internal(set) var volumePercent: Int?
    /// When the person last set the volume here: reads for `userVolumeHold` after it are ignored,
    /// so a read sent before Spotify applied the change can't move the slider back.
    @ObservationIgnored var userVolumeAt = Date.distantPast
    /// Bumped by `setVolume`; a read started before the latest change is ignored too.
    @ObservationIgnored var volumeGeneration = 0
    @ObservationIgnored var volumeTask: Task<Void, Never>?
    static let userVolumeHold: TimeInterval = 1
    @ObservationIgnored public var autoPlayProvider: (@Sendable () async -> QueueItem?)?
    /// Fetches more tracks for a station item (its seed, and every URI the item already has).
    @ObservationIgnored public var stationRefiller: (@Sendable (StationSeed, Set<String>) async throws -> [String])?

    static let maxConsecutiveSkips = 5
    /// A station is topped up when this many of its tracks (or fewer) are left to play.
    static let stationRefillThreshold = 3

    @ObservationIgnored let engine: any PlaybackEngine
    @ObservationIgnored let queueStore: QueueStore
    @ObservationIgnored let playLog: PlayLog
    @ObservationIgnored let settings: Settings
    @ObservationIgnored let localDeviceName: String
    @ObservationIgnored let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored let now: @Sendable () -> Date
    @ObservationIgnored var rng: any RandomNumberGenerator
    @ObservationIgnored let activity: any PlaybackActivity
    /// Whether `activity` is held now (`syncActivity`).
    @ObservationIgnored var activityHeld = false

    /// URI RIPdio last asked Spotify to play. Nil until RIPdio plays something.
    @ObservationIgnored var sentURI: String?
    /// The user picked something else in the Spotify app; leave the queue alone until they act
    /// here. Observed: the main window shows a strip while it is set (`isFollowingSpotify`).
    var suspended = false
    /// Where the queue's song was when the user took over in Spotify: "Back to my queue" plays it
    /// again from there.
    @ObservationIgnored var suspendedAtMs = 0
    /// A whole Spotify playlist is playing, Spotify choosing the songs (`playContext`); the
    /// transport goes to Spotify and RIPdio's own queue waits.
    public internal(set) var contextURI: String?
    @ObservationIgnored var lastProgress = 0
    @ObservationIgnored var lastDuration = 0
    /// When `lastProgress` was read, and whether the song was playing then (`atTrackEnd`).
    @ObservationIgnored var lastReadAt = Date.distantPast
    @ObservationIgnored var lastReadPlaying = false
    @ObservationIgnored var remoteProgress = 0
    @ObservationIgnored var pollErrorActive = false
    /// Bumped on every engine.play; a state fetched before the latest play is dropped.
    @ObservationIgnored var playGeneration = 0
    /// After a play, Spotify's API may keep reporting whatever it showed before (our last track,
    /// an Autoplay track, anything) until it shows the new one. Ignore all of it during the grace window.
    @ObservationIgnored var awaitingSentURI = false
    @ObservationIgnored var graceStart = Date.distantPast
    @ObservationIgnored var transferring = false
    /// A failed play: no track-end trigger until the user (or a successful play) restarts things.
    @ObservationIgnored var stopped = false
    @ObservationIgnored var retryPending = false
    @ObservationIgnored var retryCount = 0
    @ObservationIgnored var retryStartMs = 0
    static let graceSeconds: TimeInterval = 5
    static let maxRateLimitRetries = 3
    @ObservationIgnored var loggedItemID: UUID?
    @ObservationIgnored var pollTask: Task<Void, Never>?
    @ObservationIgnored var actionTask: Task<Void, Never>?
    @ObservationIgnored var saveTask: Task<Void, Never>?
    /// Station items being refilled right now, so none is fetched for twice at once.
    @ObservationIgnored var refillTasks: [UUID: Task<Void, Never>] = [:]
    /// The AutoPlay build in progress. It runs outside the action chain; any user action cancels it.
    @ObservationIgnored var autoPlayTask: Task<Void, Never>?
    @ObservationIgnored var autoPlayGeneration = 0
    /// After a rate-limited poll, no poll until this time (Spotify's Retry-After, capped).
    @ObservationIgnored var pollBackoffUntil: Date?
    static let maxPollBackoff: TimeInterval = 60

    /// The full song for a URI when RIPdio already knows it (the library, the current item's
    /// loaded songs): names the song for every play, and fills in now playing (the album ID the
    /// Spotify app's AppleScript can't give). The app sets it; nil in tests that don't need it.
    @ObservationIgnored public var trackLookup: (@MainActor (String) -> Track?)?
    /// The last lookup, so the once-a-second local read doesn't search the library each time.
    @ObservationIgnored var lookupCache: (uri: String, track: Track?)?
    /// What `trackLookup` (or now playing) said the sent song is, for recognising a region-relinked
    /// copy Spotify plays under another URI.
    @ObservationIgnored var sentExpected: ExpectedTrack?
    /// The queue's URI for the song sent; `sentURI` becomes Spotify's own URI after a relink.
    @ObservationIgnored var sentQueueURI: String?
    /// A local read has shown the sent song since the play.
    @ObservationIgnored var sentSeen = false
    /// The song URI the last read showed (nil: nothing playing), and what showed when the
    /// latest play was sent: still that after the grace window means Spotify never moved.
    @ObservationIgnored var lastSeenURI: String?
    @ObservationIgnored var prePlayURI: String?
    /// The latest play never landed ("Spotify isn't ready"); cleared if the song shows up late.
    @ObservationIgnored var landingFailed = false
    /// When the ad playing now should end, from its length and position.
    @ObservationIgnored var adEndsAt: Date?
    /// `engine.play` is on its way (Spotify may still be starting the song).
    @ObservationIgnored var playInFlight = false
    /// Where the latest play was to start: Play after it failed starts there again.
    @ObservationIgnored var failedPlayStartMs = 0
    /// An ad is playing (a free account): nothing is sent until it ends. Then the sent song is
    /// played again if it never showed, else the queue moves on.
    @ObservationIgnored var inAdBreak = false

    /// Whether the engine reads state locally, as of the last poll (nil before the first).
    @ObservationIgnored var engineIsLocal: Bool?

    public init(engine: any PlaybackEngine,
                queueStore: QueueStore = QueueStore(),
                playLog: PlayLog = PlayLog(),
                settings: Settings = Settings(),
                localDeviceName: String,
                sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                now: @escaping @Sendable () -> Date = { Date() },
                rng: any RandomNumberGenerator = SystemRandomNumberGenerator(),
                activity: any PlaybackActivity = ProcessPlaybackActivity()) {
        self.engine = engine
        self.queueStore = queueStore
        self.playLog = playLog
        self.settings = settings
        self.localDeviceName = localDeviceName
        self.sleep = sleep
        self.now = now
        self.rng = rng
        self.activity = activity
        // An unreadable queue or play log is moved aside, never overwritten, and the strip says so.
        let loaded = queueStore.loadRecovering()
        self.queue = loaded.queue
        if let notice = loaded.notice ?? playLog.checkIntegrity() {
            lastError = UserFacingError(message: notice)
        }
    }

    // MARK: - User actions

    /// Sets Spotify's volume on this Mac (0...100). Shown at once; reads for the next
    /// `userVolumeHold` seconds (and any sent before this) can't move it back. Sent straight to
    /// the engine, in order, outside the action chain: it never waits behind a play.
    public func setVolume(_ percent: Int) {
        let percent = min(100, max(0, percent))
        volumePercent = percent
        userVolumeAt = now()
        volumeGeneration += 1
        let engine = self.engine, previous = volumeTask
        volumeTask = Task {
            await previous?.value
            try? await engine.setVolume(percent)
        }
    }

    public func play(_ item: QueueItem, gesture: PlayGesture) {
        let wasEmpty = queue.current == nil
        switch gesture {
        case .plain: queue.playNow(item, using: &rng)
        case .command: queue.playNowThenResume(item, using: &rng)
        case .shift: queue.addToTop(item, using: &rng)
        case .later: queue.playLater(item, using: &rng)
        }
        scheduleSave()
        refillStationsIfNeeded()
        let startsNow = gesture == .plain || gesture == .command || wasEmpty
        guard startsNow else { return }
        userActed()
        runAction { await $0.playCurrent() }
    }

    /// The play button only changes once Spotify agrees. In remote mode it drives the device in
    /// charge. A resume that finds Spotify idle or quit (even after the engine relaunched it)
    /// plays the current track again from where it was.
    public func togglePlay() {
        runAction { c in
            if case .remote = c.mode, c.isPlaying {
                if await c.send({ try await c.engine.sendToActiveDevice(.pause) }) { c.isPlaying = false }
            } else if case .remote = c.mode, c.sentURI != nil || c.nowPlaying != nil {
                if await c.send({ try await c.engine.sendToActiveDevice(.resume) }) { c.isPlaying = true }
            } else if c.isPlaying {
                if await c.send({ try await c.engine.pause() }) { c.isPlaying = false }
            } else if c.contextURI != nil {
                if await c.send({ try await c.engine.resume() }) { c.isPlaying = true; c.kickPoll() }
            } else if c.sentURI != nil, c.stopped {
                // The last play failed (Spotify wasn't ready, or refused it): what Spotify holds
                // isn't the queue's song, so Play sends that song again, never a resume.
                await c.replayAfterFailure()
            } else if c.sentURI != nil {
                await c.resumeOrReplay()
            } else {
                await c.playAfterLaunch()
            }
        }
    }

    /// The first Play with nothing sent this session (a relaunch): when Spotify still holds the
    /// queue's song, it is the song RIPdio sent before quitting, so it resumes where it is; else
    /// the queue's song starts at the spot saved at quit, if it was that song, or from the top.
    private func playAfterLaunch() async {
        guard let current = queue.currentTrackURI else { userActed(); await playCurrent(); return }
        if lastSeenURI == current, contextURI == nil {
            playbackLog.notice("play after launch: Spotify holds \(current, privacy: .public) at \(self.progressMs); resuming")
            sentURI = current
            sentQueueURI = current
            sentSeen = true
            sentExpected = expectedTrack(current)
            stopped = false
            suspended = false
            await resumeOrReplay()
            return
        }
        let saved = settings.resumePoint
        let start = saved?.uri == current ? max(0, saved?.ms ?? 0) : 0
        if start > 0 { playbackLog.notice("play after launch: \(current, privacy: .public) from the spot saved at quit, \(start)") }
        userActed()
        await playCurrent(startMs: start)
    }

    /// Play after a failed play: the queue's song from where that play was to start.
    private func replayAfterFailure() async {
        let start = failedPlayStartMs
        playbackLog.notice("play after a failed play: \(self.queue.currentTrackURI ?? "-", privacy: .public) from \(start)")
        userActed()
        await playCurrent(startMs: start)
    }

    private func resumeOrReplay() async {
        playbackLog.notice("resumeOrReplay at \(self.progressMs)")
        do {
            try await engine.resume()
            isPlaying = true
            if !pollErrorActive { lastError = nil }
        } catch SpotifyError.noActiveDevice, SpotifyError.notFound {
            userActed()
            await playCurrent(startMs: progressMs)
        } catch {
            lastError = UserFacingError(error)
        }
    }

    public func next() {
        if contextURI != nil { return skipInContext(.next) }
        userActed()
        runAction { await $0.advanceAndPlay() }
    }

    public func previous() {
        if contextURI != nil { return skipInContext(.previous) }
        userActed()
        runAction { c in
            c.queue.back()
            c.scheduleSave()
            await c.playCurrent()
        }
    }

    /// Plays track `index` of the current item now (a click in now playing's track list).
    /// Ignored if a different item has become current by the time the action runs.
    public func jump(toTrack index: Int) {
        guard let current = queue.current, current.trackURIs.indices.contains(index) else { return }
        let itemID = current.id
        userActed()
        runAction { c in
            guard c.queue.current?.id == itemID else { return }
            c.queue.jump(toTrack: index)
            c.scheduleSave()
            await c.playCurrent()
        }
    }

    public func seek(ms: Int) {
        runAction { c in
            let ok: Bool
            if case .remote = c.mode {
                ok = await c.send { try await c.engine.sendToActiveDevice(.seek(ms: ms)) }
            } else {
                ok = await c.send { try await c.engine.seek(ms: ms) }
            }
            if ok {
                c.progressMs = ms
                // The new position is the last known one: a scrub to the start near the end
                // isn't the song starting over.
                c.lastProgress = ms
                c.lastReadAt = c.now()
            }
        }
    }

    /// Controls > "Move Spotify to This Mac": Spotify Connect moves whatever plays on a
    /// phone or speaker to this Mac and keeps playing it there (a device lookup and the
    /// transfer, about 2 requests, only on the click). RIPdio doesn't watch other devices on its
    /// own (owner, 2026-12-08: an edge case not worth the daily requests), so this is the way
    /// back when playback went elsewhere. The local poll then shows what plays; RIPdio's queue
    /// waits until Play.
    public func playOnThisMac() {
        userActed()
        runAction { c in
            playbackLog.notice("move playback to this Mac")
            do {
                try await c.engine.transferHere()
            } catch {
                c.lastError = UserFacingError(error)
                return
            }
            c.mode = .local
            c.transferring = true
            c.graceStart = c.now()
            c.kickPoll()
        }
    }

    public func playHereInstead() {
        runAction { await $0.playHereInsteadNow() }
    }

    func playHereInsteadNow() async {
        guard case .remote = mode else { return }
        userActed()
        do {
            try await engine.transferHere()
        } catch {
            lastError = UserFacingError(error)
            return
        }
        mode = .local
        transferring = true
        graceStart = now()
        kickPoll()
        await playCurrent(startMs: remoteProgress)
    }

    /// Plays a whole Spotify playlist that RIPdio can't read the songs of. Spotify picks the
    /// songs; RIPdio mirrors what plays and sends the transport to Spotify until the next play
    /// from RIPdio's own queue.
    public func playContext(uri: String, shuffle: Bool) {
        userActed()
        runAction { c in
            guard await c.send({ try await c.engine.playContext(uri, shuffle: shuffle) }) else { return }
            c.contextURI = uri
            c.mode = .local
            c.suspended = true
            c.sentURI = nil
            c.awaitingSentURI = false
            c.isPlaying = true
            c.progressMs = 0
            c.graceStart = c.now()
            c.kickPoll()
        }
    }

    /// Playing locally through AppleScript, Spotify's own next/previous costs nothing; otherwise
    /// it goes to the active device over the Web API.
    private func skipInContext(_ command: ActiveDeviceCommand) {
        runAction { c in
            let engineLocal = await c.engine.stateIsLocal()
            let local = c.mode == .local && engineLocal
            let ok = await c.send {
                switch (local, command) {
                case (true, .next): try await c.engine.nextTrack()
                case (true, .previous): try await c.engine.previousTrack()
                default: try await c.engine.sendToActiveDevice(command)
                }
            }
            if ok {
                c.graceStart = c.now()
                c.kickPoll()
            }
        }
    }

    /// The user picked something else in the Spotify app (or its keyboard keys, or a crossfade
    /// read as one), so RIPdio mirrors Spotify and its queue waits. Not set for a whole playlist
    /// RIPdio asked Spotify to play. The main window offers "Back to my queue".
    public var isFollowingSpotify: Bool { suspended && contextURI == nil }

    /// "Back to my queue": plays the queue's song Spotify took over from, from where it was, and
    /// RIPdio drives again. The same path as Play and Next (`userActed`, then `playCurrent`).
    public func backToQueue() {
        guard isFollowingSpotify else { return }
        let start = suspendedAtMs
        userActed()
        runAction { await $0.playCurrent(startMs: start) }
    }

    private func runAction(_ body: @escaping @MainActor (PlaybackCoordinator) async -> Void) {
        _ = enqueue(body)
    }

    /// Actions and polls share one serial chain so a poll never interleaves with a play. Nothing
    /// in the chain sleeps through a 429 (`SpotifyAPI.failFastOnRateLimit`): a rate-limited call
    /// fails at once with "Spotify is busy", and polling waits out Retry-After on its own clock.
    @discardableResult
    func enqueue(_ body: @escaping @MainActor (PlaybackCoordinator) async -> Void) -> Task<Void, Never> {
        let previous = actionTask
        let task = Task { [self] in
            await previous?.value
            await SpotifyAPI.$failFastOnRateLimit.withValue(true) {
                await body(self)
            }
            self.syncActivity()
        }
        actionTask = task
        return task
    }

    private func userActed() {
        cancelAutoPlayBuild()
        suspended = false
        lastError = nil
        retryPending = false
        retryCount = 0
    }

    /// Runs one Spotify call; on failure shows the error and returns false.
    @discardableResult
    private func send(_ call: () async throws -> Void) async -> Bool {
        do { try await call(); return true } catch { lastError = UserFacingError(error); return false }
    }

    // MARK: - Queue editing (each schedules a save)

    public func move(fromOffsets: IndexSet, toOffset: Int) {
        queue.move(fromOffsets: fromOffsets, toOffset: toOffset); scheduleSave()
    }
    public func remove(id: UUID) { queue.remove(id: id); scheduleSave() }
    public func moveToTop(id: UUID) { queue.moveToTop(id: id); scheduleSave() }
    public func setShuffle(_ on: Bool) { queue.setShuffle(on, using: &rng); scheduleSave() }
    public func setRepeat(_ mode: QueueRepeatMode) { queue.repeatMode = mode; scheduleSave() }

    /// Sign-out (or a new Client ID): stops polling and forgets the queue, what's playing and the
    /// play log, in memory and on disk, so the next account never sees them.
    public func forgetAccount() {
        stop()
        cancelAutoPlayBuild()
        saveTask?.cancel(); saveTask = nil
        refillTasks.values.forEach { $0.cancel() }
        refillTasks = [:]
        playGeneration += 1
        queue = QueueModel()
        nowPlaying = nil
        progressMs = 0
        isPlaying = false
        mode = .local
        lastError = nil
        sentURI = nil
        suspended = false
        suspendedAtMs = 0
        stopped = false
        awaitingSentURI = false
        transferring = false
        retryPending = false
        retryCount = 0
        pollErrorActive = false
        pollBackoffUntil = nil
        lastProgress = 0
        lastDuration = 0
        loggedItemID = nil
        sentExpected = nil
        sentQueueURI = nil
        sentSeen = false
        lookupCache = nil
        lastSeenURI = nil
        prePlayURI = nil
        landingFailed = false
        inAdBreak = false
        adEndsAt = nil
        queueStore.remove()
        playLog.remove()
        syncActivity()
    }

    /// Saves now, skipping the debounce. Call when the app quits.
    public func flush() {
        saveTask?.cancel()
        saveTask = nil
        try? queueStore.save(queue)
        // Where the queue's song is, for Play after a relaunch; only when Spotify holds RIPdio's song.
        var s = settings
        if let sentQueueURI, sentQueueURI == queue.currentTrackURI, contextURI == nil, !suspended, !stopped {
            // During an ad, or before the song has shown, the position isn't the song's (M-3).
            s.resumePoint = (sentQueueURI, inAdBreak || !sentSeen ? (inAdBreak ? 0 : failedPlayStartMs) : progressMs)
        } else if let sentQueueURI, sentQueueURI == queue.currentTrackURI, isFollowingSpotify {
            // Following the user's own pick: "Back to my queue" would play it from here (M-4).
            s.resumePoint = (sentQueueURI, suspendedAtMs)
        } else if sentQueueURI != nil {
            // Something else plays now. A session that sent nothing keeps the spot it found.
            s.resumePoint = nil
        }
    }

    /// RIPdio started what Spotify plays on this Mac (its queue, not a song the user picked in
    /// Spotify, nor a whole playlist Spotify chose): quitting RIPdio should stop it, since
    /// Spotify runs hidden.
    var shouldPauseOnQuit: Bool {
        if playInFlight {
            // A song RIPdio sent may be starting right now (M-6).
            return !suspended && contextURI == nil && mode == .local
        }
        return isPlaying && sentURI != nil && !suspended && !stopped && contextURI == nil && mode == .local
    }

    /// App quit: pauses Spotify if RIPdio sent what is playing. Blocks the caller at most
    /// `timeout` (a hung Spotify can't hold quit) and never launches Spotify: over AppleScript
    /// a closed Spotify gets nothing; over Connect the pause goes to the active device as is.
    public func pauseForQuit(timeout: TimeInterval = 1) {
        guard shouldPauseOnQuit else { return }
        playbackLog.notice("quit: pausing \(self.sentURI ?? "-", privacy: .public)")
        let engine = self.engine
        // A song still on its way can start after the first pause: pause again a moment later.
        let landing = playInFlight || awaitingSentURI
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let local = await engine.stateIsLocal()
            for attempt in 0..<(landing ? 2 : 1) {
                if attempt > 0 { try? await Task.sleep(for: .milliseconds(Int(timeout * 600))) }
                if local {
                    try? await engine.pause()
                } else {
                    try? await engine.sendToActiveDevice(.pause)
                }
            }
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            playbackLog.notice("quit: Spotify didn't answer the pause in time")
        }
    }

    // MARK: - Driving Spotify

    func advanceAndPlay() async {
        playbackLog.notice("advance: from \(self.sentURI ?? "-", privacy: .public) lastProgress=\(self.lastProgress) lastDuration=\(self.lastDuration)")
        let uri = queue.advance(using: &rng)
        scheduleSave()
        refillStationsIfNeeded()
        guard uri != nil else {
            isPlaying = false
            sentURI = nil
            startAutoPlayBuild()
            return
        }
        await playCurrent()
    }

    /// The queue ran out: build an AutoPlay item on its own task so every other action stays
    /// responsive. It plays only if, when the build lands, the queue is still empty and the user
    /// hasn't acted since (any user action cancels it).
    private func startAutoPlayBuild() {
        cancelAutoPlayBuild()
        guard settings.autoPlay, let provider = autoPlayProvider else { return }
        let generation = autoPlayGeneration
        autoPlayTask = Task { [weak self] in
            // Spawned from the chain: background work keeps SpotifyAPI's one Retry-After wait.
            let item = await SpotifyAPI.$failFastOnRateLimit.withValue(false) { await provider() }
            guard let self, !Task.isCancelled, let item, !item.trackURIs.isEmpty else { return }
            let play = self.enqueue { c in
                guard c.autoPlayGeneration == generation, c.queue.current == nil, c.queue.upNext.isEmpty else { return }
                c.queue.playNow(item, using: &c.rng)
                c.scheduleSave()
                c.refillStationsIfNeeded()
                await c.playCurrent()
            }
            await play.value
        }
    }

    private func cancelAutoPlayBuild() {
        autoPlayGeneration += 1
        autoPlayTask?.cancel()
        autoPlayTask = nil
    }

    /// URIs AutoPlay must not repeat: the item that just ended.
    public var autoPlayExclusions: Set<String> {
        Set(queue.history.first?.trackURIs ?? [])
    }

    /// The song's name, artist and catalog length when RIPdio knows them (`trackLookup`, else the
    /// song already showing), so the engine can accept a region-relinked copy and settle
    /// Spotify's duration unit.
    func expectedTrack(_ uri: String) -> ExpectedTrack? {
        let known = lookup(uri) ?? nowPlaying.flatMap { $0.uri == uri ? $0 : nil }
        guard let t = known, let artist = t.artists.first?.name else { return nil }
        return ExpectedTrack(name: t.name, artist: artist, durationMs: t.durationMs > 0 ? t.durationMs : nil)
    }

    func lookup(_ uri: String) -> Track? {
        guard let trackLookup else { return nil }
        if let lookupCache, lookupCache.uri == uri, let hit = lookupCache.track { return hit }
        // A miss isn't kept: the library may finish loading later.
        let track = trackLookup(uri)
        lookupCache = (uri, track)
        return track
    }

    /// Plays the queue's current track, skipping unplayable ones (bounded).
    func playCurrent(startMs: Int = 0) async {
        var skips = 0
        var start = startMs
        while let uri = queue.currentTrackURI {
            playGeneration += 1
            failedPlayStartMs = start
            playbackLog.notice("play: \(uri, privacy: .public) start=\(start) mode=\(String(describing: self.mode), privacy: .public)")
            let expecting = expectedTrack(uri)
            do {
                playInFlight = true
                defer { playInFlight = false }
                try await engine.play(trackURIs: [uri], startMs: start, expecting: expecting)
                // Over AppleScript a landed play is on this Mac.
                if await engine.stateIsLocal() { mode = .local }
                sentExpected = expecting
                sentQueueURI = uri
                sentSeen = false
                prePlayURI = lastSeenURI
                landingFailed = false
                inAdBreak = false
                awaitingSentURI = true
                graceStart = now()
                kickPoll()
                contextURI = nil
                sentURI = uri
                isPlaying = true
                progressMs = start
                lastProgress = start
                lastDuration = 0
                suspended = false
                stopped = false
                retryCount = 0
                lastError = nil
                logCurrentItem()
                refillStationsIfNeeded()
                return
            } catch PlaybackEngineError.adPlaying {
                waitOutAd(sending: uri, expecting: expecting)
                return
            } catch SpotifyError.notFound {
                guard skips < Self.maxConsecutiveSkips else {
                    failPlay(.unplayableRun)
                    return
                }
                skips += 1
                start = 0
                queue.skipUnplayable(using: &rng)
                scheduleSave()
            } catch let error as SpotifyError {
                if case .rateLimited(let retryAfter, _) = error, retryCount < Self.maxRateLimitRetries {
                    retryCount += 1
                    retryPending = true
                    retryStartMs = start
                    // The chain never sleeps (I6), so the retry waits on the poll clock instead.
                    pollBackoffUntil = now().addingTimeInterval(min(Double(max(retryAfter, 1)), Self.maxPollBackoff))
                    failPlay(UserFacingError(error), keepRetry: true)
                } else {
                    failPlay(UserFacingError(error))
                }
                return
            } catch {
                failPlay(UserFacingError(error))
                return
            }
        }
        isPlaying = false
        stopped = true
    }

    /// An ad is playing and Spotify ignores plays until it ends: nothing was sent and nothing
    /// is skipped. `uri` is the song to play once the ad is over (the polls see it end).
    private func waitOutAd(sending uri: String, expecting: ExpectedTrack?) {
        playbackLog.notice("ad playing; \(uri, privacy: .public) waits for it to end")
        sentExpected = expecting
        sentQueueURI = uri
        sentURI = uri
        sentSeen = false
        inAdBreak = true
        awaitingSentURI = false
        landingFailed = false
        contextURI = nil
        isPlaying = true
        suspended = false
        stopped = false
        lastProgress = 0
        lastDuration = 0
        lastError = nil
        kickPoll()
    }

    /// The latest play never landed: Spotify stayed stopped or on the song it had. Shows why and
    /// stops following the queue (no skipping); Play tries the same song again.
    func landingDidFail() {
        playbackLog.notice("play of \(self.sentURI ?? "-", privacy: .public) never landed; Spotify isn't ready")
        landingFailed = true
        awaitingSentURI = false
        lastError = UserFacingError(PlaybackEngineError.spotifyNotReady)
        isPlaying = false
        stopped = true
        lastDuration = 0
        lastProgress = 0
    }

    /// After any failed play: clear the track-end trigger so later polls don't advance again.
    private func failPlay(_ error: UserFacingError, keepRetry: Bool = false) {
        lastError = error
        isPlaying = false
        stopped = true
        lastDuration = 0
        lastProgress = 0
        if !keepRetry { retryPending = false }
    }

    private func logCurrentItem() {
        guard let item = queue.current, item.id != loggedItemID else { return }
        loggedItemID = item.id
        playLog.append(item, at: now())
    }

    // MARK: - Keeping macOS from napping the poll

    /// RIPdio is playing its own queue on this Mac: the next song depends on noticing this one end.
    var drivesPlayback: Bool {
        isPlaying && sentURI != nil && !suspended && !stopped && contextURI == nil && mode == .local
            && pollTask != nil
    }

    /// Holds the activity while RIPdio drives playback, ends it otherwise. Runs after every
    /// action and poll, and on stop and sign-out.
    func syncActivity() {
        let want = drivesPlayback
        guard want != activityHeld else { return }
        activityHeld = want
        if want { activity.begin() } else { activity.end() }
    }

    // MARK: - Saving

    /// Debounced 1s: every mutation reschedules, only the last one writes.
    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            guard let self else { return }
            await self.sleep(.seconds(1))
            guard !Task.isCancelled else { return }
            try? self.queueStore.save(self.queue)
        }
    }
}
