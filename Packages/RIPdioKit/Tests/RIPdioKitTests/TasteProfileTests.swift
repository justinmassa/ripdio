import Foundation
import Testing
@testable import RIPdioKit

/// ListenBrainz reads for the taste profile. Counts calls; `notReady` names the calls that answer 204.
final class FakeTasteListenBrainz: RAIdioListenBrainz, @unchecked Sendable {
    enum Call: Hashable { case recent, artists(LBRange), albums(LBRange) }
    let calls = LockedBox<[Call]>([])
    let notReady: Set<Call>
    let fail: Set<Call>
    var listens: [LBListen]

    init(notReady: Set<Call> = [], fail: Set<Call> = [], listens: [LBListen]? = nil) {
        self.notReady = notReady; self.fail = fail
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        self.listens = listens ?? [
            LBListen(artist: "Portishead", track: "Roads", release: "Dummy", listenedAt: t),
            LBListen(artist: "Portishead", track: "Sour Times", release: "Dummy", listenedAt: t),
            LBListen(artist: "Bonobo", track: "Kerala", release: "Migration", listenedAt: t),
            LBListen(artist: "Loose Track", track: "No Album", release: nil, listenedAt: t),
        ]
    }

    private func record(_ c: Call) throws {
        calls.mutate { $0.append(c) }
        if notReady.contains(c) { throw DiscoveryError.listenBrainzNotReady }
        if fail.contains(c) { throw DiscoveryError.network }
    }

    func similarArtists(to name: String, limit: Int) async throws -> [String] { [] }
    func topTracks(of artist: String, limit: Int) async throws -> [String] { [] }
    func recentListens(user: String, count: Int) async throws -> [LBListen] {
        try record(.recent)
        #expect(count == 100)
        return listens
    }
    func userTopArtists(user: String, range: LBRange, count: Int) async throws -> [LBArtist] {
        try record(.artists(range))
        #expect(count == 25)
        return range == .thisMonth ? [LBArtist(name: "Bonobo")] : [LBArtist(name: "Portishead"), LBArtist(name: "Tricky")]
    }
    func userTopReleaseGroups(user: String, range: LBRange, count: Int) async throws -> [LBReleaseGroup] {
        try record(.albums(range))
        #expect(count == 25)
        return range == .thisYear ? [LBReleaseGroup(artist: "Bonobo", title: "Migration")]
            : [LBReleaseGroup(artist: "Portishead", title: "Dummy")]
    }
}

