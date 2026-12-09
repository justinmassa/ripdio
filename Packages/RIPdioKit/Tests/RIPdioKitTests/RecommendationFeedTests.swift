import Foundation
import Testing
@testable import RIPdioKit

// MARK: Fakes

final class FakeTaste: TasteProviding, @unchecked Sendable {
    let calls = LockedBox(0)
    let error: (any Error & Sendable)?
    init(error: (any Error & Sendable)? = nil) { self.error = error }
    func profile(username: String?, typed: String) async throws -> TasteProfile {
        calls.mutate { $0 += 1 }
        if let error { throw error }
        return TasteProfile(recent: username.map { ["\($0) – Listened Album"] } ?? [], topArtistsMonth: [],
                            topArtistsAllTime: [], topAlbumsYear: [], topAlbumsAllTime: [], typed: typed)
    }
}

/// Batch k (1-based) answers picks 50(k-1)+1 ... 50k unless `script` says otherwise.
final class FakeAgent: AlbumRecommending, @unchecked Sendable {
    let calls = LockedBox<[(exclude: [RecommendationPick], count: Int)]>([])
    let script: @Sendable (Int) throws -> [RecommendationPick]
    let delay: Duration
    init(delay: Duration = .zero,
         _ script: @escaping @Sendable (Int) throws -> [RecommendationPick] = { RecTestData.picks(50, from: ($0 - 1) * 50 + 1) }) {
        self.script = script; self.delay = delay
    }
    func recommend(profile: TasteProfile, exclude: [RecommendationPick], count: Int) async throws -> [RecommendationPick] {
        var n = 0
        calls.mutate { $0.append((exclude, count)); n = $0.count }
        if delay > .zero { try? await Task.sleep(for: delay) }
        return try script(n)
    }
}

final class FakeCF: CFRecommending, @unchecked Sendable {
    let calls = LockedBox<[Int]>([])
    let script: @Sendable (Int) throws -> (picks: [RecommendationPick], total: Int)
    init(_ script: @escaping @Sendable (Int) throws -> (picks: [RecommendationPick], total: Int) = { offset in
        (RecTestData.picks(30, from: offset + 1).map { RecommendationPick(artist: $0.artist, album: $0.album, reason: nil) }, 150)
    }) { self.script = script }
    func albums(user: String, offset: Int, count: Int) async throws -> (picks: [RecommendationPick], total: Int) {
        calls.mutate { $0.append(offset) }
        #expect(count == RecommendationFeed.cfPageSize)
        return try script(offset)
    }
}

/// Resolves "Artist i|Album i" to a Spotify album, with overrides; records every lookup (each is a search).
final class FakeAlbumResolver: AlbumResolving, @unchecked Sendable {
    let looked = LockedBox<[String]>([])
    let overrides: [String: Album]
    let failing: Set<String>
    init(overrides: [String: Album] = [:], failing: Set<String> = []) { self.overrides = overrides; self.failing = failing }
    func resolve(_ list: [ExternalAlbum], missTTL: TimeInterval?) async -> [AlbumResolution] {
        list.map { e in
            let key = "\(e.artist)|\(e.title)"
            looked.mutate { $0.append(key) }
            #expect(e.upc == nil)
            if failing.contains(key) { return .failed }
            if let a = overrides[key] { return .found(a) }
            return .found(Make.album("id-\(e.artist)-\(e.title)".replacingOccurrences(of: " ", with: "_"), e.title, artist: e.artist))
        }
    }
}

struct FeedRig {
    let dir: URL
    let clock = Clock()
    let inputs: LockedBox<RecommendationInputs>
    let taste: FakeTaste
    let agent: (any AlbumRecommending)?
    let cf: FakeCF
    let resolver: FakeAlbumResolver
    let library: LockedBox<LibrarySnapshot>
    let quota = LockedBox<Date?>(nil)
    let requestGuard: RAIdioRequestGuard

    static let aiInputs = RecommendationInputs(username: "rob", taste: "late night", aiConfigured: true,
                                               aiIdentity: "anthropic/claude-sonnet-5-5", disclosureAccepted: true)
    static let lbInputs = RecommendationInputs(username: "rob", taste: "", aiConfigured: false, aiIdentity: "",
                                               disclosureAccepted: false)

