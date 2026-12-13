import Foundation
import os
import Observation
import RIPdioKit

/// What the discovery screens read; `DiscoveryService`, or the preview's fake. Recommendations
/// come from `RecommendationFeed`, not from here.
protocol DiscoverySource: Sendable {
    func keepListening() async throws -> [QueueItem]
    /// Trending "You" (Spotify top tracks). "Everyone" is `trendingEveryone()`.
    func trending(scope: TrendingScope) async throws -> [Album]
    func trendingEveryone() async throws -> LazyAlbums
    func newReleaseSections() async throws -> NewReleaseSections
    func browseGenres() -> [String]
    func albums(forGenre genre: String) async throws -> LazyAlbums
    /// A record label's albums (MusicBrainz), newest first; "More" walks back through the years.
    func albums(forLabel id: String) async throws -> LazyAlbums
    func more(_ list: LazyAlbums) async throws -> LazyAlbums
}

extension DiscoveryService: DiscoverySource {}

/// Why Recommendations can't run yet. Each is a calm note with "Open settings", never an error.
enum NeedsListenBrainz: Equatable {
    /// Nothing to go on: no ListenBrainz username, and no AI key with typed taste.
    case missing
    /// ListenBrainz has no user with the saved name.
    case unknownUser
    /// ListenBrainz hasn't worked the account out yet (HTTP 204).
    case notReady
}

/// Where a section stands. Content already on screen stays there whatever the state.
enum LoadState: Equatable {
    case idle, loading, loaded, failed
    case needsListenBrainz(NeedsListenBrainz)
    /// An AI key is set up but the note about what goes to the AI hasn't been accepted.
    case needsAIConsent
}

/// Discovery data for the screens: paints cached results at once (`DiscoveryCache`), refreshes
/// each section when it is older than its TTL (`RefreshPolicy`, with a two-minute back-off after a
/// failure), and reports failures in the error strip, where "Try again" retries every failed section.
private let discoveryLog = Logger(subsystem: "app.ripdio", category: "discovery")

@MainActor @Observable
final class DiscoveryModel {
    enum TTL {
        static let keepListening: TimeInterval = 5 * 60
        static let trendingYou: TimeInterval = 6 * 3_600
        static let trendingEveryone: TimeInterval = 24 * 3_600
        static let newReleases: TimeInterval = 24 * 3_600
        static let genre: TimeInterval = 7 * 86_400
        /// One day: a newest-first page. Albums already found on Spotify stay cached 30 days, so a
        /// refresh costs little.
        static let label: TimeInterval = 86_400
        // Recommendations: `RecommendationFeed.ttl`, kept by the feed itself.
    }

    /// The Recommendations page's state key (also its error strip entry).
    static let recommendationsKey = DiscoveryCache.Key.recommendationsFeed

    private(set) var keepListening: [QueueItem] = []
    /// Trending "You". "Everyone" is a lazy list in `lazy`.
    private(set) var trending: [TrendingScope: [Album]] = [:]
    private(set) var newReleases = NewReleaseSections()
    /// Lists looked up on Spotify a page at a time (Trending Everyone, genre and label pages), by cache key.
    private(set) var lazy: [String: LazyAlbums] = [:]
    /// The Recommendations batch shown, or nil before there is one.
    private(set) var recommendations: RecommendationFeedState?
    /// Whether the last taste profile sent to the AI had little to go on (no typed taste, no
    /// ListenBrainz top artists or albums); nil until the feed has built one. The empty state
    /// then suggests describing your taste in Settings.
    private(set) var recommendationTasteThin: Bool?
    private(set) var states: [String: LoadState] = [:]
    /// Lists with a "More" lookup running (the button shows "Loading…").
    private(set) var loadingMore: Set<String> = []
    /// Trending's toggle. Opens on Everyone, which needs no account.
    var trendingScope: TrendingScope = .everyone
    /// Failed refreshes, shown in the error strip with "Try again". Dismissing hides the strip.
    var error: UserFacingError?

