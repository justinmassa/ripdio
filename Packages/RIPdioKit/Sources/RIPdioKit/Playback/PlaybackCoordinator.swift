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
    public var queue: QueueModel
    public private(set) var nowPlaying: Track?
    public private(set) var progressMs: Int = 0
    public private(set) var isPlaying = false
    public private(set) var mode: PlaybackMode = .local
    public private(set) var lastError: UserFacingError?
    @ObservationIgnored public var autoPlayProvider: (@Sendable () async -> QueueItem?)?

    static let maxConsecutiveSkips = 5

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
    @ObservationIgnored private var loggedItemID: UUID?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored var actionTask: Task<Void, Never>?
    @ObservationIgnored var saveTask: Task<Void, Never>?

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

    /// One poll plus the reaction to it.
    func tick() async {
        let state: PlaybackState?
        do {
            state = try await engine.state()
            if pollErrorActive { lastError = nil; pollErrorActive = false }
        } catch {
            lastError = UserFacingError(error)
            pollErrorActive = true
            return
        }
        guard let state else { isPlaying = false; return }

        // Another device is in charge: mirror it and never send play commands.
        if let device = state.device, device.name != localDeviceName {
            mode = .remote(deviceName: device.name)
            isPlaying = state.isPlaying
            progressMs = state.progressMs ?? progressMs
            remoteProgress = progressMs
            if let item = state.item { nowPlaying = item }
            return
        }
        mode = .local

        let uri = state.item?.uri
        let progress = state.progressMs ?? 0
        if suspended {
            reflect(state)
            return
        }
        guard let sent = sentURI else { reflect(state); return }

        if let uri, uri != sent {
            if queue.current?.trackURIs.contains(uri) == true {
                reflect(state)
                await advanceAndPlay()          // Spotify moved on inside our item
            } else {
                suspended = true                // picked in the Spotify app; hands off
                reflect(state)
            }
            return
        }

        let ended = !state.isPlaying && progress == 0 && lastDuration > 0 && lastProgress >= lastDuration - 2_000
        if ended {
            await advanceAndPlay()
            return
        }
        reflect(state)
    }

    private func reflect(_ state: PlaybackState) {
        isPlaying = state.isPlaying
        progressMs = state.progressMs ?? 0
        if let item = state.item {
            nowPlaying = item
            if item.uri == sentURI {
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
        await playCurrent(startMs: remoteProgress)
    }

    private func runAction(_ body: @escaping @MainActor (PlaybackCoordinator) async -> Void) {
        let previous = actionTask
        actionTask = Task { [self] in
            await previous?.value      // keep rapid clicks in order
            await body(self)
        }
    }

    private func userActed() {
        suspended = false
        lastError = nil
    }

    private func send(_ call: () async throws -> Void) async {
        do { try await call() } catch { lastError = UserFacingError(error) }
    }

    // MARK: - Driving Spotify

    private func advanceAndPlay() async {
        var uri = queue.advance(using: &rng)
        if uri == nil, settings.autoPlay,
           let item = await autoPlayProvider?() {
            queue.playNow(item, using: &rng)
            uri = queue.currentTrackURI
        }
        scheduleSave()
        guard uri != nil else {
            isPlaying = false
            sentURI = nil
            return
        }
        await playCurrent()
    }

    /// Plays the queue's current track, skipping unplayable ones (bounded).
    private func playCurrent(startMs: Int = 0) async {
        var skips = 0
        var start = startMs
        while let uri = queue.currentTrackURI {
            do {
                try await engine.play(trackURIs: [uri], startMs: start)
                sentURI = uri
                isPlaying = true
                progressMs = start
                lastProgress = start
                lastDuration = 0
                suspended = false
                lastError = nil
                logCurrentItem()
                return
            } catch SpotifyError.notFound {
                guard skips < Self.maxConsecutiveSkips else {
                    lastError = .unplayableRun
                    isPlaying = false
                    return
                }
                skips += 1
                start = 0
                queue.skipUnplayable(using: &rng)
                scheduleSave()
            } catch {
                lastError = UserFacingError(error)
                isPlaying = false
                return
            }
        }
        isPlaying = false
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
