import CryptoKit
import Foundation

/// ListenBrainz's own collaborative-filtering picks, as albums.
public protocol CFRecommending: Sendable {
    func albums(user: String, offset: Int, count: Int) async throws -> (picks: [RecommendationPick], total: Int)
}

/// The fallback when no AI is set up: ListenBrainz's recommended recordings, turned into their
/// albums (one per release group, in ListenBrainz's rank order).
public struct ListenBrainzCF: CFRecommending {
    /// Recording MBIDs per metadata request; the service caps a request at a few dozen.
    static let metadataBatch = 50
    private let listenBrainz: ListenBrainz

    public init(listenBrainz: ListenBrainz) { self.listenBrainz = listenBrainz }

    public func albums(user: String, offset: Int, count: Int) async throws -> (picks: [RecommendationPick], total: Int) {
        let page = try await listenBrainz.cfRecommendations(user: user, count: count, offset: offset)
        var refs: [String: LBAlbumRef] = [:]
        for start in stride(from: 0, to: page.mbids.count, by: Self.metadataBatch) {
            let chunk = Array(page.mbids[start..<min(start + Self.metadataBatch, page.mbids.count)])
            refs.merge(try await listenBrainz.recordingAlbums(chunk)) { a, _ in a }
        }
        var seen = Set<String>(), picks: [RecommendationPick] = []
        for id in page.mbids {
            guard let ref = refs[id] else { continue }
            let pick = RecommendationPick(artist: ref.artist, album: ref.title, reason: nil)
            if seen.insert(ref.releaseGroupMBID ?? pick.key).inserted { picks.append(pick) }
        }
        return (picks, page.total)
    }
}

/// What decides which recommendations to show. Read fresh on every call.
public struct RecommendationInputs: Sendable, Equatable {
    public var username: String?
    public var taste: String
    public var aiConfigured: Bool
    /// Provider and model ("anthropic/claude-sonnet-5-5"): a different model is a different batch.
    public var aiIdentity: String
    public var disclosureAccepted: Bool

    public init(username: String?, taste: String, aiConfigured: Bool, aiIdentity: String, disclosureAccepted: Bool) {
        self.username = username; self.taste = taste; self.aiConfigured = aiConfigured
        self.aiIdentity = aiIdentity; self.disclosureAccepted = disclosureAccepted
    }

    var user: String? {
        let u = username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return u.isEmpty ? nil : u
    }

