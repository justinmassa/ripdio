import Foundation
import Testing
@testable import RIPdioKit

@Suite struct AlbumLabelsTests {
    final class FakeLooker: AlbumLabelLooking, @unchecked Sendable {
        struct Boom: Error {}
        private let lock = NSLock()
        private var _barcodeCalls: [String] = []
        private var _titleCalls: [String] = []
        var barcodeAnswer: [RecordLabel] = []
        var titleAnswer: [RecordLabel] = []
        var fails = false
        var barcodeCalls: [String] { lock.withLock { _barcodeCalls } }
        var titleCalls: [String] { lock.withLock { _titleCalls } }
        func releaseLabels(barcode: String) async throws -> [RecordLabel] {
            lock.withLock { _barcodeCalls.append(barcode) }
            if fails { throw Boom() }
            return barcodeAnswer
        }
        func releaseLabels(artist: String, title: String) async throws -> [RecordLabel] {
            lock.withLock { _titleCalls.append("\(artist)|\(title)") }
            if fails { throw Boom() }
            return titleAnswer
        }
    }

    static let subPop = RecordLabel(id: "11111111-2222-3333-4444-555555555555", name: "Sub Pop Records")

    static func album(id: String = "alb1", upc: String? = "098787003420", artists: [String] = ["Nirvana", "Other"]) -> Album {
        Album(id: id, name: "Bleach", uri: "spotify:album:\(id)",
              artists: artists.map { ArtistRef(id: $0, name: $0, uri: "spotify:artist:\($0)") },
              images: [], upc: upc)
    }

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_800_000_000)
        func now() -> Date { lock.withLock { date } }
        func advance(_ s: TimeInterval) { lock.withLock { date = date.addingTimeInterval(s) } }
    }

    static func tmpDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("al-test-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func barcodeFirst() async {
        let fake = FakeLooker(); fake.barcodeAnswer = [Self.subPop]
        let al = AlbumLabels(musicBrainz: fake, cacheDirectory: Self.tmpDir())
        let got = await al.labels(for: Self.album())
        #expect(got == [Self.subPop])
        #expect(fake.barcodeCalls == ["098787003420"])
        #expect(fake.titleCalls.isEmpty)
    }

    @Test func fallsBackToTitle() async {
        let fake = FakeLooker(); fake.titleAnswer = [Self.subPop]
        let al = AlbumLabels(musicBrainz: fake, cacheDirectory: Self.tmpDir())
        #expect(await al.labels(for: Self.album()) == [Self.subPop])
        #expect(fake.barcodeCalls.count == 1)
        #expect(fake.titleCalls == ["Nirvana|Bleach"])

        let fake2 = FakeLooker(); fake2.titleAnswer = [Self.subPop]
        let al2 = AlbumLabels(musicBrainz: fake2, cacheDirectory: Self.tmpDir())
        _ = await al2.labels(for: Self.album(upc: nil))
        _ = await AlbumLabels(musicBrainz: fake2, cacheDirectory: Self.tmpDir()).labels(for: Self.album(upc: ""))
        #expect(fake2.barcodeCalls.isEmpty)
        #expect(fake2.titleCalls == ["Nirvana|Bleach", "Nirvana|Bleach"])
    }

    @Test func noArtistsSkipsTitleAndCachesEmpty() async {
        let fake = FakeLooker()
        let al = AlbumLabels(musicBrainz: fake, cacheDirectory: Self.tmpDir())
        #expect(await al.labels(for: Self.album(upc: nil, artists: [])) == [])
        _ = await al.labels(for: Self.album(upc: nil, artists: []))
        #expect(fake.titleCalls.isEmpty && fake.barcodeCalls.isEmpty)
    }

    @Test func cachesHitsThirtyDaysMissesSeven() async {
        let dir = Self.tmpDir(), clock = Clock()
        let fake = FakeLooker(); fake.barcodeAnswer = [Self.subPop]
        let al = AlbumLabels(musicBrainz: fake, cacheDirectory: dir, now: { clock.now() })
        _ = await al.labels(for: Self.album())
        clock.advance(30 * 86400)
        _ = await al.labels(for: Self.album())
        #expect(fake.barcodeCalls.count == 1)
        // A fresh instance on the same directory reads the file.
        let al2 = AlbumLabels(musicBrainz: fake, cacheDirectory: dir, now: { clock.now() })
        #expect(await al2.labels(for: Self.album()) == [Self.subPop])
        #expect(fake.barcodeCalls.count == 1)
        clock.advance(1)
        _ = await al2.labels(for: Self.album())
        #expect(fake.barcodeCalls.count == 2)

        // Misses: kept 7 days.
        let missFake = FakeLooker()
        let missClock = Clock()
        let miss = AlbumLabels(musicBrainz: missFake, cacheDirectory: Self.tmpDir(), now: { missClock.now() })
        #expect(await miss.labels(for: Self.album()) == [])
        #expect(missFake.barcodeCalls.count == 1 && missFake.titleCalls.count == 1)
        missClock.advance(7 * 86400)
        _ = await miss.labels(for: Self.album())
        #expect(missFake.barcodeCalls.count == 1)
        missClock.advance(1)
        _ = await miss.labels(for: Self.album())
        #expect(missFake.barcodeCalls.count == 2)
    }

    /// The album IDs kept in the cache file.
    static func keptIDs(_ dir: URL) throws -> Set<String> {
        let data = try Data(contentsOf: dir.appendingPathComponent("album-labels.json"))
        return Set((try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]).keys)
    }

    @Test func expiredEntriesLeaveTheFileOnTheNextWrite() async throws {
        let dir = Self.tmpDir(), clock = Clock()
        let fake = FakeLooker(); fake.barcodeAnswer = [Self.subPop]
        let al = AlbumLabels(musicBrainz: fake, cacheDirectory: dir, now: { clock.now() })
        _ = await al.labels(for: Self.album(id: "old"))
        clock.advance(30 * 86400) // exactly 30 days: still kept
        _ = await al.labels(for: Self.album(id: "b"))
        #expect(try Self.keptIDs(dir) == ["old", "b"])
        clock.advance(1)
        _ = await al.labels(for: Self.album(id: "c"))
        #expect(try Self.keptIDs(dir) == ["b", "c"])

        // None found: gone after 7 days.
        let missDir = Self.tmpDir(), missClock = Clock()
        let miss = AlbumLabels(musicBrainz: FakeLooker(), cacheDirectory: missDir, now: { missClock.now() })
        _ = await miss.labels(for: Self.album(id: "m"))
        missClock.advance(7 * 86400)
        _ = await miss.labels(for: Self.album(id: "n"))
        #expect(try Self.keptIDs(missDir) == ["m", "n"])
        missClock.advance(1)
        _ = await miss.labels(for: Self.album(id: "o"))
        #expect(try Self.keptIDs(missDir) == ["n", "o"])
    }

    @Test func failureNotCached() async {
        let fake = FakeLooker(); fake.fails = true
        let al = AlbumLabels(musicBrainz: fake, cacheDirectory: Self.tmpDir())
        #expect(await al.labels(for: Self.album()) == [])
        #expect(fake.titleCalls.isEmpty)
        _ = await al.labels(for: Self.album())
        #expect(fake.barcodeCalls.count == 2)
    }

    @Test func titleFailureNotCached() async {
        let fake = FakeLooker(); fake.fails = true
        let al = AlbumLabels(musicBrainz: fake, cacheDirectory: Self.tmpDir())
        #expect(await al.labels(for: Self.album(upc: nil)) == [])
        _ = await al.labels(for: Self.album(upc: nil))
        #expect(fake.titleCalls.count == 2)
    }
}