@Suite struct TasteProfileTests {
    static func tmp() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("taste-\(UUID().uuidString)", isDirectory: true)
    }

    static let all: Set<FakeTasteListenBrainz.Call> = [.recent, .artists(.thisMonth), .artists(.allTime),
                                                       .albums(.thisYear), .albums(.allTime)]

    @Test func profileTextHasOnlyLBAndTyped() async throws {
        let lb = FakeTasteListenBrainz()
        let clock = Clock()
        let builder = TasteProfileBuilder(listenBrainz: lb, cacheDirectory: Self.tmp(), now: { clock.now })
        let p = try await builder.profile(username: "rob", typed: "  warm, dubby, late night  ")
        #expect(Set(lb.calls.value) == Self.all)
        #expect(lb.calls.value.count == 5)
        #expect(p.recent == ["Portishead – Dummy", "Bonobo – Migration"])
        #expect(p.promptText == """
        Albums I played recently:
        - Portishead – Dummy
        - Bonobo – Migration

        My top artists this month:
        - Bonobo

        My top artists of all time:
        - Portishead
        - Tricky

        My top albums this year:
        - Bonobo – Migration

        My top albums of all time:
        - Portishead – Dummy

        In my own words:
        warm, dubby, late night
        """)
    }

    @Test func recentCollapsesToFortyDistinct() async throws {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let listens = (0..<100).map { i in LBListen(artist: "A\(i % 60)", track: "T\(i)", release: "R\(i % 60)", listenedAt: t) }
        let builder = TasteProfileBuilder(listenBrainz: FakeTasteListenBrainz(listens: listens), cacheDirectory: Self.tmp())
        let p = try await builder.profile(username: "rob", typed: "")
        #expect(p.recent.count == 40)
        #expect(Set(p.recent).count == 40)
        #expect(p.recent.first == "A0 – R0")
    }

    @Test func profileCached24h() async throws {
        let lb = FakeTasteListenBrainz()
        let clock = Clock()
        let dir = Self.tmp()
        let builder = TasteProfileBuilder(listenBrainz: lb, cacheDirectory: dir, now: { clock.now })
        _ = try await builder.profile(username: "rob", typed: "one")
        #expect(lb.calls.value.count == 5)
        clock.advance(days: 0.9)
        // A second builder reads the same file: the cache is on disk, and typed text is applied fresh.
        let again = TasteProfileBuilder(listenBrainz: lb, cacheDirectory: dir, now: { clock.now })
        let p = try await again.profile(username: "rob", typed: "two")
        #expect(lb.calls.value.count == 5)
        #expect(p.typed == "two")
        #expect(p.promptText.hasSuffix("In my own words:\ntwo"))
        // Another username is fetched.
        _ = try await again.profile(username: "someone", typed: "")
        #expect(lb.calls.value.count == 10)
        clock.advance(days: 1.2)
        _ = try await again.profile(username: "someone", typed: "")
        #expect(lb.calls.value.count == 15)
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func profileAll204NotReady() async throws {
        let lb = FakeTasteListenBrainz(notReady: Self.all)
        let dir = Self.tmp()
        let builder = TasteProfileBuilder(listenBrainz: lb, cacheDirectory: dir)
        await #expect(throws: DiscoveryError.listenBrainzNotReady) {
            _ = try await builder.profile(username: "rob", typed: "")
        }
        // Not cached: asking again asks ListenBrainz again.
        await #expect(throws: DiscoveryError.listenBrainzNotReady) {
            _ = try await builder.profile(username: "rob", typed: "")
        }
        #expect(lb.calls.value.count == 10)
        // With typed text there is something to send.
        let p = try await builder.profile(username: "rob", typed: "jazz")
        #expect(p.promptText == "In my own words:\njazz")
    }

    @Test func one204LeavesThatSectionEmpty() async throws {
        let lb = FakeTasteListenBrainz(notReady: [.artists(.thisMonth)])
        let builder = TasteProfileBuilder(listenBrainz: lb, cacheDirectory: Self.tmp())
        let p = try await builder.profile(username: "rob", typed: "")
        #expect(p.topArtistsMonth.isEmpty)
        #expect(p.topArtistsAllTime == ["Portishead", "Tricky"])
        #expect(!p.promptText.contains("this month"))
        // A 204 is never cached: the next call asks ListenBrainz again.
        _ = try await builder.profile(username: "rob", typed: "")
        #expect(lb.calls.value.count == 10)
    }

    @Test func otherErrorsPropagate() async throws {
        let lb = FakeTasteListenBrainz(fail: [.albums(.allTime)])
        let builder = TasteProfileBuilder(listenBrainz: lb, cacheDirectory: Self.tmp())
        await #expect(throws: DiscoveryError.network) {
            _ = try await builder.profile(username: "rob", typed: "jazz")
        }
    }

    @Test func noUsernameUsesTypedOnly() async throws {
        let lb = FakeTasteListenBrainz()
        let builder = TasteProfileBuilder(listenBrainz: lb, cacheDirectory: Self.tmp())
        let p = try await builder.profile(username: nil, typed: "jazz")
        #expect(lb.calls.value.isEmpty)
        #expect(p.promptText == "In my own words:\njazz")
        await #expect(throws: DiscoveryError.listenBrainzMissing) {
            _ = try await builder.profile(username: "  ", typed: " ")
        }
    }
}
