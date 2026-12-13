import Foundation
import Testing
@testable import RIPdioKit

/// MusicBrainz label calls, scripted: pages by span, errors by span; records every ask.
/// The undated probe (`years` nil) answers from `probe`, empty unless set.
actor FakeLabelSource: LabelReleaseSearching {
    var begin: Int?
    var end: Int?
    var labelError: Error?
    /// Releases held by a span; `total` overrides what the first page reports.
    var spans: [ClosedRange<Int>: [LabelRelease]] = [:]
    var totals: [ClosedRange<Int>: Int] = [:]
    var failing: Set<ClosedRange<Int>> = []
    var probe: [LabelRelease] = []
    var probeTotal: Int?
    /// Probe pages (by offset) that fail.
    var probeFailing: Set<Int> = []
    private(set) var asks: [(years: ClosedRange<Int>?, offset: Int)] = []
    private(set) var labelAsks = 0

    func set(begin: Int?) { self.begin = begin }
    func set(end: Int?) { self.end = end }
    func set(labelError: Error?) { self.labelError = labelError }
    func set(_ years: ClosedRange<Int>, releases: [LabelRelease], total: Int? = nil) {
        spans[years] = releases
        if let total { totals[years] = total }
    }
    func fail(_ years: ClosedRange<Int>) { failing.insert(years) }
    func setProbe(_ releases: [LabelRelease], total: Int? = nil) { probe = releases; probeTotal = total }
    /// A label too big for the probe: its page is thrown away and the spans are read.
    func setBig() { setProbe([], total: 1000) }
    func failProbe(offset: Int = 0) { probeFailing.insert(offset) }

    func label(id: String) async throws -> RecordLabel? {
        labelAsks += 1
        if let labelError { throw labelError }
        return RecordLabel(id: id, name: "L", beginYear: begin, endYear: end)
    }

    func labelReleases(labelID: String, years: ClosedRange<Int>?, offset: Int) async throws -> LabelReleasePage {
        asks.append((years, offset))
        guard let years else {
            if probeFailing.contains(offset) { throw DiscoveryError.serviceBusy(.musicBrainz) }
            return LabelReleasePage(releases: Array(probe.dropFirst(offset).prefix(100)), total: probeTotal ?? probe.count)
        }
        if failing.contains(years) { throw DiscoveryError.serviceBusy(.musicBrainz) }
        let all = spans[years] ?? []
        return LabelReleasePage(releases: Array(all.dropFirst(offset).prefix(100)), total: totals[years] ?? all.count)
    }
}

/// Finds every album it is asked for, and counts the asks.
final class FindAllResolver: AlbumResolving, @unchecked Sendable {
    private let lock = NSLock()
    private var _asked = 0
    var asked: Int { lock.withLock { _asked } }
    func resolve(_ list: [ExternalAlbum], missTTL: TimeInterval?) async -> [AlbumResolution] {
        lock.withLock { _asked += list.count }
        return list.map { .found(DMake.album("sp-\($0.title)", artist: $0.artist)) }
    }
}

@Suite struct DiscoveryLabelTests {
    static let now = Date(timeIntervalSince1970: 1_796_000_000) // 2026-12-... UTC
    static let span1 = 2024...2027
    static let span2 = 2018...2023

    static func rows(_ prefix: String, _ n: Int, type: [String] = []) -> [LabelRelease] {
        (0..<n).map { LabelRelease(groupID: "\(prefix)\($0)", artist: "Artist \(prefix)\($0)", title: "\(prefix)\($0)",
                                   date: "2020-01-01", secondaryTypes: type) }
    }

    func service(_ source: FakeLabelSource?, resolver: FindAllResolver = FindAllResolver(),
                 blockedUntil: Date? = nil) -> DiscoveryService {
        DiscoveryService(spotify: FakeDiscoverySpotify(), listenBrainz: FakeListenBrainz(), genres: FakeGenres(),
                         resolver: resolver, library: { LibrarySnapshot() }, playLog: nil,
                         now: { Self.now }, quotaBlockedUntil: { blockedUntil }, labels: source)
    }