    @ObservationIgnored private let source: any DiscoverySource
    @ObservationIgnored private let feed: RecommendationFeed?
    @ObservationIgnored let recommendationInputs: () -> RecommendationInputs
    @ObservationIgnored private let acceptAIConsent: () -> Void
    @ObservationIgnored private let cache: DiscoveryCache
    @ObservationIgnored private let spotifyReady: () -> Bool
    /// True while Spotify's allowance for artist pages is spent ("New from your artists" waits).
    @ObservationIgnored private let artistPagesBlocked: () -> Bool
    /// True once the library has loaded (or is known to be empty).
    @ObservationIgnored private let libraryLoaded: () -> Bool
    @ObservationIgnored private let policy = RefreshPolicy()
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var failures: [String: (error: UserFacingError, retry: () -> Void)] = [:]
    @ObservationIgnored private var lastFailure: [String: Date] = [:]
    /// "New from your artists"'s wait from the latest New Releases fetch this session, and when:
    /// newer than the cached copy, it decides the next visit (`NewReleaseWait.current`).
    @ObservationIgnored private var newReleasesFetched: (wait: NewReleaseWait?, at: Date)?
    @ObservationIgnored private var inFlight: Set<String> = []
    /// A load that arrived while the same section was already loading. Run once that load ends
    /// cancelled (its page went away), so the section never sits on "Loading…" with nothing running.
    @ObservationIgnored private var rerun: [String: () -> Void] = [:]
    /// Bumped by `reset()`; a load started before it applies nothing.
    @ObservationIgnored private var generation = 0

    /// - Parameters:
    ///   - recommendations: the Recommendations feed; nil shows the page's "needs" state.
    ///   - recommendationInputs: what the feed decides on (username, typed taste, AI set up,
    ///     consent), read again on each call; the page's copy follows it.
    ///   - acceptAIConsent: records that the note about what goes to the AI was accepted.
    ///   - spotifyReady: false until a Spotify Client ID is stored; nothing loads before then (the
    ///     pages show "Set up Spotify" instead of errors).
    init(source: any DiscoverySource, recommendations: RecommendationFeed?, cache: DiscoveryCache,
         recommendationInputs: @escaping () -> RecommendationInputs = {
             RecommendationInputs(username: nil, taste: "", aiConfigured: false, aiIdentity: "", disclosureAccepted: false)
         },
         acceptAIConsent: @escaping () -> Void = { var s = Settings(); s.raidioDisclosureAccepted = true },
         spotifyReady: @escaping () -> Bool = { true }, now: @escaping () -> Date = { Date() },
         artistPagesBlocked: @escaping () -> Bool = { false },
         libraryLoaded: @escaping () -> Bool = { true }) {
        self.source = source
        self.feed = recommendations
        self.recommendationInputs = recommendationInputs
        self.acceptAIConsent = acceptAIConsent
        self.cache = cache
        self.spotifyReady = spotifyReady
        self.artistPagesBlocked = artistPagesBlocked
        self.libraryLoaded = libraryLoaded
        self.now = now
    }

    func state(_ key: String) -> LoadState { states[key] ?? .idle }

    /// Browse's genres (a fixed list; no request).
    var genres: [String] { source.browseGenres() }

    /// The albums Trending shows for a scope.
    func trendingAlbums(_ scope: TrendingScope) -> [Album] {
        scope == .you ? trending[.you] ?? [] : lazy[Self.trendingKey(.everyone)]?.albums ?? []
    }

    func genreAlbums(_ genre: String) -> [Album] { lazy[Self.genreKey(genre)]?.albums ?? [] }

    /// A label page's albums found on Spotify so far, by MusicBrainz label ID.
    func labelAlbums(_ id: String) -> [Album] { lazy[Self.labelKey(id)]?.albums ?? [] }

    /// Sign-out: forgets every section, failure and back-off in memory, deletes the cached
    /// sections built from the account (Home's Keep listening, Trending You, the Recommendations
    /// feed, New Releases) and clears the feed. Generic caches (Trending Everyone, genre and label
    /// pages) stay.
    func reset() {
        generation += 1
        keepListening = []
        trending = [:]
        newReleases = NewReleaseSections()
        lazy = [:]
        recommendations = nil
        recommendationTasteThin = nil
        states = [:]
        loadingMore = []
        failures = [:]
        lastFailure = [:]
        newReleasesFetched = nil
        inFlight = []
        rerun = [:]
        error = nil
        trendingScope = .everyone
        cache.removeAccountData()
        if let feed { clearing = Task { await feed.clear() } }
    }