    init(dir: URL? = nil, inputs: RecommendationInputs = Self.aiInputs, taste: FakeTaste = FakeTaste(),
         agent: (any AlbumRecommending)? = FakeAgent(), cf: FakeCF = FakeCF(), resolver: FakeAlbumResolver = FakeAlbumResolver(),
         library: LibrarySnapshot = LibrarySnapshot(), requestGuard: RAIdioRequestGuard = RAIdioRequestGuard()) {
        self.dir = dir ?? FileManager.default.temporaryDirectory.appendingPathComponent("feed-\(UUID().uuidString)", isDirectory: true)
        self.inputs = LockedBox(inputs)
        self.taste = taste; self.agent = agent; self.cf = cf; self.resolver = resolver
        self.library = LockedBox(library); self.requestGuard = requestGuard
    }

    var fileURL: URL { dir.appendingPathComponent("recommendations-feed.json") }
    var fakeAgent: FakeAgent { agent as! FakeAgent }

    func feed(requestGuard: RAIdioRequestGuard? = nil,
              spotifySignedIn: @escaping @Sendable () -> Bool = { true }) -> RecommendationFeed {
        let clock = clock, inputs = inputs, agent = agent, library = library, quota = quota
        return RecommendationFeed(
            fileURL: fileURL, taste: taste, agent: { agent }, cf: cf,
            lazy: LazyResolver(resolver: resolver, quotaBlockedUntil: { quota.value }, now: { clock.now }),
            library: { library.value }, inputs: { inputs.value },
            requestGuard: requestGuard ?? self.requestGuard, now: { clock.now },
            spotifySignedIn: spotifySignedIn)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: dir) }
}

@Suite struct RecommendationFeedTests {
    typealias R = RecTestData

    @Test func constants() {
        #expect(RecommendationFeed.batchSize == 50)
        #expect(RecommendationFeed.pageSize == 20)
        #expect(RecommendationFeed.cfPageSize == 100)
        #expect(RecommendationFeed.historyCap == 500)
        #expect(RecommendationFeed.excludeSent == 300)
        #expect(RecommendationFeed.ttl == 86_400)
    }

    // MARK: Spotify searches

    @Test func firstLoadResolvesOnly20() async throws {
        let rig = FeedRig()
        let s = try await rig.feed().load(force: false)
        #expect(rig.resolver.looked.value.count == 20)
        #expect(s.list.albums.count == 20)
        #expect(s.list.pending.count == 30)
        #expect(s.picks.count == 50)
        #expect(s.source == .ai)
        #expect(s.canLoadMore)
        #expect(rig.fakeAgent.calls.value.map(\.count) == [50])
        #expect(s.reason(for: s.list.albums[0]) == "Reason 1")
        rig.cleanUp()
    }

    @Test func libraryOwnedPicksCostNoSearch() async throws {
        let owned = (1...5).map { Make.album("saved\($0)", "Album \($0)", artist: "Artist \($0)") }
        let rig = FeedRig(library: LibrarySnapshot(savedAlbums: owned))
        let s = try await rig.feed().load(force: false)
        #expect(rig.resolver.looked.value.count == 20)
        #expect(!rig.resolver.looked.value.contains("Artist 1|Album 1"))
        #expect(rig.resolver.looked.value.first == "Artist 6|Album 6")
        #expect(s.list.albums.count == 20)
        #expect(s.list.pending.count == 25)
        rig.cleanUp()
    }

    @Test func moreResolvesNext20ThenAsksNextBatch() async throws {
        let rig = FeedRig()
        let feed = rig.feed()
        _ = try await feed.load(force: false)
        var s = try await feed.more()
        #expect(rig.resolver.looked.value.count == 40)
        #expect(s.list.albums.count == 40)
        s = try await feed.more()
        #expect(rig.resolver.looked.value.count == 50)
        #expect(s.list.pending.isEmpty)
        #expect(rig.fakeAgent.calls.value.count == 1)
        s = try await feed.more()
        let calls = rig.fakeAgent.calls.value
        #expect(calls.count == 2)
        #expect(calls[1].exclude.count == 50)
        #expect(calls[1].exclude == R.picks(50))
        #expect(calls[1].count == 50)
        #expect(rig.resolver.looked.value.count == 70)
        #expect(s.list.albums.count == 70)
        #expect(s.picks.count == 100)
        rig.cleanUp()
    }