    @Test func pinnedYearIs2026() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        #expect(cal.component(.year, from: Self.now) == 2026)
    }

    // MARK: Small labels: the undated probe

    @Test func smallLabelIsOneRequest() async throws {
        let src = FakeLabelSource()
        let undated = LabelRelease(groupID: "u", artist: "Artist U", title: "U", date: "")
        let newest = LabelRelease(groupID: "n", artist: "Artist N", title: "N", date: "2025-03-01")
        await src.setProbe([undated] + Self.rows("a", 28) + [newest])
        let list = try await service(src).albums(forLabel: "L1")
        let asks = await src.asks
        #expect(asks.count == 1)
        #expect(asks.first?.years == nil && asks.first?.offset == 0)
        #expect(await src.labelAsks == 0)
        #expect(list.cursor == nil)
        #expect(list.albums.count == 20)
        #expect(list.albums.first?.id == "sp-N")
        #expect(list.pending.count == 10)
        #expect(list.pending.last?.title == "U" && list.pending.last?.releaseDate == nil)
        #expect(list.canLoadMore)
    }

    @Test func smallLabelUpToThreeHundredReadsTheProbesPages() async throws {
        for total in [250, 300] {
            let src = FakeLabelSource()
            await src.setProbe(Self.rows("a", total))
            let list = try await LabelFetcher(source: src, now: { Self.now }).start(labelID: "L1", target: 20)
            let asks = await src.asks
            #expect(asks.map(\.offset) == [0, 100, 200])
            #expect(asks.allSatisfy { $0.years == nil })
            #expect(await src.labelAsks == 0)
            #expect(list.cursor == nil)
            #expect(list.pending.count == total)
        }
    }

    @Test func overThreeHundredUsesSpans() async throws {
        let src = FakeLabelSource()
        await src.set(begin: 2020)
        await src.setProbe(Self.rows("p", 100), total: 301)
        await src.set(Self.span1, releases: Self.rows("a", 5))
        let list = try await LabelFetcher(source: src, now: { Self.now }).start(labelID: "L1", target: 20)
        #expect(await src.asks.map(\.years) == [nil, Self.span1, 2019...2023])
        #expect(await src.labelAsks == 1)
        // The probe's page is not used: the spans are read in order instead.
        #expect(list.pending.map(\.title) == Self.rows("a", 5).map(\.title))
        #expect(list.cursor == nil)
    }

    @Test func smallLabelLaterPageFailureThrows() async {
        // A part-read small label could never be finished (it has no spans left), so it throws.
        let src = FakeLabelSource()
        await src.setProbe(Self.rows("a", 250))
        await src.failProbe(offset: 200)
        await #expect(throws: DiscoveryError.serviceBusy(.musicBrainz)) {
            _ = try await LabelFetcher(source: src, now: { Self.now }).start(labelID: "L1", target: 20)
        }
    }

    @Test func defunctLabelSpansStartAtItsLastYear() async throws {
        let src = FakeLabelSource()
        await src.setBig()
        await src.set(begin: 1979)
        await src.set(end: 2004)
        _ = try await LabelFetcher(source: src, now: { Self.now }).start(labelID: "L1", target: 20)
        #expect(await src.asks.compactMap(\.years) == [2002...2005, 1996...2001, 1990...1995, 1984...1989, 1978...1983])
    }

    // MARK: Big labels: spans

    @Test func firstOpenFillsTwentyThenResolves() async throws {
        let src = FakeLabelSource()
        await src.setBig()
        await src.set(begin: 1979)
        await src.set(Self.span1, releases: Self.rows("a", 12))
        await src.set(Self.span2, releases: Self.rows("b", 30))
        let list = try await service(src).albums(forLabel: "L1")
        #expect(list.albums.count == 20)
        #expect(list.pending.count == 22)
        #expect(list.cursor?.windows.first == 2012...2017)
        let seen = list.cursor?.seenGroups ?? []
        #expect(seen.contains("a0") && seen.contains("a11") && seen.contains("b29"))
    }

    @Test func pagesWithinSpan() async throws {
        let src = FakeLabelSource()
        await src.setBig()
        await src.set(Self.span1, releases: Self.rows("a", 250), total: 250)
        _ = try await LabelFetcher(source: src, now: { Self.now }).start(labelID: "L1", target: 20)
        let asks = await src.asks.filter { $0.years == Self.span1 }.map(\.offset)
        #expect(asks == [0, 100, 200])
    }

    @Test func bigSpanSplits() async throws {
        let src = FakeLabelSource()
        await src.setBig()
        await src.set(begin: 2010)
        await src.set(Self.span1, releases: [])
        await src.set(Self.span2, releases: Self.rows("a", 100), total: 900)
        await src.set(2021...2023, releases: Self.rows("b", 3))
        await src.set(2018...2020, releases: Self.rows("c", 3))
        let list = try await LabelFetcher(source: src, now: { Self.now }).start(labelID: "L1", target: 20)
        let order = await src.asks.map(\.years)
        #expect(order == [nil, Self.span1, Self.span2, 2021...2023, 2018...2020, 2012...2017, 2009...2011])
        #expect(await src.asks.filter { $0.years == Self.span2 }.count == 1)
        #expect(list.pending.count == 6)
        #expect(list.cursor == nil)
    }

    @Test func oneYearSpanTakesThreePages() async throws {
        let src = FakeLabelSource()
        let f = LabelFetcher(source: src, now: { Self.now })
        await src.set(begin: 2025)
        await src.set(2024...2027, releases: [])
        await src.set(2024...2024, releases: Self.rows("a", 5), total: 900)
        var list = LazyAlbums(cursor: LabelCursor(labelID: "L1", windows: [2024...2024, 2023...2023]))
        list = try await f.fill(list, target: 20)
        let asks = await src.asks.map { "\($0.years?.lowerBound ?? 0)-\($0.offset)" }
        #expect(asks == ["2024-0", "2024-100", "2024-200", "2023-0"])
    }

    @Test func moreWalksBack() async throws {
        let src = FakeLabelSource()
        await src.set(Self.span2, releases: Self.rows("b", 30))
        let svc = service(src)
        let existing = (0..<5).map { ExternalAlbum(artist: "X\($0)", title: "x\($0)", releaseDate: nil, upc: nil) }
        let list = LazyAlbums(pending: existing, cursor: LabelCursor(labelID: "L1", windows: [Self.span2]))
        let out = try await svc.more(list)
        #expect(await src.asks.map(\.years) == [Self.span2])
        #expect(out.cursor == nil)
        #expect(out.albums.count == 20)
        #expect(out.pending.count == 15)
        #expect(out.canLoadMore)
        let done = try await svc.more(out)
        #expect(done.pending.isEmpty && !done.canLoadMore)
    }

    @Test func noAlbumsEndsCleanly() async throws {
        let src = FakeLabelSource()
        await src.setProbe(Self.rows("a", 4, type: ["DJ-mix"]))
        let list = try await service(src).albums(forLabel: "L1")
        #expect(list.isEmpty)
        #expect(list.cursor == nil)
        #expect(!list.canLoadMore)
        #expect(await src.asks.count == 1)
    }

    @Test func busyOnFirstOpenThrows() async {
        // The probe is the first request.
        let src = FakeLabelSource()
        await src.failProbe()
        await #expect(throws: DiscoveryError.serviceBusy(.musicBrainz)) {
            _ = try await service(src).albums(forLabel: "L1")
        }
        #expect(await src.labelAsks == 0)
        // A big label's first span.
        let big = FakeLabelSource()
        await big.setBig()
        await big.fail(Self.span1)
        await #expect(throws: DiscoveryError.serviceBusy(.musicBrainz)) {
            _ = try await service(big).albums(forLabel: "L1")
        }
    }

    @Test func busyAfterSomeAlbumsKeepsThem() async throws {
        let src = FakeLabelSource()
        await src.setBig()
        await src.set(Self.span1, releases: Self.rows("a", 8))
        await src.fail(Self.span2)
        let list = try await service(src).albums(forLabel: "L1")
        #expect(list.albums.count == 8)
        #expect(list.cursor?.windows.first == Self.span2)
    }

    @Test func busyOnMoreWithNothingPendingThrows() async throws {
        let src = FakeLabelSource()
        await src.fail(Self.span2)
        let have = LazyAlbums(albums: [DMake.album("1", artist: "A")],
                              cursor: LabelCursor(labelID: "L1", windows: [Self.span2]))
        await #expect(throws: DiscoveryError.serviceBusy(.musicBrainz)) {
            _ = try await service(src).more(have)
        }
    }

    @Test func labelLookupFailureStillLists() async throws {
        let src = FakeLabelSource()
        await src.setBig()
        await src.set(labelError: DiscoveryError.serviceBusy(.musicBrainz))
        await src.set(Self.span1, releases: Self.rows("a", 3))
        let list = try await service(src).albums(forLabel: "L1")
        #expect(list.albums.count == 3)
        #expect(list.cursor == nil)
        #expect(await src.labelAsks == 1)
        #expect(await src.asks.compactMap(\.years?.lowerBound).min() == 1900)
    }

    @Test func poolCollectsForty() async throws {
        let src = FakeLabelSource()
        await src.setBig()
        await src.set(Self.span1, releases: Self.rows("a", 25))
        await src.set(Self.span2, releases: Self.rows("b", 25))
        await src.set(2012...2017, releases: Self.rows("c", 25))
        let resolver = FindAllResolver()
        _ = resolver
        let pool = try await LabelFetcher(source: src, now: { Self.now }).pool(labelID: "L1", target: 40)
        #expect(pool.count == 40)
        #expect(resolver.asked == 0)
        #expect(await src.asks.map(\.years).contains(2012...2017) == false)
    }

    @Test func smallLabelPoolIsOneRequest() async throws {
        let src = FakeLabelSource()
        await src.setProbe(Self.rows("a", 60))
        let pool = try await LabelFetcher(source: src, now: { Self.now }).pool(labelID: "L1", target: 40)
        #expect(pool.count == 40)
        #expect(await src.asks.count == 1)
        #expect(await src.labelAsks == 0)
    }

    @Test func spentQuotaAsksMusicBrainzNothing() async throws {
        let src = FakeLabelSource()
        await src.setBig()
        await src.set(Self.span1, releases: Self.rows("a", 30))
        await src.set(Self.span2, releases: Self.rows("b", 30))
        let svc = service(src, blockedUntil: Self.now.addingTimeInterval(3600))
        await #expect(throws: SpotifyError.rateLimited(retryAfter: 3600, quotaExceeded: true)) {
            _ = try await svc.albums(forLabel: "L1")
        }
        // "More" on a label list with too few waiting would fetch an older span first.
        let have = LazyAlbums(pending: Self.rows("x", 3).map { ExternalAlbum(artist: $0.artist, title: $0.title, releaseDate: nil, upc: nil) },
                              cursor: LabelCursor(labelID: "L1", windows: [Self.span2]))
        await #expect(throws: SpotifyError.rateLimited(retryAfter: 3600, quotaExceeded: true)) {
            _ = try await svc.more(have)
        }
        #expect(await src.asks.isEmpty)
        #expect(await src.labelAsks == 0)
    }

    @Test func noLabelSourceIsEmpty() async throws {
        let list = try await service(nil).albums(forLabel: "L1")
        #expect(list.isEmpty && list.cursor == nil)
    }
}