    var typed: String { taste.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Stable across launches (unlike `hashValue`). Accepting the disclosure doesn't change it.
    public var fingerprint: String {
        let text = ["v1", user?.lowercased() ?? "", typed, aiConfigured ? "ai" : "no-ai", aiIdentity]
            .joined(separator: "\u{1F}")
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

public enum RecommendationSource: String, Codable, Sendable { case ai, listenBrainz }

public struct RecommendationFeedState: Codable, Sendable, Equatable {
    public var fingerprint: String
    public var source: RecommendationSource
    public var createdAt: Date
    /// Every raw pick in this batch (all pages so far), in order.
    public var picks: [RecommendationPick]
    public var list: LazyAlbums
    /// The next ListenBrainz page to ask for (fallback only).
    public var cfOffset: Int
    public var cfTotal: Int?

    public init(fingerprint: String, source: RecommendationSource, createdAt: Date, picks: [RecommendationPick],
                list: LazyAlbums, cfOffset: Int = 0, cfTotal: Int? = nil) {
        self.fingerprint = fingerprint; self.source = source; self.createdAt = createdAt
        self.picks = picks; self.list = list; self.cfOffset = cfOffset; self.cfTotal = cfTotal
    }

    /// Every pick was looked up and none could be shown (not found on Spotify, or already saved):
    /// nothing to show and nothing left to look up.
    public var isUsedUpEmpty: Bool { list.albums.isEmpty && list.pending.isEmpty }

    /// More picks wait to be looked up, or another batch can be asked for.
    public var canLoadMore: Bool {
        if list.canLoadMore { return true }
        switch source {
        case .ai: return true
        case .listenBrainz: return cfOffset < (cfTotal ?? 0)
        }
    }

    /// The model's reason for a shown album (hover text). Matched locally on normalized names.
    public func reason(for album: Album) -> String? {
        let keys = Set(album.artists.map { RecommendationPick(artist: $0.name, album: album.name, reason: nil).key })
        return picks.first { keys.contains($0.key) }?.reason
    }
}

/// The Recommendations page. A batch (50 AI picks, or a page of ListenBrainz's own) is kept on disk
/// and reused for 24 hours; picks are looked up on Spotify 20 at a time, library albums free.
/// The AI's earlier raw picks (up to 500) are remembered so later batches don't repeat them.
public actor RecommendationFeed {
    public static let batchSize = 50, pageSize = 20, cfPageSize = 100, historyCap = 500, excludeSent = 300
    public static let ttl: TimeInterval = 86_400

    private struct Stored: Codable {
        var state: RecommendationFeedState?
        var history: [RecommendationPick]
    }

    private enum Route {
        case ai(any AlbumRecommending, user: String?, typed: String)
        case listenBrainz(user: String)
    }

    private let fileURL: URL
    private let taste: any TasteProviding
    private let agent: @Sendable () -> (any AlbumRecommending)?
    private let cf: any CFRecommending
    private let lazy: LazyResolver
    private let library: @Sendable () async -> LibrarySnapshot
    private let inputs: @Sendable () -> RecommendationInputs
    private let requestGuard: RAIdioRequestGuard
    private let now: @Sendable () -> Date
    /// False while Spotify isn't signed in: no batch is bought (the AI's picks could never be
    /// found on Spotify), and load and more fail with the sign-in error.
    private let spotifySignedIn: @Sendable () -> Bool

    private var state: RecommendationFeedState?
    /// Every raw AI pick, oldest first, at most 500. Sent back (the last 300) as "already suggested".
    private(set) var history: [RecommendationPick]
    private var running: Task<RecommendationFeedState, Error>?
    /// Bumped by `clear()`: work that started before a sign-out never writes after it.
    private var generation = 0
    /// Whether the last taste profile sent to the AI had little to go on (no typed taste, no
    /// ListenBrainz top artists or albums). Nil until an AI batch is asked for this launch.
    public private(set) var tasteIsThin: Bool?

    public init(fileURL: URL, taste: any TasteProviding, agent: @escaping @Sendable () -> (any AlbumRecommending)?,
                cf: any CFRecommending, lazy: LazyResolver, library: @escaping @Sendable () async -> LibrarySnapshot,
                inputs: @escaping @Sendable () -> RecommendationInputs, requestGuard: RAIdioRequestGuard,
                now: @escaping @Sendable () -> Date = { Date() },
                spotifySignedIn: @escaping @Sendable () -> Bool = { true }) {
        self.spotifySignedIn = spotifySignedIn
        self.fileURL = fileURL; self.taste = taste; self.agent = agent; self.cf = cf; self.lazy = lazy
        self.library = library; self.inputs = inputs; self.requestGuard = requestGuard; self.now = now
        let stored = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        state = stored?.state
        history = stored?.history ?? []
        // The model's own earlier words may be sent again after a relaunch, even where Spotify
        // spells the same album alike.
        for pick in history + (state?.picks ?? []) { requestGuard.allow(pick.line) }
    }

    /// The last batch for the current settings, from disk only (Home): no request of any kind.
    public func cached() -> RecommendationFeedState? {
        guard let state, state.fingerprint == inputs().fingerprint else { return nil }
        return state
    }

    /// The current batch, or a new one when there is none, it is 24 hours old, the settings changed,
    /// it is used up with nothing shown (`isUsedUpEmpty`), or `force`. Resolves the first page of 20.
    public func load(force: Bool) async throws -> RecommendationFeedState {
        guard spotifySignedIn() else { throw SpotifyAuthError.notSignedIn }
        return try await coalesced { feed in try await feed.performLoad(force: force) }
    }

    /// The next 20; when none are waiting, the next batch (AI with the exclusion list, or the next
    /// ListenBrainz page).
    public func more() async throws -> RecommendationFeedState {
        guard spotifySignedIn() else { throw SpotifyAuthError.notSignedIn }
        return try await coalesced { feed in try await feed.performMore() }
    }

    /// Sign-out: forget the batch and the history.
    public func clear() {
        generation += 1
        running?.cancel()
        running = nil
        state = nil
        history = []
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: Steps

    /// One load or more at a time: a second click waits for the first instead of buying a second batch.
    private func coalesced(_ op: @escaping @Sendable (RecommendationFeed) async throws -> RecommendationFeedState)
        async throws -> RecommendationFeedState {
        if let running { return try await running.value }
        let task = Task { try await op(self) }
        running = task
        defer { if running == task { running = nil } }
        return try await task.value
    }

    private func performLoad(force: Bool) async throws -> RecommendationFeedState {
        let gen = generation
        let inp = inputs()
        let route = try route(inp)
        if !force, let s = state, s.fingerprint == inp.fingerprint {
            let age = now().timeIntervalSince(s.createdAt)
            if age >= 0, age < Self.ttl {
                // Nothing shown yet (the quota was spent last time): show the first page now.
                if s.list.albums.isEmpty, s.list.canLoadMore { return try await resolvePage() }
                if !s.isUsedUpEmpty { return s }
                // Used up with nothing shown: reusing it would leave the page empty for a day.
                // ListenBrainz's next page if it has one; its first page again would find the same.
                if case .listenBrainz = route, s.source == .listenBrainz {
                    return s.canLoadMore ? try await performMore() : s
                }
                // An AI batch falls through to a new one (quota check first).
            }
        }
        // A new batch that couldn't be looked up would cost an AI call (or a ListenBrainz page)
        // and replace the batch on disk with nothing shown: keep the stored one until the quota is back.
        if let blocked = lazy.quotaBlocked() { throw blocked }
        let fp = inp.fingerprint
        switch route {
        case .ai(let agent, let user, let typed):
            let picks = try await askAgent(agent, user: user, typed: typed, generation: gen)
            commit(RecommendationFeedState(fingerprint: fp, source: .ai, createdAt: now(), picks: picks,
                                           list: LazyAlbums(pending: picks.map(\.external))))
        case .listenBrainz(let user):
            let page = try await cf.albums(user: user, offset: 0, count: Self.cfPageSize)
            try check(gen)
            let picks = Self.unique(page.picks, after: [])
            // Never a stored batch with nothing in it: ListenBrainz has no picks for this account yet.
            guard !picks.isEmpty else { throw DiscoveryError.listenBrainzNotReady }
            commit(RecommendationFeedState(fingerprint: fp, source: .listenBrainz, createdAt: now(), picks: picks,
                                           list: LazyAlbums(pending: picks.map(\.external)),
                                           cfOffset: page.picks.isEmpty ? page.total : Self.cfPageSize, cfTotal: page.total))
        }
        return try await resolvePage()
    }

    private func performMore() async throws -> RecommendationFeedState {
        let gen = generation
        let inp = inputs()
        let route = try route(inp)
        guard var s = state, s.fingerprint == inp.fingerprint else { return try await performLoad(force: false) }
        if s.list.canLoadMore { return try await resolvePage() }
        guard s.canLoadMore else { return s }
        if let blocked = lazy.quotaBlocked() { throw blocked }
        switch route {
        case .ai(let agent, let user, let typed):
            let picks = try await askAgent(agent, user: user, typed: typed, generation: gen)
            s.picks = Array((s.picks + picks).suffix(Self.historyCap))
            s.list.pending += picks.map(\.external)
        case .listenBrainz(let user):
            let page = try await cf.albums(user: user, offset: s.cfOffset, count: Self.cfPageSize)
            try check(gen)
            let picks = Self.unique(page.picks, after: s.picks)
            // An empty page is the end, whatever the total said.
            s.cfOffset = page.picks.isEmpty ? max(page.total, s.cfOffset) : s.cfOffset + Self.cfPageSize
            s.cfTotal = page.picks.isEmpty ? s.cfOffset : page.total
            s.picks += picks
            s.list.pending += picks.map(\.external)
        }
        commit(s)
        return try await resolvePage()
    }

    /// Which recommendations the settings allow, checked before anything is sent.
    private func route(_ inp: RecommendationInputs) throws -> Route {
        if inp.aiConfigured {
            guard inp.disclosureAccepted else { throw DiscoveryError.aiNotAccepted }
            if inp.user != nil || !inp.typed.isEmpty {
                guard let agent = agent() else { throw DiscoveryError.ai(.noKey) }
                return .ai(agent, user: inp.user, typed: inp.typed)
            }
        }
        if let user = inp.user { return .listenBrainz(user: user) }
        throw DiscoveryError.listenBrainzMissing
    }

    /// A new AI batch. Its raw picks join the history (and the file) before anything is looked up,
    /// so a failed lookup never costs a second AI call.
    private func askAgent(_ agent: any AlbumRecommending, user: String?, typed: String,
                          generation gen: Int) async throws -> [RecommendationPick] {
        let profile = try await taste.profile(username: user, typed: typed)
        tasteIsThin = profile.isThin
        let exclude = Array(history.suffix(Self.excludeSent))
        let raw: [RecommendationPick]
        do {
            raw = try await agent.recommend(profile: profile, exclude: exclude, count: Self.batchSize)
        } catch let e as RAIdioError {
            throw DiscoveryError.ai(e)
        }
        try check(gen)
        // Repeats of earlier suggestions are dropped here, on this Mac; the model is never told.
        let picks = Self.unique(raw, after: history)
        // Nothing new is an error to show, never a silent empty page kept for 24 hours.
        guard !picks.isEmpty else { throw DiscoveryError.ai(.noMatches) }
        history = Array((history + picks).suffix(Self.historyCap))
        return picks
    }

    /// Looks up the next page of 20 and saves the result, partial or not.
    private func resolvePage() async throws -> RecommendationFeedState {
        let gen = generation
        guard let start = state else { throw DiscoveryError.listenBrainzMissing }
        let filter = LibraryFilter(await library())
        // A sign-out during the library read: send no searches for the old account.
        try check(gen)
        try Task.checkCancellation()
        do {
            let list = try await lazy.next(start.list, count: Self.pageSize, filter: filter)
            return update(start, list)
        } catch DiscoveryError.partialLazy(let list) {
            _ = update(start, list)
            throw DiscoveryError.partialLazy(list)
        }
    }

    /// Stores a resolved list, unless the batch changed meanwhile (cleared, or replaced).
    private func update(_ start: RecommendationFeedState, _ list: LazyAlbums) -> RecommendationFeedState {
        var s = start
        s.list = list
        let added = list.albums.dropFirst(start.list.albums.count)
        // Spotify's spellings join the guard, as rAIdio does with the songs it resolves.
        requestGuard.addSpotifyNames(added.flatMap { [$0.name] + $0.artists.map(\.name) })
        guard state?.createdAt == start.createdAt, state?.fingerprint == start.fingerprint else { return s }
        commit(s)
        return s
    }

    /// Throws when `clear()` ran during an await, so nothing from before it is written back.
    private func check(_ gen: Int) throws {
        if gen != generation { throw CancellationError() }
    }

    private func commit(_ s: RecommendationFeedState) {
        state = s
        guard let data = try? JSONEncoder().encode(Stored(state: s, history: history)) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func unique(_ picks: [RecommendationPick], after earlier: [RecommendationPick]) -> [RecommendationPick] {
        var seen = Set(earlier.map(\.key))
        return picks.filter { seen.insert($0.key).inserted }
    }
}
