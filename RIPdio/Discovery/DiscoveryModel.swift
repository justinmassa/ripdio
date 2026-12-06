import Foundation
import os
import Observation
import RIPdioKit

/// What the discovery screens read; `DiscoveryService`, or the preview's fake.
protocol DiscoverySource: Sendable {
    func keepListening() async throws -> [QueueItem]
    func trending(scope: TrendingScope) async throws -> [Album]
    func newReleaseSections() async throws -> NewReleaseSections
    func recommendations() async throws -> [Album]
    func browseTags() async throws -> [String]
    func albums(forTag tag: String) async throws -> [Album]
}

extension DiscoveryService: DiscoverySource {}

/// Where a section stands. Content already on screen stays there whatever the state.
enum LoadState: Equatable {
    case idle, loading, loaded, failed
    /// No Last.fm key, or Last.fm refused the one stored.
    case needsLastFM(invalid: Bool)
}

/// Discovery data for the screens: paints cached results at once (`DiscoveryCache`), refreshes
/// each section when it is older than its TTL (`RefreshPolicy`, with a two-minute back-off after a
/// failure), and reports failures in the error strip, where "Try again" retries every failed section.
private let discoveryLog = Logger(subsystem: "app.ripdio", category: "discovery")

@MainActor @Observable
final class DiscoveryModel {
    enum TTL {
        static let keepListening: TimeInterval = 5 * 60
        static let trending: TimeInterval = 6 * 3_600
        static let recommendations: TimeInterval = 24 * 3_600
        static let newReleases: TimeInterval = 24 * 3_600
        static let tags: TimeInterval = 7 * 86_400
        static let tagAlbums: TimeInterval = 24 * 3_600
    }

    private(set) var keepListening: [QueueItem] = []
    private(set) var trending: [TrendingScope: [Album]] = [:]
    private(set) var newReleases = NewReleaseSections()
    private(set) var recommendations: [Album] = []
    private(set) var tags: [String] = []
    private(set) var tagAlbums: [String: [Album]] = [:]
    private(set) var states: [String: LoadState] = [:]
    /// Trending's toggle; Everyone when a Last.fm key exists, else You. Reset when a key is added
    /// or removed.
    var trendingScope: TrendingScope
    /// Failed refreshes, shown in the error strip with "Try again". Dismissing hides the strip.
    var error: UserFacingError?

    @ObservationIgnored private let source: any DiscoverySource
    @ObservationIgnored private let cache: DiscoveryCache
    @ObservationIgnored private let lastFMKeyExists: () -> Bool
    @ObservationIgnored private let spotifyReady: () -> Bool
    @ObservationIgnored private let policy = RefreshPolicy()
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var failures: [String: (error: UserFacingError, retry: () -> Void)] = [:]
    @ObservationIgnored private var lastFailure: [String: Date] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var keyTracker: LastFMKeyTracker
    /// Bumped by `reset()`; a load started before it applies nothing.
    @ObservationIgnored private var generation = 0

    /// - Parameter spotifyReady: false until a Spotify Client ID is stored; nothing loads before
    ///   then (the pages show "Set up Spotify" instead of errors).
    init(source: any DiscoverySource, cache: DiscoveryCache, lastFMKeyExists: @escaping () -> Bool,
         spotifyReady: @escaping () -> Bool = { true }, now: @escaping () -> Date = { Date() }) {
        self.source = source
        self.cache = cache
        self.lastFMKeyExists = lastFMKeyExists
        self.spotifyReady = spotifyReady
        self.now = now
        let tracker = LastFMKeyTracker(hasKey: lastFMKeyExists())
        self.keyTracker = tracker
        self.trendingScope = tracker.defaultScope
    }

    var hasLastFM: Bool { lastFMKeyExists() }

    func state(_ key: String) -> LoadState { states[key] ?? .idle }

    /// Sign-out: forgets every section, failure and back-off in memory, and deletes the cached
    /// sections built from the account (Home's Keep listening, Trending You, Recommendations,
    /// New Releases). Generic caches (Trending Everyone, Browse, tag pages) stay.
    func reset() {
        generation += 1
        keepListening = []
        trending = [:]
        newReleases = NewReleaseSections()
        recommendations = []
        tags = []
        tagAlbums = [:]
        states = [:]
        failures = [:]
        lastFailure = [:]
        inFlight = []
        error = nil
        trendingScope = keyTracker.defaultScope
        cache.removeAccountData()
    }

    /// Retries every section that failed, ignoring the back-off.
    func retry() {
        error = nil
        let pending = failures.values.map(\.retry)
        pending.forEach { $0() }
    }

