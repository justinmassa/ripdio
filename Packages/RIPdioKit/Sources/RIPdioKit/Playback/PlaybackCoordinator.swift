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
    public internal(set) var progressMs: Int = 0
    public internal(set) var isPlaying = false
    public internal(set) var mode: PlaybackMode = .local
    public internal(set) var lastError: UserFacingError?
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

    /// URI RIPdio last asked Spotify to play. Nil until RIPdio plays something.
    @ObservationIgnored var sentURI: String?
    /// The user picked something else in the Spotify app; leave the queue alone until they act here.
    @ObservationIgnored var suspended = false
    @ObservationIgnored var lastProgress = 0
    @ObservationIgnored var lastDuration = 0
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
    func enqueue(_ body: @escaping @MainActor (PlaybackCoordinator) async -> Void) -> Task<Void, Never> {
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

    func advanceAndPlay() async {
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

    /// Plays the queue's current track, skipping unplayable ones (bounded).
    func playCurrent(startMs: Int = 0) async {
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
