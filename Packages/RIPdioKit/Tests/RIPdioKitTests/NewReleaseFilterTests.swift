import Foundation
import Testing
@testable import RIPdioKit

/// F26: New Releases showed "NITROUS" three times, "FRESH" next to "FRESH (Deluxe)", and two
/// compilations. Names below are the screen test's.
@Suite struct NewReleaseFilterTests {
    static func album(_ id: String, _ name: String, artists: [String], tracks: Int = 12, type: String = "album") -> Album {
        Album(id: id, name: name, uri: "spotify:album:\(id)",
              artists: artists.map { ArtistRef(id: "ar-\($0)", name: $0, uri: "spotify:artist:ar-\($0)") },
              images: [], releaseDate: "2026-12-05", totalTracks: tracks, albumType: type)
    }

    @Test func threeCopiesOfOneAlbumShowOnceTheFullestKept() {
        let a = Self.album("7x7rZk8f", "NITROUS", artists: ["Don Toliver"], tracks: 15)
        let b = Self.album("6S8YuuAS", "NITROUS", artists: ["Don Toliver"], tracks: 16)
        let c = Self.album("0kufyRn6", "NITROUS", artists: ["Don Toliver"], tracks: 16)
        let other = Self.album("x", "Black Punk", artists: ["Molly Santana"])
        let out = NewReleaseFilter.dedupe([a, other, b, c])
        // The first copy's place, the fullest copy (the first of the two with 16 songs).
        #expect(out.map(\.id) == ["6S8YuuAS", "x"])
    }

    @Test func aDeluxeEditionAndItsStandardShowOnce() {
        let deluxe = Self.album("0rNsOpPF", "FRESH (Deluxe)", artists: ["Lil Baby"], tracks: 21)
        let plain = Self.album("2Vxqjaxp", "FRESH", artists: ["Lil Baby"], tracks: 21)
        #expect(NewReleaseFilter.dedupe([deluxe, plain]).map(\.id) == ["0rNsOpPF"])
        #expect(NewReleaseFilter.dedupe([plain, deluxe]).map(\.id) == ["2Vxqjaxp"])
    }

    @Test func theSameTitleByAnotherArtistStays() {
        let a = Self.album("a", "Home", artists: ["One"])
        let b = Self.album("b", "Home", artists: ["Two"])
        #expect(NewReleaseFilter.dedupe([a, b]).count == 2)
    }

    @Test func symbolOnlyTitlesByOneArtistStayApart() {
        let a = Self.album("a", "÷", artists: ["Ed"])
        let b = Self.album("b", "×", artists: ["Ed"])
        #expect(NewReleaseFilter.dedupe([a, b]).count == 2)
    }

    @Test func compilationsAreDropped() {
        let composers = ["Bach", "Chopin", "Satie", "Debussy", "Liszt", "Mozart", "Ravel", "Grieg", "Schubert", "Brahms"]
        #expect(NewReleaseFilter.isCompilation(Self.album("1", "80 Pieces for Classical Piano", artists: composers)))
        #expect(NewReleaseFilter.isCompilation(Self.album("2", "Tiny Harris Presents: A Harris Family Christmas",
                                                          artists: ["Tiny Harris"])))
        #expect(NewReleaseFilter.isCompilation(Self.album("3", "Now 120", artists: ["Various Artists"])))
        #expect(NewReleaseFilter.isCompilation(Self.album("4", "Club Hits", artists: ["DJ"], type: "compilation")))
        #expect(NewReleaseFilter.isCompilation(Self.album("5", "Four", artists: ["A", "B", "C", "D"])))
        #expect(NewReleaseFilter.isCompilation(Self.album("6", "Greatest Hits", artists: ["Queen"])))
    }

    @Test func ordinaryAlbumsAreKept() {
        #expect(!NewReleaseFilter.isCompilation(Self.album("1", "NITROUS", artists: ["Don Toliver"])))
        #expect(!NewReleaseFilter.isCompilation(Self.album("2", "A Very Merry Christmas", artists: ["Singer"])))
        #expect(!NewReleaseFilter.isCompilation(Self.album("3", "Collab", artists: ["A", "B", "C"])))
        #expect(!NewReleaseFilter.isCompilation(Self.album("4", "1989 (Taylor's Version)", artists: ["Taylor Swift"])))
        #expect(!NewReleaseFilter.isCompilation(Self.album("5", "21", artists: ["Adele"])))
    }

    @Test func outThisWeekDropsDuplicatesAndCompilations() async throws {
        let search = PagedSearch()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nrf-\(UUID().uuidString)")
        let source = SpotifyNewReleases(search: search, limiter: RequestLimiter(permits: 4), cacheDirectory: dir)
        await search.set(pages: [0: [
            Self.album("n1", "NITROUS", artists: ["Don Toliver"], tracks: 16),
            Self.album("n2", "NITROUS", artists: ["Don Toliver"], tracks: 15),
            Self.album("p", "80 Pieces for Classical Piano", artists: ["Bach", "Chopin", "Satie", "Liszt"]),
            Self.album("f", "FRESH (Deluxe)", artists: ["Lil Baby"], tracks: 21),
            Self.album("g", "FRESH", artists: ["Lil Baby"], tracks: 21),
        ]])
        #expect(try await source.albums().map(\.id) == ["n1", "f"])
    }

    @Test func aListCachedBeforeTheRuleIsCleanedWithoutARequest() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nrf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        struct Box: Codable { let storedAt: Date; let albums: [Album] }
        let old = [Self.album("n1", "NITROUS", artists: ["Don Toliver"]),
                   Self.album("n2", "NITROUS", artists: ["Don Toliver"]),
                   Self.album("v", "Hits", artists: ["Various Artists"])]
        try JSONEncoder().encode(Box(storedAt: Date(), albums: old))
            .write(to: dir.appendingPathComponent("spotify-new-releases.json"))
        let search = PagedSearch()
        let source = SpotifyNewReleases(search: search, cacheDirectory: dir)
        #expect(try await source.albums().map(\.id) == ["n1"])
        #expect(await search.calls.isEmpty)
    }

    @Test func sectionsShowEachReleaseOnceAcrossSections() {
        let mine = Self.album("m", "FRESH", artists: ["Lil Baby"])
        let week = Self.album("w", "FRESH (Deluxe)", artists: ["Lil Baby"])
        let comp = Self.album("c", "Tiny Harris Presents: A Harris Family Christmas", artists: ["Tiny Harris"])
        let pop = Self.album("p", "Other", artists: ["Pop"], type: "single")
        let s = NewReleaseSections(fromYourArtists: [mine], outThisWeek: [week, comp], popular: [pop]).cleaned()
        #expect(s.fromYourArtists.map(\.id) == ["m"])
        #expect(s.outThisWeek.isEmpty)
        // Popular keeps its own rules (no album-type filter there).
        #expect(s.popular.map(\.id) == ["p"])
    }
}