    @Test func quotaBlockedSendsNoSearch() async throws {
        let rig = FeedRig()
        rig.quota.mutate { $0 = rig.clock.now.addingTimeInterval(3600) }
        let feed = rig.feed()
        await #expect(throws: SpotifyError.rateLimited(retryAfter: 3600, quotaExceeded: true)) {
            _ = try await feed.load(force: false)
        }
        #expect(rig.resolver.looked.value.isEmpty)
        await #expect(throws: SpotifyError.self) { _ = try await feed.more() }
        #expect(rig.resolver.looked.value.isEmpty)
        // No AI batch is bought while its picks couldn't be looked up.
        #expect(rig.fakeAgent.calls.value.isEmpty)
        rig.quota.mutate { $0 = nil }
        let s = try await rig.feed().load(force: false)
        #expect(rig.fakeAgent.calls.value.count == 1)
        #expect(s.list.albums.count == 20)
        rig.cleanUp()
    }

    /// I1: a stale AI batch is kept, and no AI call bought, while the quota is spent.
    @Test func staleBatchKeptAndNoAICallWhileQuotaBlocked() async throws {
        let rig = FeedRig()
        let feed = rig.feed()
        let before = try await feed.load(force: false)
        let file = try Data(contentsOf: rig.fileURL)
        rig.clock.advance(days: 1.01)
        rig.quota.mutate { $0 = rig.clock.now.addingTimeInterval(600) }
        await #expect(throws: SpotifyError.rateLimited(retryAfter: 600, quotaExceeded: true)) {
            _ = try await feed.load(force: false)
        }
        #expect(rig.fakeAgent.calls.value.count == 1)
        #expect(rig.taste.calls.value == 1)
        #expect(rig.resolver.looked.value.count == 20)
        #expect(await feed.cached() == before)
        #expect(await feed.history == before.picks)
        #expect(try Data(contentsOf: rig.fileURL) == file)
        rig.cleanUp()
    }

    /// I1: with every pick shown, more() doesn't buy the next AI batch while the quota is spent.
    @Test func usedUpBatchBuysNoAICallWhileQuotaBlocked() async throws {
        let rig = FeedRig(agent: FakeAgent { n in R.picks(10, from: (n - 1) * 10 + 1) })
        let feed = rig.feed()
        let before = try await feed.load(force: false)
        #expect(before.list.pending.isEmpty)
        rig.quota.mutate { $0 = rig.clock.now.addingTimeInterval(60) }
        await #expect(throws: SpotifyError.rateLimited(retryAfter: 60, quotaExceeded: true)) {
            _ = try await feed.more()
        }
        #expect(rig.fakeAgent.calls.value.count == 1)
        #expect(await feed.cached() == before)
        rig.cleanUp()
    }

    /// I1: the ListenBrainz fallback asks for no new page while the quota is spent.
    @Test func staleFallbackAsksNoPageWhileQuotaBlocked() async throws {
        let rig = FeedRig(inputs: FeedRig.lbInputs)
        let feed = rig.feed()
        let before = try await feed.load(force: false)
        rig.clock.advance(days: 1.01)
        rig.quota.mutate { $0 = rig.clock.now.addingTimeInterval(60) }
        await #expect(throws: SpotifyError.self) { _ = try await feed.load(force: false) }
        #expect(rig.cf.calls.value == [0])
        #expect(await feed.cached() == before)
        rig.cleanUp()
    }

    /// I5: a sign-out while the library is being read sends no Spotify searches.
    @Test func clearDuringLibraryReadSendsNoSearch() async throws {
        let rig = FeedRig()
        let (entered, enteredC) = AsyncStream<Void>.makeStream()
        let (release, releaseC) = AsyncStream<Void>.makeStream()
        let clock = rig.clock, inputs = rig.inputs, agent = rig.agent
        let feed = RecommendationFeed(
            fileURL: rig.fileURL, taste: rig.taste, agent: { agent }, cf: rig.cf,
            lazy: LazyResolver(resolver: rig.resolver, quotaBlockedUntil: { nil }, now: { clock.now }),
            library: {
                enteredC.yield()
                for await _ in release { break }
                return LibrarySnapshot()
            },
            inputs: { inputs.value }, requestGuard: rig.requestGuard, now: { clock.now })
        let pending = Task { try await feed.load(force: false) }
        for await _ in entered { break }
        await feed.clear()
        releaseC.yield()
        releaseC.finish()
        _ = try? await pending.value
        #expect(rig.resolver.looked.value.isEmpty)
        #expect(await feed.cached() == nil)
        #expect(!FileManager.default.fileExists(atPath: rig.fileURL.path))
        rig.cleanUp()
    }

    @Test func partialFailureKeepsListAndRethrows() async throws {
        let rig = FeedRig(resolver: FakeAlbumResolver(failing: ["Artist 2|Album 2"]))
        let feed = rig.feed()
        do {
            _ = try await feed.load(force: false)
            Issue.record("expected partialLazy")
        } catch DiscoveryError.partialLazy(let list) {
            #expect(list.albums.count == 19)
            #expect(list.pending.first == ExternalAlbum(artist: "Artist 2", title: "Album 2", releaseDate: nil, upc: nil))
        }
        #expect(await feed.cached()?.list.albums.count == 19)
        rig.cleanUp()
    }

    // MARK: Batches

    @Test func batchReusedWithin24h() async throws {
        let rig = FeedRig()
        _ = try await rig.feed().load(force: false)
        rig.clock.advance(days: 0.95)
        let s = try await rig.feed().load(force: false)
        #expect(rig.fakeAgent.calls.value.count == 1)
        #expect(rig.taste.calls.value == 1)
        #expect(rig.resolver.looked.value.count == 20)
        #expect(s.list.albums.count == 20)
        rig.cleanUp()
    }

    @Test func newBatchAfter24h() async throws {
        let rig = FeedRig()
        let feed = rig.feed()
        _ = try await feed.load(force: false)
        rig.clock.advance(days: 1.01)
        let s = try await feed.load(force: false)
        #expect(rig.fakeAgent.calls.value.count == 2)
        #expect(rig.fakeAgent.calls.value[1].exclude.count == 50)
        #expect(s.picks == R.picks(50, from: 51))
        #expect(s.createdAt == rig.clock.now)
        rig.cleanUp()
    }

    @Test func forceStartsNewBatch() async throws {
        let rig = FeedRig()
        let feed = rig.feed()
        _ = try await feed.load(force: false)
        _ = try await feed.load(force: true)
        #expect(rig.fakeAgent.calls.value.count == 2)
        rig.cleanUp()
    }

    @Test func fingerprintChangeStartsNewBatch() async throws {
        let rig = FeedRig()
        let feed = rig.feed()
        _ = try await feed.load(force: false)
        rig.inputs.mutate { $0.taste = "sunny mornings" }
        #expect(await feed.cached() == nil)
        _ = try await feed.load(force: false)
        #expect(rig.fakeAgent.calls.value.count == 2)
        var a = FeedRig.aiInputs, b = a
        b.aiIdentity = "openai/gpt"
        #expect(a.fingerprint != b.fingerprint)
        a.disclosureAccepted = false
        #expect(a.fingerprint == FeedRig.aiInputs.fingerprint)
        #expect(FeedRig.aiInputs.fingerprint == FeedRig.aiInputs.fingerprint)
        rig.cleanUp()
    }

    @Test func picksAlreadySuggestedAreDroppedLocally() async throws {
        // The model repeats two earlier picks; they are not shown again and not looked up again.
        let agent = FakeAgent { n in n == 1 ? R.picks(50) : R.picks(2) + R.picks(48, from: 51) }
        let rig = FeedRig(agent: agent)
        let feed = rig.feed()
        _ = try await feed.load(force: false)
        let s = try await feed.load(force: true)
        #expect(s.picks == R.picks(48, from: 51))
        #expect(await feed.history.count == 98)
        rig.cleanUp()
    }

    @Test func historyCappedAt500() async throws {
        let rig = FeedRig()
        let feed = rig.feed()
        for _ in 0..<11 { _ = try await feed.load(force: true) }
        let history = await feed.history
        #expect(history.count == 500)
        #expect(history.first == R.picks(1, from: 51)[0])
        #expect(history.last == R.picks(1, from: 550)[0])
        // And on disk.
        #expect(await rig.feed().history.count == 500)
        rig.cleanUp()
    }

    @Test func excludeSentCappedAt300() async throws {
        let rig = FeedRig()
        let feed = rig.feed()
        for _ in 0..<8 { _ = try await feed.load(force: true) }
        let last = try #require(rig.fakeAgent.calls.value.last)
        #expect(last.exclude.count == 300)
        // The most recent 300: picks 51 ... 350.
        #expect(last.exclude.first == R.picks(1, from: 51)[0])
        #expect(last.exclude.last == R.picks(1, from: 350)[0])
        rig.cleanUp()
    }

    @Test func concurrentLoadsBuyOneBatch() async throws {
        let rig = FeedRig(agent: FakeAgent(delay: .milliseconds(50)))
        let feed = rig.feed()
        async let a = feed.load(force: false)
        async let b = feed.load(force: false)
        _ = try await (a, b)
        #expect(rig.fakeAgent.calls.value.count == 1)
        rig.cleanUp()
    }

    @Test func concurrentMoreBuysOneBatch() async throws {
        let rig = FeedRig(agent: FakeAgent(delay: .milliseconds(50)) { n in R.picks(10, from: (n - 1) * 10 + 1) })
        let feed = rig.feed()
        _ = try await feed.load(force: false)
        #expect(rig.fakeAgent.calls.value.count == 1)
        // All ten resolved, nothing pending: the next more() asks for a batch. Two clicks, one batch.
        async let a = feed.more()
        async let b = feed.more()
        _ = try await (a, b)
        #expect(rig.fakeAgent.calls.value.count == 2)
        rig.cleanUp()
    }

    @Test func clearDuringLoadWritesNothing() async throws {
        let rig = FeedRig(agent: FakeAgent(delay: .milliseconds(100)))
        let feed = rig.feed()
        let pending = Task { try await feed.load(force: false) }
        try await Task.sleep(for: .milliseconds(20))
        await feed.clear()
        _ = try? await pending.value
        #expect(!FileManager.default.fileExists(atPath: rig.fileURL.path))
        #expect(await feed.cached() == nil)
        #expect(await feed.history.isEmpty)
        #expect(rig.resolver.looked.value.isEmpty)
        rig.cleanUp()
    }

    @Test func batchWithNothingNewIsAnError() async throws {
        let rig = FeedRig(agent: FakeAgent { _ in R.picks(50) })
        let feed = rig.feed()
        _ = try await feed.load(force: false)
        await #expect(throws: DiscoveryError.ai(.noMatches)) { _ = try await feed.load(force: true) }
        // The old batch stays.
        #expect(await feed.cached()?.picks == R.picks(50))
        rig.cleanUp()
    }

    @Test func nonLatinPicksKeepDistinctKeys() {
        let a = RecommendationPick(artist: "坂本龍一", album: "音楽図鑑", reason: nil)
        let b = RecommendationPick(artist: "細野晴臣", album: "泰安洋行", reason: nil)
        let c = RecommendationPick(artist: "!!!", album: "???", reason: nil)
        let d = RecommendationPick(artist: "!!!", album: "...", reason: nil)
        #expect(Set([a.key, b.key, c.key, d.key]).count == 4)
        #expect(a.key != "|")
    }

    // MARK: Policy III.14

    @Test func excludeListIsRawModelText() async throws {
        let seen = LockedBox<[String]>([])
        let g = RAIdioRequestGuard(observer: { body in seen.mutate { $0.append(String(decoding: body, as: UTF8.self)) } })
        let corpus = LockedBox<Set<String>>([])
        let batches = LockedBox(0)
        // One provider per batch: the first batch (and its one follow-up) answers Kid A only.
        let agent = RecommendationAgent(makeProvider: { checker in
            var n = 0
            batches.mutate { $0 += 1; n = $0 }
            let k = n
            return RecordingLLM(checker) { _ in
                k == 1 ? R.submit([RecommendationPick(artist: "Radiohead", album: "Kid A", reason: "Cold and lovely")])
                    : R.submit(R.picks(20))
            }
        }, requestGuard: g, spotifyNames: { corpus.value })
        // Spotify spells it differently; that spelling joins the Spotify corpus.
        let kidA = Make.album("kida", "KID A", artist: "Radiohead")
        let rig = FeedRig(agent: agent, resolver: FakeAlbumResolver(overrides: ["Radiohead|Kid A": kidA]), requestGuard: g)
        let feed = rig.feed()
        let s1 = try await feed.load(force: false)
        #expect(s1.list.albums == [kidA])
        #expect(!s1.list.canLoadMore)
        corpus.mutate { $0.formUnion(["KID A", "Radiohead"]) }
        _ = try await feed.more()
        // Batch one: the request and its follow-up for the rest; batch two: one request.
        #expect(seen.value.count == 3)
        let second = seen.value[2]
        #expect(second.contains("Radiohead – Kid A"))
        #expect(!second.contains("KID A"))
        // The model's reason is not part of the exclusion list.
        #expect(!second.contains("Cold and lovely"))
        rig.cleanUp()
    }

    @Test func libraryNeverSent() async throws {
        let seen = LockedBox<[String]>([])
        let g = RAIdioRequestGuard(observer: { body in seen.mutate { $0.append(String(decoding: body, as: UTF8.self)) } })
        let batch = LockedBox(0)
        let agent = RecommendationAgent(makeProvider: { RecordingLLM($0) { _ in
            var k = 0
            batch.mutate { $0 += 1; k = $0 }
            return R.submit(R.picks(50, from: (k - 1) * 50 + 1))
        } }, requestGuard: g, spotifyNames: { ["Hidden Gem", "Secret Band"] })
        let library = LibrarySnapshot(savedAlbums: [Make.album("hg", "Hidden Gem", artist: "Secret Band")])
        let rig = FeedRig(agent: agent, library: library, requestGuard: g)
        let feed = rig.feed()
        _ = try await feed.load(force: false)
        _ = try await feed.load(force: true)
        #expect(seen.value.count == 2)
        for body in seen.value {
            #expect(!body.contains("Hidden Gem"))
            #expect(!body.contains("Secret Band"))
        }
        rig.cleanUp()
    }

    @Test func moreAfterRelaunchNotBlocked() async throws {
        let first = FeedRig(agent: RecommendationAgent(makeProvider: { RecordingLLM($0) { _ in
            R.submit([RecommendationPick(artist: "Radiohead", album: "Kid A", reason: "Cold and lovely")])
        } }, requestGuard: RAIdioRequestGuard(), spotifyNames: { [] }),
            resolver: FakeAlbumResolver(overrides: ["Radiohead|Kid A": Make.album("kida", "Kid A", artist: "Radiohead")]))
        let s1 = try await first.feed().load(force: false)
        #expect(s1.list.albums.map(\.id) == ["kida"])

        // Relaunch: a fresh guard whose corpus already holds Spotify's names for the earlier pick.
        let g = RAIdioRequestGuard()
        g.addSpotifyNames(["Kid A", "Radiohead"])
        let agent = RecommendationAgent(makeProvider: { checker in
            RecordingLLM(checker) { _ in R.submit(R.picks(3)) }
        }, requestGuard: g, spotifyNames: { ["Kid A", "Radiohead"] })
        let relaunched = FeedRig(dir: first.dir, agent: agent, resolver: first.resolver, requestGuard: g)
        let feed = relaunched.feed()
        // Opening the feed allowed the stored pick's own text.
        try g.check(Data(#"{"x":"Radiohead – Kid A"}"#.utf8))
        // Resolved albums survived the write and read.
        #expect(await feed.cached()?.list.albums.map(\.id) == ["kida"])
        let s = try await feed.more()
        #expect(s.picks.count == 4)
        #expect(await feed.history.count == 4)
        first.cleanUp()
    }

    // MARK: Which path

    @Test func noUsernameNoAIMissing() async throws {
        let rig = FeedRig(inputs: RecommendationInputs(username: nil, taste: "jazz", aiConfigured: false, aiIdentity: "",
                                                       disclosureAccepted: false))
        await #expect(throws: DiscoveryError.listenBrainzMissing) { _ = try await rig.feed().load(force: false) }
        rig.inputs.mutate { $0.username = "  " }
        await #expect(throws: DiscoveryError.listenBrainzMissing) { _ = try await rig.feed().more() }
        #expect(rig.fakeAgent.calls.value.isEmpty && rig.cf.calls.value.isEmpty)
    }

    @Test func aiNotAccepted() async throws {
        var inputs = FeedRig.aiInputs
        inputs.disclosureAccepted = false
        let rig = FeedRig(inputs: inputs)
        await #expect(throws: DiscoveryError.aiNotAccepted) { _ = try await rig.feed().load(force: false) }
        #expect(rig.fakeAgent.calls.value.isEmpty && rig.cf.calls.value.isEmpty && rig.taste.calls.value == 0)
    }

    @Test func aiWithTypedTasteOnly() async throws {
        let rig = FeedRig(inputs: RecommendationInputs(username: nil, taste: "jazz", aiConfigured: true, aiIdentity: "x",
                                                       disclosureAccepted: true))
        let s = try await rig.feed().load(force: false)
        #expect(s.source == .ai)
        #expect(rig.cf.calls.value.isEmpty)
        rig.cleanUp()
    }

    @Test func aiFailureIsShownNotReplacedByListenBrainz() async throws {
        let rig = FeedRig(agent: FakeAgent { _ in throw RAIdioError.keyRejected })
        await #expect(throws: DiscoveryError.ai(.keyRejected)) { _ = try await rig.feed().load(force: false) }
        #expect(rig.cf.calls.value.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.fileURL.path))
    }

    @Test func failedNewBatchKeepsOldOne() async throws {
        let agent = FakeAgent { n in if n == 2 { throw RAIdioError.rateLimited }; return R.picks(50) }
        let rig = FeedRig(agent: agent)
        let feed = rig.feed()
        _ = try await feed.load(force: false)
        await #expect(throws: DiscoveryError.ai(.rateLimited)) { _ = try await feed.load(force: true) }
        #expect(await feed.cached()?.list.albums.count == 20)
        #expect(await rig.feed().cached()?.list.albums.count == 20)
        rig.cleanUp()
    }

    @Test func listenBrainzFallbackPages() async throws {
        let rig = FeedRig(inputs: FeedRig.lbInputs)
        let feed = rig.feed()
        var s = try await feed.load(force: false)
        #expect(s.source == .listenBrainz)
        #expect(rig.taste.calls.value == 0 && rig.fakeAgent.calls.value.isEmpty)
        #expect(rig.cf.calls.value == [0])
        #expect(s.cfOffset == 100 && s.cfTotal == 150)
        #expect(s.list.albums.count == 20)
        s = try await feed.more()
        #expect(s.list.albums.count == 30)
        s = try await feed.more()
        #expect(rig.cf.calls.value == [0, 100])
        #expect(s.cfOffset == 200)
        #expect(s.list.albums.count == 50)
        #expect(s.canLoadMore)  // ten still pending
        s = try await feed.more()
        #expect(!s.canLoadMore)
        #expect(await feed.history.isEmpty)
        rig.cleanUp()
    }

    @Test func emptyFallbackPageEndsPaging() async throws {
        let cf = FakeCF { offset in offset == 0 ? (R.picks(5), 1000) : ([], 1000) }
        let rig = FeedRig(inputs: FeedRig.lbInputs, cf: cf)
        let feed = rig.feed()
        _ = try await feed.load(force: false)
        let s = try await feed.more()
        #expect(!s.canLoadMore)
        _ = try await feed.more()
        #expect(rig.cf.calls.value == [0, 100])
        rig.cleanUp()
    }

    @Test func cf204NotReady() async throws {
        let cf = FakeCF { _ in throw DiscoveryError.listenBrainzNotReady }
        let rig = FeedRig(inputs: FeedRig.lbInputs, cf: cf)
        let feed = rig.feed()
        await #expect(throws: DiscoveryError.listenBrainzNotReady) { _ = try await feed.load(force: false) }
        #expect(!FileManager.default.fileExists(atPath: rig.fileURL.path))
        await #expect(throws: DiscoveryError.listenBrainzNotReady) { _ = try await feed.load(force: false) }
        #expect(rig.cf.calls.value.count == 2)
    }

    // MARK: Disk

    @Test func cachedReadsDiskOnly() async throws {
        let rig = FeedRig()
        _ = try await rig.feed().load(force: false)
        let agentCalls = rig.fakeAgent.calls.value.count, looked = rig.resolver.looked.value.count
        let s = await rig.feed().cached()
        #expect(s?.list.albums.count == 20)
        #expect(rig.fakeAgent.calls.value.count == agentCalls)
        #expect(rig.resolver.looked.value.count == looked)
        #expect(rig.taste.calls.value == 1)
        // Old batches still show on Home.
        rig.clock.advance(days: 3)
        #expect(await rig.feed().cached()?.list.albums.count == 20)
        rig.cleanUp()
    }

    @Test func clearDeletesFile() async throws {
        let rig = FeedRig()
        let feed = rig.feed()
        _ = try await feed.load(force: false)
        #expect(FileManager.default.fileExists(atPath: rig.fileURL.path))
        await feed.clear()
        #expect(!FileManager.default.fileExists(atPath: rig.fileURL.path))
        #expect(await feed.cached() == nil)
        #expect(await feed.history.isEmpty)
        rig.cleanUp()
    }
}

// MARK: ListenBrainz collaborative filtering

@Suite struct ListenBrainzCFTests {
    static func lb(_ routes: @escaping @Sendable (URLRequest) -> String) -> (ListenBrainz, Stub) {
        let stub = Stub()
        stub.handler = { req in
            (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(routes(req).utf8))
        }
        return (ListenBrainz(session: stub.session, throttle: PoliteThrottle(sleep: { _ in }), sleep: { _ in }), stub)
    }

    static func entry(_ artist: String, _ release: String, rg: String?) -> String {
        let g = rg.map { #","release_group_mbid":"\#($0)""# } ?? ""
        return #"{"artist":{"name":"\#(artist)"},"release":{"name":"\#(release)"\#(g)}}"#
    }

    @Test func cfFallbackGroupsByAlbum() async throws {
        let (lb, stub) = Self.lb { req in
            if req.httpMethod == "POST" {
                return "{" + [#""r1":"# + Self.entry("Tycho", "Awake", rg: "g1"),
                              #""r2":"# + Self.entry("Bonobo", "Migration", rg: "g2"),
                              #""r3":"# + Self.entry("Tycho", "Awake", rg: "g1"),
                              #""r4":"# + Self.entry("Bonobo", "Migration (Deluxe)", rg: "g2")].joined(separator: ",") + "}"
            }
            return #"{"payload":{"mbids":[{"recording_mbid":"r2"},{"recording_mbid":"r1"},{"recording_mbid":"r3"},{"recording_mbid":"r4"}],"total_mbid_count":400}}"#
        }
        let out = try await ListenBrainzCF(listenBrainz: lb).albums(user: "rob", offset: 100, count: 100)
        // Rank order (the page's order), one pick per release group.
        #expect(out.picks == [RecommendationPick(artist: "Bonobo", album: "Migration", reason: nil),
                              RecommendationPick(artist: "Tycho", album: "Awake", reason: nil)])
        #expect(out.total == 400)
        let get = try #require(stub.requests.first)
        #expect(get.url?.query?.contains("offset=100") == true)
        #expect(get.url?.query?.contains("count=100") == true)
    }

    @Test func cfFallbackBatchesMetadataIn50s() async throws {
        let (lb, stub) = Self.lb { req in
            if req.httpMethod == "POST" {
                let body = try! JSONSerialization.jsonObject(with: StubURLProtocol.body(of: req)) as! [String: Any]
                let ids = body["recording_mbids"] as! [String]
                return "{" + ids.map { #""\#($0)":"# + Self.entry("A \($0)", "R \($0)", rg: nil) }.joined(separator: ",") + "}"
            }
            let ids = (0..<120).map { #"{"recording_mbid":"m\#($0)"}"# }.joined(separator: ",")
            return #"{"payload":{"mbids":[\#(ids)],"total_mbid_count":120}}"#
        }
        let out = try await ListenBrainzCF(listenBrainz: lb).albums(user: "rob", offset: 0, count: 100)
        #expect(out.picks.count == 120)
        #expect(out.picks.first?.artist == "A m0")
        let posts = stub.requests.filter { $0.httpMethod == "POST" }
        #expect(posts.count == 3)
        let sizes = posts.map { ((try! JSONSerialization.jsonObject(with: StubURLProtocol.body(of: $0)) as! [String: Any])["recording_mbids"] as! [String]).count }
        #expect(sizes == [50, 50, 20])
    }
}
