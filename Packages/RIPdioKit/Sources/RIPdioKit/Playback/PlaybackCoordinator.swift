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
    public private(set) var queue: QueueModel
    public private(set) var nowPlaying: Track?
    public private(set) var progressMs: Int = 0
    public private(set) var isPlaying = false
    public private(set) var mode: PlaybackMode = .local
    public private(set) var lastError: UserFacingError?
    @ObservationIgnored public var autoPlayProvider: (@Sendable () async -> QueueItem?)?
    /// Fetches more tracks for a station item (its seed, and every URI the item already has).
    @ObservationIgnored public var stationRefiller: (@Sendable (StationSeed, Set<String>) async throws -> [String])?

    static let maxConsecutiveSkips = 5
    /// A station is topped up when this many of its tracks (or fewer) are left to play.
    static let stationRefillThreshold = 3

    @ObservationIgnored private let engine: any PlaybackEngine
    @ObservationIgnored private let queueStore: QueueStore
    @ObservationIgnored private let playLog: PlayLog
    @ObservationIgnored private let settings: Settings
    @ObservationIgnored private let localDeviceName: String
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var rng: any RandomNumberGenerator

    /// URI RIPdio last asked Spotify to play. Nil until RIPdio plays something.
    @ObservationIgnored private var sentURI: String?
    /// The user picked something else in the Spotify app; leave the queue alone until they act here.
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var lastProgress = 0
    @ObservationIgnored private var lastDuration = 0
    @ObservationIgnored private var remoteProgress = 0
    @ObservationIgnored private var pollErrorActive = false
    /// Bumped on every engine.play; a state fetched before the latest play is dropped.
    @ObservationIgnored private var playGeneration = 0
    /// After a play, Spotify's API may keep reporting whatever it showed before (our last track,
    /// an Autoplay track, anything) until it shows the new one. Ignore all of it during the grace window.
    @ObservationIgnored private var awaitingSentURI = false
    @ObservationIgnored private var graceStart = Date.distantPast
    @ObservationIgnored private var transferring = false
    /// A failed play: no track-end trigger until the user (or a successful play) restarts things.
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var retryPending = false
    @ObservationIgnored private var retryCount = 0
    @ObservationIgnored private var retryStartMs = 0
    static let graceSeconds: TimeInterval = 5
    static let maxRateLimitRetries = 3
    @ObservationIgnored private var loggedItemID: UUID?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored var actionTask: Task<Void, Never>?
    @ObservationIgnored var saveTask: Task<Void, Never>?
    /// Station items being refilled right now, so none is fetched for twice at once.
    @ObservationIgnored var refillTasks: [UUID: Task<Void, Never>] = [:]
    /// The AutoPlay build in progress. It runs outside the action chain; any user action cancels it.
    @ObservationIgnored var autoPlayTask: Task<Void, Never>?
    @ObservationIgnored private var autoPlayGeneration = 0

    public init(engine: any PlaybackEngine,
                queueStore: QueueStore = QueueStore(),
                playLog: PlayLog = PlayLog(),
                settings: Settings = Settings(),
                localDeviceName: String,
                sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                now: @escaping @Sendable () -> Date = { Date() },
                rng: any RandomNumberGenerator = SystemRandomNumberGenerator()) {
        self.engine = engine
        self.queueStore = queueStore
        self.playLog = playLog
        self.settings = settings
        self.localDeviceName = localDeviceName
        self.sleep = sleep
        self.now = now
        self.rng = rng
        self.queue = (try? queueStore.load()) ?? QueueModel()
    }

    // MARK: - Polling

    var pollInterval: Duration { isPlaying ? .seconds(1) : .seconds(5) }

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

    private func pollOnce() async {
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
            return
        }
        guard generation == playGeneration else { return }   // fetched before the latest play
        guard let state else { isPlaying = false; return }

        let inGrace = now().timeIntervalSince(graceStart) < Self.graceSeconds
        let local = state.device.map { $0.name == localDeviceName } ?? true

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
        let atEnd = lastDuration > 0 && lastProgress >= lastDuration - 2_000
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

    private func retryRateLimitedPlay() async {
        retryPending = false
        await playCurrent(startMs: retryStartMs)
    }

    private func reflect(_ state: PlaybackState) {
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

    // MARK: - User actions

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

    public func togglePlay() {
        runAction { c in
            if c.isPlaying {
                await c.send { try await c.engine.pause() }
                c.isPlaying = false
            } else if c.sentURI != nil {
                await c.send { try await c.engine.resume() }
                c.isPlaying = true
            } else {
                c.userActed()
                await c.playCurrent()
            }
        }
    }

    public func next() {
        userActed()
        runAction { await $0.advanceAndPlay() }
    }

    public func previous() {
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
            await c.send { try await c.engine.seek(ms: ms) }
            c.progressMs = ms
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
        await playCurrent(startMs: remoteProgress)
    }

    private func runAction(_ body: @escaping @MainActor (PlaybackCoordinator) async -> Void) {
        _ = enqueue(body)
    }

    /// Actions and polls share one serial chain so a poll never interleaves with a play.
    @discardableResult
    private func enqueue(_ body: @escaping @MainActor (PlaybackCoordinator) async -> Void) -> Task<Void, Never> {
        let previous = actionTask
        let task = Task { [self] in
            await previous?.value
            await body(self)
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

    private func send(_ call: () async throws -> Void) async {
        do { try await call() } catch { lastError = UserFacingError(error) }
    }

    // MARK: - Queue editing (each schedules a save)

    public func move(fromOffsets: IndexSet, toOffset: Int) {
        queue.move(fromOffsets: fromOffsets, toOffset: toOffset); scheduleSave()
    }
    public func remove(id: UUID) { queue.remove(id: id); scheduleSave() }
    public func moveToTop(id: UUID) { queue.moveToTop(id: id); scheduleSave() }
    public func setShuffle(_ on: Bool) { queue.setShuffle(on, using: &rng); scheduleSave() }
    public func setRepeat(_ mode: QueueRepeatMode) { queue.repeatMode = mode; scheduleSave() }

    /// Saves now, skipping the debounce. Call when the app quits.
    public func flush() {
        saveTask?.cancel()
        saveTask = nil
        try? queueStore.save(queue)
    }

    // MARK: - Driving Spotify

    private func advanceAndPlay() async {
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
            let item = await provider()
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

    // MARK: - Stations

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
                let uris = (try? await refiller(seed, exclude)) ?? []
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
    private static let playLogScan = 500

    /// Plays the queue's current track, skipping unplayable ones (bounded).
    private func playCurrent(startMs: Int = 0) async {
        var skips = 0
        var start = startMs
        while let uri = queue.currentTrackURI {
            playGeneration += 1
            do {
                try await engine.play(trackURIs: [uri], startMs: start)
                awaitingSentURI = true
                graceStart = now()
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
                if case .rateLimited = error, retryCount < Self.maxRateLimitRetries {
                    retryCount += 1
                    retryPending = true
                    retryStartMs = start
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

    // MARK: - Saving

    /// Debounced 1s: every mutation reschedules, only the last one writes.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            guard let self else { return }
            await self.sleep(.seconds(1))
            guard !Task.isCancelled else { return }
            try? self.queueStore.save(self.queue)
        }
    }
}