    // MARK: Sections

    /// The cache keys live in the Kit (`DiscoveryCache.Key`), so sign-out's `accountKeys` always
    /// name the files these sections write.
    static func trendingKey(_ scope: TrendingScope) -> String { DiscoveryCache.Key.trending(scope) }
    static func tagKey(_ tag: String) -> String { DiscoveryCache.Key.tag(tag) }

    /// - Parameter prepare: awaited after the cached copy is painted and before the network fetch
    ///   (the library load, for sections that exclude or include what you saved).
    func loadKeepListening(prepare: @escaping @MainActor @Sendable () async -> Void = {}) async {
        await load(DiscoveryCache.Key.keepListening, ttl: TTL.keepListening, label: "Home", prepare: prepare,
                   apply: { self.keepListening = Self.keep($0, over: self.keepListening) },
                   persist: { self.cache.store($0, key: DiscoveryCache.Key.keepListening) },
                   fetch: { [source] in try await source.keepListening() })
    }

    func loadTrending(_ scope: TrendingScope) async {
        let key = Self.trendingKey(scope)
        await load(key, ttl: TTL.trending, label: "Trending",
                   apply: { self.trending[scope] = Self.keep($0, over: self.trending[scope] ?? []) },
                   persist: { self.cache.store($0, key: key) }, fromPartial: { $0 },
                   fetch: { [source] in try await source.trending(scope: scope) })
    }

    func loadNewReleases(prepare: @escaping @MainActor @Sendable () async -> Void = {}) async {
        await load(DiscoveryCache.Key.newReleases, ttl: TTL.newReleases, label: "New Releases", prepare: prepare,
                   apply: { fresh in
                       let merged = fresh.keepingFailed(from: self.newReleases)
                       if !merged.isEmpty || self.newReleases.isEmpty { self.newReleases = merged }
                   },
                   persist: { self.cache.store($0, key: DiscoveryCache.Key.newReleases) },
                   partial: { !$0.failed.isEmpty },
                   fetch: { [source] in try await source.newReleaseSections() })
    }

    func loadRecommendations(prepare: @escaping @MainActor @Sendable () async -> Void = {}) async {
        await load(DiscoveryCache.Key.recommendations, ttl: TTL.recommendations, label: "Recommendations", prepare: prepare,
                   apply: { self.recommendations = Self.keep($0, over: self.recommendations) },
                   persist: { self.cache.store($0, key: DiscoveryCache.Key.recommendations) }, fromPartial: { $0 },
                   fetch: { [source] in try await source.recommendations() })
    }

    func loadTags() async {
        await load(DiscoveryCache.Key.tags, ttl: TTL.tags, label: "Browse",
                   apply: { self.tags = Self.keep($0, over: self.tags) },
                   persist: { self.cache.store($0, key: DiscoveryCache.Key.tags) },
                   fetch: { [source] in try await source.browseTags() })
    }

    func loadAlbums(forTag tag: String) async {
        let key = Self.tagKey(tag)
        await load(key, ttl: TTL.tagAlbums, label: "\u{201C}\(tag)\u{201D}",
                   apply: { self.tagAlbums[tag] = Self.keep($0, over: self.tagAlbums[tag] ?? []) },
                   persist: { self.cache.store($0, key: key) }, fromPartial: { $0 },
                   fetch: { [source] in try await source.albums(forTag: tag) })
    }

    // MARK: Loader

    /// An empty result never replaces content already on screen: an empty list often means a
    /// failure rather than nothing.
    private static func keep<T: Collection>(_ new: T, over old: T) -> T { new.isEmpty && !old.isEmpty ? old : new }

