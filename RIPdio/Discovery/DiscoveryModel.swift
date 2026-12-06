import Foundation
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
/// each section when it is older than its TTL, and reports failures in the error strip with a retry.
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
    /// Trending's toggle; starts on Everyone when a Last.fm key exists, else You.
    var trendingScope: TrendingScope
    /// A failed refresh, shown in the error strip with "Try again".
    var error: UserFacingError?

    @ObservationIgnored private let source: any DiscoverySource
    @ObservationIgnored private let cache: DiscoveryCache
    @ObservationIgnored private let lastFMKeyExists: () -> Bool
    @ObservationIgnored private let spotifyReady: () -> Bool
    @ObservationIgnored private var retryAction: (() -> Void)?
    @ObservationIgnored private var inFlight: Set<String> = []

    /// - Parameter spotifyReady: false until a Spotify Client ID is stored; nothing loads before
    ///   then (the pages show "Set up Spotify" instead of errors).
    init(source: any DiscoverySource, cache: DiscoveryCache, lastFMKeyExists: @escaping () -> Bool,
         spotifyReady: @escaping () -> Bool = { true }) {
        self.source = source
        self.cache = cache
        self.lastFMKeyExists = lastFMKeyExists
        self.spotifyReady = spotifyReady
        self.trendingScope = lastFMKeyExists() ? .everyone : .you
    }

    var hasLastFM: Bool { lastFMKeyExists() }

    func state(_ key: String) -> LoadState { states[key] ?? .idle }

    func retry() {
        error = nil
        let action = retryAction
        retryAction = nil
        action?()
    }

    // MARK: Sections

    static func trendingKey(_ scope: TrendingScope) -> String { "trending-\(scope.rawValue)" }
    static func tagKey(_ tag: String) -> String { "tag-\(tag)" }

    func loadKeepListening(force: Bool = false) async {
        await load("keep-listening", ttl: TTL.keepListening, force: force, label: "Home",
                   apply: { self.keepListening = Self.keep($0, over: self.keepListening) }, persist: { self.cache.store($0, key: "keep-listening") },
                   fetch: { [source] in try await source.keepListening() })
    }

    func loadTrending(_ scope: TrendingScope, force: Bool = false) async {
        let key = Self.trendingKey(scope)
        await load(key, ttl: TTL.trending, force: force, label: "Trending",
                   apply: { self.trending[scope] = Self.keep($0, over: self.trending[scope] ?? []) }, persist: { self.cache.store($0, key: key) },
                   fetch: { [source] in try await source.trending(scope: scope) })
    }

    func loadNewReleases(force: Bool = false) async {
        await load("new-releases", ttl: TTL.newReleases, force: force, label: "New Releases",
                   apply: { fresh in
                       let merged = fresh.keepingFailed(from: self.newReleases)
                       if !merged.isEmpty || self.newReleases.isEmpty { self.newReleases = merged }
                   },
                   persist: { self.cache.store($0, key: "new-releases") },
                   partial: { !$0.failed.isEmpty },
                   fetch: { [source] in try await source.newReleaseSections() })
    }

    func loadRecommendations(force: Bool = false) async {
        await load("recommendations", ttl: TTL.recommendations, force: force, label: "Recommendations",
                   apply: { self.recommendations = Self.keep($0, over: self.recommendations) }, persist: { self.cache.store($0, key: "recommendations") },
                   fetch: { [source] in try await source.recommendations() })
    }

    func loadTags(force: Bool = false) async {
        await load("tags", ttl: TTL.tags, force: force, label: "Browse",
                   apply: { self.tags = Self.keep($0, over: self.tags) }, persist: { self.cache.store($0, key: "tags") },
                   fetch: { [source] in try await source.browseTags() })
    }

    func loadAlbums(forTag tag: String, force: Bool = false) async {
        let key = Self.tagKey(tag)
        await load(key, ttl: TTL.tagAlbums, force: force, label: "\u{201C}\(tag)\u{201D}",
                   apply: { self.tagAlbums[tag] = Self.keep($0, over: self.tagAlbums[tag] ?? []) }, persist: { self.cache.store($0, key: key) },
                   fetch: { [source] in try await source.albums(forTag: tag) })
    }

    // MARK: Loader

    /// An empty result never replaces content already on screen: the resolver reports a failed
    /// Spotify search as "not found", so empty often means a failure rather than nothing.
    private static func keep<T: Collection>(_ new: T, over old: T) -> T { new.isEmpty && !old.isEmpty ? old : new }

    /// Shows the cached value first; fetches when there is none, it is older than `ttl`, or `force`.
    /// A `partial` result (some sources failed) is shown but not cached, and raises the error strip.
    private func load<T: Codable & Sendable>(_ key: String, ttl: TimeInterval, force: Bool, label: String,
                                             apply: @escaping (T) -> Void, persist: @escaping (T) -> Void,
                                             partial: @escaping (T) -> Bool = { _ in false },
                                             fetch: @escaping @Sendable () async throws -> T) async {
        guard spotifyReady() else { return }
        var fresh = false
        if states[key] == nil, let hit = cache.load(T.self, key: key) {
            apply(hit.value)
            states[key] = .loaded
            fresh = hit.age < ttl
        } else if states[key] == .loaded, !force {
            // Already shown this session; refresh only when the disk copy has gone stale.
            fresh = (cache.load(T.self, key: key)?.age ?? .infinity) < ttl
        }
        guard force || !fresh, !inFlight.contains(key) else { return }
        inFlight.insert(key)
        defer { inFlight.remove(key) }
        if states[key] != .loaded { states[key] = .loading }
        do {
            let value = try await fetch()
            apply(value)
            states[key] = .loaded
            if partial(value) {
                fail(key, ttl: ttl, label: label, apply: apply, persist: persist, partial: partial, fetch: fetch)
            } else {
                persist(value)
            }
        } catch DiscoveryError.lastfmMissing {
            states[key] = .needsLastFM(invalid: false)
        } catch DiscoveryError.lastfmKeyInvalid {
            states[key] = .needsLastFM(invalid: true)
        } catch is CancellationError {
            if states[key] == .loading { states[key] = .idle }
        } catch let e as URLError where e.code == .cancelled {
            if states[key] == .loading { states[key] = .idle }
        } catch {
            if states[key] != .loaded { states[key] = .failed }
            fail(key, ttl: ttl, label: label, apply: apply, persist: persist, partial: partial, fetch: fetch)
        }
    }

    /// Puts the failure in the error strip, with "Try again" forcing the same load.
    private func fail<T: Codable & Sendable>(_ key: String, ttl: TimeInterval, label: String,
                                             apply: @escaping (T) -> Void, persist: @escaping (T) -> Void,
                                             partial: @escaping (T) -> Bool,
                                             fetch: @escaping @Sendable () async throws -> T) {
        error = UserFacingError(message: "Couldn't load all of \(label). Check your connection.",
                                actionTitle: "Try again")
        retryAction = { [weak self] in
            Task {
                await self?.load(key, ttl: ttl, force: true, label: label, apply: apply, persist: persist,
                                 partial: partial, fetch: fetch)
            }
        }
    }
}