    /// The feed's sign-out clear; loads wait for it so they never read the old account's batch.
    @ObservationIgnored private var clearing: Task<Void, Never>?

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
    static func genreKey(_ genre: String) -> String { DiscoveryCache.Key.genre(genre) }
    static func labelKey(_ id: String) -> String { DiscoveryCache.Key.label(id) }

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
        switch scope {
        case .you:
            await load(key, ttl: TTL.trendingYou, label: "Trending",
                       apply: { self.trending[.you] = Self.keep($0, over: self.trending[.you] ?? []) },
                       persist: { self.cache.store($0, key: key) }, fromPartial: { $0 },
                       fetch: { [source] in try await source.trending(scope: .you) })
        case .everyone:
            await loadLazy(key, ttl: TTL.trendingEveryone, label: "Trending",
                           fetch: { [source] in try await source.trendingEveryone() })
        }
    }

    /// A cached "New from your artists" that waited on something (Spotify's limit, the library, a
    /// failure: `NewReleaseWait`) is fetched again once that is over, whatever the cache's age (F76).
    func loadNewReleases(force: Bool = false, prepare: @escaping @MainActor @Sendable () async -> Void = {}) async {
        let key = DiscoveryCache.Key.newReleases
        let hit = cache.load(NewReleaseSections.self, key: key)
        // A partial fetch is shown but not cached, so the copy on disk can hold a wait that is long
        // over; the latest fetch's wait, when newer, decides (second review, discovery I1).
        let previousWait = NewReleaseWait.current(
            cached: hit?.value.fromYourArtistsWait, cachedAt: hit.map { now().addingTimeInterval(-$0.age) },
            fetched: newReleasesFetched ?? (hit == nil ? (newReleases.fromYourArtistsWait, .distantPast) : nil))
        let waitOver = previousWait?.isOver(artistPagesBlocked: artistPagesBlocked(), libraryLoaded: libraryLoaded(),
                                            cacheAge: hit?.age ?? .infinity) ?? false
        // A wait that is over makes the cache stale (TTL 0); the failure back-off still applies.
        await load(key, ttl: waitOver ? 0 : TTL.newReleases, label: "New Releases", force: force, prepare: prepare,
                   apply: { fresh in
                       // Cleaned here too: a copy cached before the duplicate rule paints clean (F26).
                       let merged = fresh.cleaned().keepingFailed(from: self.newReleases)
                       if !merged.isEmpty || self.newReleases.isEmpty { self.newReleases = merged }
                   },
                   persist: { fresh in
                       // A second failure in a row is counted, so it is retried only once.
                       var value = fresh
                       value.fromYourArtistsWait = fresh.fromYourArtistsWait?.following(previousWait)
                       self.cache.store(value, key: key)
                   },
                   partial: { fresh in
                       // Called once for each fetched result (never for the cached copy).
                       self.newReleasesFetched = (fresh.fromYourArtistsWait?.following(previousWait), self.now())
                       return !fresh.failed.isEmpty
                   },
                   fetch: { [source] in try await source.newReleaseSections() })
    }

    /// A Spotify limit just lifted (`AppModel.quotaLifted`, after its library sync): a "New from
    /// your artists" that waited on the artist pages' limit, or on the library, is fetched once more
    /// now if that wait is over.
    func newReleasesLimitLifted(prepare: @escaping @MainActor @Sendable () async -> Void) async {
        guard let wait = newReleases.fromYourArtistsWait else { return }
        switch wait {
        case .limit: guard !artistPagesBlocked() else { return }
        case .library: guard libraryLoaded() else { return }
        case .failed: return
        }
        await loadNewReleases(force: true, prepare: prepare)
    }

    /// A genre's albums, 20 at a time.
    func loadGenre(_ genre: String) async {
        await loadLazy(Self.genreKey(genre), ttl: TTL.genre, label: "\u{201C}\(genre)\u{201D}",
                       fetch: { [source] in try await source.albums(forGenre: genre) })
    }

    /// A record label's albums, newest first, 20 at a time.
    func loadLabel(_ label: RecordLabel) async {
        let id = label.id
        await loadLazy(Self.labelKey(id), ttl: TTL.label, label: "\u{201C}\(label.name)\u{201D}",
                       fetch: { [source] in try await source.albums(forLabel: id) })
    }

    // MARK: More

    func canLoadMore(_ key: String) -> Bool {
        if key == Self.recommendationsKey { return recommendations?.canLoadMore ?? false }
        return lazy[key]?.canLoadMore ?? false
    }

    /// The next 20 of a lazy list (Trending Everyone, a genre). Saved with the list's original
    /// date, so "More" never extends how long the list is kept.
    func loadMore(_ key: String) async {
        guard let list = lazy[key], list.canLoadMore, !loadingMore.contains(key) else { return }
        let gen = generation
        loadingMore.insert(key)
        defer { if gen == generation { loadingMore.remove(key) } }
        let label = key == Self.trendingKey(.everyone) ? "Trending" : "more albums"
        let retry = { [weak self] in
            guard let self else { return }
            Task { await self.loadMore(key) }
        }
        do {
            let next = try await source.more(list)
            guard gen == generation else { return }
            lazy[key] = next
            cache.replace(next, key: key)
            clearFailure(key)
        } catch DiscoveryError.partialLazy(let next) {
            guard gen == generation else { return }
            lazy[key] = next
            recordFailure(key, Self.partialError(label), retry: retry)
        } catch {
            guard gen == generation, !Self.isCancellation(error) else { return }
            recordFailure(key, Self.failure(error, label: label), retry: retry)
        }
    }

    // MARK: Recommendations

    /// Home (`generate: false`): only the batch already on disk, never a request of any kind.
    /// The page (`generate: true`): the current batch, or a new one (24 hours, or settings
    /// changed), with its first 20 albums.
    ///
    /// Every call ends in a visible state, even one that joins a load already running in the
    /// feed (the feed runs one at a time and hands both callers the same result).
    func loadRecommendations(generate: Bool) async {
        guard spotifyReady(), let feed else {
            if spotifyReady() { states[Self.recommendationsKey] = .needsListenBrainz(.missing) }
            return
        }
        let key = Self.recommendationsKey
        let gen = generation
        await clearing?.value
        if let cached = await feed.cached(), gen == generation {
            recommendations = cached
            if !cached.list.albums.isEmpty { states[key] = .loaded }
        }
        guard generate, gen == generation else { return }
        // Nothing on screen: show "Loading…" while the feed works (it may be buying a new batch
        // in place of one that came to nothing), never an empty state for work still running.
        if recommendations?.list.albums.isEmpty ?? true { states[key] = .loading }
        await prepareRecommendations()
        await runFeed(gen, label: "Recommendations") { try await feed.load(force: false) }
    }

    /// The next 20; when none are waiting, the next batch (an AI request, or ListenBrainz's next page).
    func moreRecommendations() async {
        let key = Self.recommendationsKey
        guard let feed, !loadingMore.contains(key) else { return }
        let gen = generation
        loadingMore.insert(key)
        defer { if gen == generation { loadingMore.remove(key) } }
        await clearing?.value
        await prepareRecommendations()
        await runFeed(gen, label: "more recommendations", retry: { [weak self] in
            Task { await self?.moreRecommendations() }
        }) { try await feed.more() }
    }

    /// "Try again" on the empty page: the current batch's waiting picks first, else a new batch
    /// (the feed never reuses one that came to nothing).
    func retryRecommendations() async {
        clearFailure(Self.recommendationsKey)
        states[Self.recommendationsKey] = .loading
        await loadRecommendations(generate: true)
    }

    /// The person accepted the note about what goes to their AI: remember it and load.
    func acceptAIConsentAndLoad() async {
        acceptAIConsent()
        states[Self.recommendationsKey] = nil
        await loadRecommendations(generate: true)
    }

    /// Set by the app: waits for the library, so albums you already saved are skipped for free.
    @ObservationIgnored var prepareRecommendations: @MainActor () async -> Void = {}

    /// Applies a feed result even when the page that asked has gone (the feed finished the
    /// work anyway), unless the account changed meanwhile.
    private func runFeed(_ gen: Int, label: String, retry: (() -> Void)? = nil,
                         _ op: @escaping @Sendable () async throws -> RecommendationFeedState) async {
        let key = Self.recommendationsKey
        let retry = retry ?? { [weak self] in
            guard let self else { return }
            Task { await self.loadRecommendations(generate: true) }
        }
        let result: Result<RecommendationFeedState, Error>
        do { result = .success(try await op()) } catch { result = .failure(error) }
        let thin = await feed?.tasteIsThin
        guard gen == generation else { return }
        if let thin { recommendationTasteThin = thin }
        switch result {
        case .success(let s):
            recommendations = s
            states[key] = .loaded
            clearFailure(key)
        case .failure(let error):
            switch error {
            case DiscoveryError.listenBrainzMissing:
                settleNeeds(.needsListenBrainz(.missing))
            case DiscoveryError.listenBrainzUnknownUser:
                settleNeeds(.needsListenBrainz(.unknownUser))
            case DiscoveryError.listenBrainzNotReady:
                settleNeeds(.needsListenBrainz(.notReady))
            case DiscoveryError.aiNotAccepted:
                settleNeeds(.needsAIConsent)
            case DiscoveryError.partialLazy:
                // The feed saved what it found; show it, and offer to look up the rest again.
                let saved = await feed?.cached()
                guard gen == generation else { return }
                if let saved { recommendations = saved }
                states[key] = .loaded
                recordFailure(key, Self.partialError(label), retry: retry)
            case DiscoveryError.ai(let e):
                if recommendations?.list.albums.isEmpty ?? true { states[key] = .failed } else { states[key] = .loaded }
                recordFailure(key, Self.aiFailure(e), retry: retry)
            default:
                if Self.isCancellation(error) {
                    if states[key] == .loading { states[key] = recommendations == nil ? .idle : .loaded }
                    return
                }
                if recommendations?.list.albums.isEmpty ?? true { states[key] = .failed } else { states[key] = .loaded }
                recordFailure(key, Self.failure(error, label: "Recommendations"), retry: retry)
            }
        }
    }

    /// A setup state replaces the page (the old batch belonged to other settings).
    private func settleNeeds(_ state: LoadState) {
        recommendations = nil
        states[Self.recommendationsKey] = state
        clearFailure(Self.recommendationsKey)
    }

    /// Recommendations' own words for an AI failure; settings problems open Settings.
    static func aiFailure(_ error: RAIdioError) -> UserFacingError {
        let settings = { (m: String) in UserFacingError(message: m, actionTitle: "Open settings", action: .ai) }
        let retry = { (m: String) in UserFacingError(message: m, actionTitle: "Try again") }
        switch error {
        case .noKey: return settings("Add an AI key in Settings for recommendations from your AI.")
        case .noModel: return settings("Choose a model for your AI provider in Settings.")
        case .noBaseURL: return settings("Add your AI server\u{2019}s address in Settings.")
        case .keyRejected: return settings("Your AI provider didn\u{2019}t accept the key. Check it in Settings.")
        case .rateLimited: return retry("Your AI provider is busy or over its limit. Try again in a moment.")
        case .network: return retry("Couldn\u{2019}t reach your AI provider. Check your connection.")
        case .noMatches: return retry("Your AI had no new albums this time. Try again.")
        case .spotifyBusy: return retry("Spotify is busy. Try again in a moment.")
        case .spotifyNotSignedIn: return UserFacingError(SpotifyAuthError.notSignedIn)
        case .blockedSpotifyData, .tooManySteps, .providerFailed, .badResponse, .nothingToSave:
            return retry("Your AI provider couldn\u{2019}t answer. Try again.")
        }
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
                                             fromPartialLazy: @escaping (LazyAlbums) -> T? = { _ in nil },
                                             fetch: @escaping @Sendable () async throws -> T) async {
        guard spotifyReady() else { return }
        let hit = cache.load(T.self, key: key)
        // Paints the cached copy unless one is already showing (a failed or cancelled earlier try
        // leaves a non-nil state, and must not hide it).
        if let hit, states[key] != .loaded {
            apply(hit.value)
            states[key] = .loaded
        }
        guard policy.shouldFetch(cacheAge: hit?.age, ttl: ttl, lastFailure: lastFailure[key], force: force, now: now())
        else { return }
        let retry = { [weak self] in
            guard let self else { return }
            Task {
                await self.load(key, ttl: ttl, label: label, force: true, prepare: prepare, apply: apply,
                                persist: persist, partial: partial, fromPartial: fromPartial,
                                fromPartialLazy: fromPartialLazy, fetch: fetch)
            }
        }
        // Joins the running load; if that one ends cancelled, this one runs after it.
        if inFlight.contains(key) { rerun[key] = retry; return }
        let gen = generation
        inFlight.insert(key)
        var endedCancelled = false
        defer {
            if gen == generation {
                inFlight.remove(key)
                let again = rerun.removeValue(forKey: key)
                if endedCancelled { again?() }
            }
        }
        discoveryLog.debug("\(key, privacy: .public): preparing")
        await prepare()
        if gen != generation { return }
        if Task.isCancelled { endedCancelled = true; return }
        if states[key] != .loaded { states[key] = .loading }
        discoveryLog.debug("\(key, privacy: .public): fetching")
        defer { discoveryLog.debug("\(key, privacy: .public): done, state \(String(describing: self.states[key]), privacy: .public)") }
        do {
            let value = try await fetch()
            // Signed out meanwhile: the result belongs to the old account.
            guard gen == generation else { return }
            // A cancelled fetch can return a truncated list; never show or keep it.
            if Task.isCancelled { endedCancelled = true; settleCancelled(key); return }
            apply(value)
            states[key] = .loaded
            if partial(value) {
                recordFailure(key, Self.partialError(label), retry: retry)
            } else {
                persist(value)
                clearFailure(key)
            }
        } catch DiscoveryError.partial(let found) {
            guard gen == generation else { return }
            if Task.isCancelled { endedCancelled = true; settleCancelled(key); return }
            if let value = fromPartial(found) { apply(value); states[key] = .loaded }
            recordFailure(key, Self.partialError(label), retry: retry)
        } catch DiscoveryError.partialLazy(let found) {
            // Show what was found (not cached); "Try again" looks up the rest.
            guard gen == generation else { return }
            if Task.isCancelled { endedCancelled = true; settleCancelled(key); return }
            if let value = fromPartialLazy(found) { apply(value) }
            states[key] = .loaded
            recordFailure(key, Self.partialError(label), retry: retry)
        } catch {
            guard gen == generation else { return }
            if Self.isCancellation(error) { endedCancelled = true; settleCancelled(key); return }
            // The old copy beats an empty page, whatever its age (TTL only decides when to refetch).
            if states[key] != .loaded {
                if let hit { apply(hit.value); states[key] = .loaded } else { states[key] = .failed }
            }
            recordFailure(key, Self.failure(error, label: label), retry: retry)
        }
    }

    /// A lazy list (Trending Everyone, a genre page): cached as a whole, its pending picks
    /// included, so "More" works after a relaunch without asking ListenBrainz again.
    private func loadLazy(_ key: String, ttl: TimeInterval, label: String,
                          fetch: @escaping @Sendable () async throws -> LazyAlbums) async {
        await load(key, ttl: ttl, label: label,
                   apply: { (list: LazyAlbums) in
                       if !list.isEmpty || self.lazy[key] == nil { self.lazy[key] = list }
                   },
                   persist: { self.cache.store($0, key: key) },
                   fromPartialLazy: { $0 },
                   fetch: fetch)
    }

    static func partialError(_ label: String) -> UserFacingError {
        UserFacingError(message: "Couldn't load all of \(label). Check your connection.", actionTitle: "Try again")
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
}