    /// Paints the cached value, then fetches when `RefreshPolicy` says so. A `partial` result
    /// (some sources failed) is shown but not cached, and goes to the error strip. A cancelled
    /// load (the page went away) changes nothing.
    private func load<T: Codable & Sendable>(_ key: String, ttl: TimeInterval, label: String, force: Bool = false,
                                             prepare: @escaping @MainActor @Sendable () async -> Void = {},
                                             apply: @escaping (T) -> Void, persist: @escaping (T) -> Void,
                                             partial: @escaping (T) -> Bool = { _ in false },
                                             fromPartial: @escaping ([Album]) -> T? = { _ in nil },
                                             fetch: @escaping @Sendable () async throws -> T) async {
        guard spotifyReady() else { return }
        refreshKeyPresence()
        let hit = cache.load(T.self, key: key)
        if let hit, states[key] == nil {
            apply(hit.value)
            states[key] = .loaded
        }
        guard policy.shouldFetch(cacheAge: hit?.age, ttl: ttl, lastFailure: lastFailure[key], force: force, now: now()),
              !inFlight.contains(key) else { return }
        let gen = generation
        inFlight.insert(key)
        defer { if gen == generation { inFlight.remove(key) } }
        let retry = { [weak self] in
            guard let self else { return }
            Task {
                await self.load(key, ttl: ttl, label: label, force: true, prepare: prepare, apply: apply,
                                persist: persist, partial: partial, fromPartial: fromPartial, fetch: fetch)
            }
        }
        discoveryLog.debug("\(key, privacy: .public): preparing")
        await prepare()
        if Task.isCancelled || gen != generation { return }
        if states[key] != .loaded { states[key] = .loading }
        discoveryLog.debug("\(key, privacy: .public): fetching")
        defer { discoveryLog.debug("\(key, privacy: .public): done, state \(String(describing: self.states[key]), privacy: .public)") }
        do {
            let value = try await fetch()
            // Signed out meanwhile: the result belongs to the old account.
            guard gen == generation else { return }
            // A cancelled fetch can return a truncated list; never show or keep it.
            if Task.isCancelled { settleCancelled(key); return }
            apply(value)
            states[key] = .loaded
            if partial(value) {
                recordFailure(key, UserFacingError(message: "Couldn't load all of \(label). Check your connection.",
                                                   actionTitle: "Try again"), retry: retry)
            } else {
                persist(value)
                clearFailure(key)
            }
        } catch DiscoveryError.partial(let found) {
            guard gen == generation else { return }
            if Task.isCancelled { settleCancelled(key); return }
            if let value = fromPartial(found) { apply(value); states[key] = .loaded }
            recordFailure(key, UserFacingError(message: "Couldn't load all of \(label). Check your connection.",
                                               actionTitle: "Try again"), retry: retry)
        } catch DiscoveryError.lastfmMissing {
            guard gen == generation else { return }
            states[key] = .needsLastFM(invalid: false)
            clearFailure(key)
        } catch DiscoveryError.lastfmKeyInvalid {
            guard gen == generation else { return }
            states[key] = .needsLastFM(invalid: true)
            clearFailure(key)
        } catch {
            guard gen == generation else { return }
            if Self.isCancellation(error) { settleCancelled(key); return }
            if states[key] != .loaded { states[key] = .failed }
            recordFailure(key, Self.failure(error, label: label), retry: retry)
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled
    }

    private func settleCancelled(_ key: String) {
        if states[key] == .loading { states[key] = .idle }
    }

    /// The precise cause when it is known (sign-in, User Management, Premium, rate limit, network:
    /// the same copy the player uses), else "Couldn't load <label>". Causes with a fix in Spotify
    /// setup keep that action; everything else offers "Try again".
    static func failure(_ error: Error, label: String) -> UserFacingError {
        var e = UserFacingError(error, fallback: "Couldn't load \(label). Check your connection.")
        if e.action == nil { e.actionTitle = "Try again" }
        return e
    }

    private func recordFailure(_ key: String, _ error: UserFacingError, retry: @escaping () -> Void) {
        failures[key] = (error, retry)
        lastFailure[key] = now()
        showFailures()
    }

    private func clearFailure(_ key: String) {
        guard failures.removeValue(forKey: key) != nil || lastFailure[key] != nil else { return }
        lastFailure[key] = nil
        showFailures()
    }

    /// One failure shows as itself. Several show one line: a cause with a setup fix (sign in again,
    /// User Management) first, then a cause they all share, else the generic line.
    private func showFailures() {
        let all = failures.values.map(\.error)
        if all.isEmpty { error = nil; return }
        if all.count == 1 { error = all[0]; return }
        if let setup = all.first(where: { $0.action != nil }) { error = setup; return }
        let distinct = Set(all.map(\.message))
        if distinct.count == 1 { error = all[0]; return }
        error = UserFacingError(message: "Couldn't load some sections. Check your connection.", actionTitle: "Try again")
    }

    /// A Last.fm key added or removed: pick Trending's default again and let sections that were
    /// waiting for a key (or had it refused) load. Screens call this before reading `trendingScope`.
    func refreshKeyPresence() {
        guard let scope = keyTracker.update(hasKey: lastFMKeyExists()) else { return }
        trendingScope = scope
        for (key, state) in states {
            if case .needsLastFM = state { states[key] = nil }
        }
    }
}
