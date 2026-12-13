import Foundation
import Testing
@testable import RIPdioKit

@Suite struct LabelCatalogTests {
    @Test func windowsForKnownFounding() {
        #expect(LabelCatalog.windows(currentYear: 2026, beginYear: 1979)
            == [2024...2027, 2018...2023, 2012...2017, 2006...2011, 2000...2005,
                1994...1999, 1988...1993, 1982...1987, 1978...1981])
    }

    @Test func windowsForYoungLabel() {
        #expect(LabelCatalog.windows(currentYear: 2026, beginYear: 2025) == [2024...2027])
        #expect(LabelCatalog.windows(currentYear: 2026, beginYear: 2030) == [2024...2027])
    }

    @Test func windowsUnknownFoundingStopAt1900() {
        let w = LabelCatalog.windows(currentYear: 2026, beginYear: nil)
        #expect(w.last?.lowerBound == 1900)
        #expect(w.allSatisfy { $0.lowerBound >= 1900 })
    }

    @Test func windowsForDefunctLabelStartAtItsLastYear() {
        #expect(LabelCatalog.windows(currentYear: 2026, beginYear: 1979, endYear: 2004)
            == [2002...2005, 1996...2001, 1990...1995, 1984...1989, 1978...1983])
        // Still going, or an end year not reached yet: the same as no end year.
        let open = LabelCatalog.windows(currentYear: 2026, beginYear: 1979)
        #expect(LabelCatalog.windows(currentYear: 2026, beginYear: 1979, endYear: 2026) == open)
        #expect(LabelCatalog.windows(currentYear: 2026, beginYear: 1979, endYear: 2030) == open)
        #expect(LabelCatalog.windows(currentYear: 2026, beginYear: 1979, endYear: nil) == open)
        // An end year before the founding (bad data) still gives one valid span.
        #expect(LabelCatalog.windows(currentYear: 2026, beginYear: 2000, endYear: 1990) == [1988...1991])
        // Unknown founding: back to 1900, every span valid.
        let w = LabelCatalog.windows(currentYear: 2026, beginYear: nil, endYear: 1950)
        #expect(w.first == 1948...1951 && w.last?.lowerBound == 1900)
        #expect(LabelCatalog.windows(currentYear: 2026, beginYear: nil, endYear: 1850).allSatisfy { $0.lowerBound <= $0.upperBound })
    }

    @Test func albumsOncePerGroupNewestFirst() {
        let rs = [
            LabelRelease(groupID: "A", artist: "Artist A", title: "A", date: "2024"),
            LabelRelease(groupID: "A", artist: "Artist A", title: "A", date: "2025-05-16"),
            LabelRelease(groupID: "B", artist: "Artist B", title: "B", date: "2025-09-12"),
            LabelRelease(groupID: "C", artist: "Artist C", title: "C", date: ""),
        ]
        let out = LabelCatalog.albums(from: rs, skipping: [])
        #expect(out.map(\.title) == ["B", "A", "C"])
        #expect(out[1].releaseDate == LabelCatalog.date("2025-05-16"))
        #expect(out[2].releaseDate == nil)
        #expect(out.allSatisfy { $0.upc == nil })
    }

    @Test func albumsSkipSeenExcludedAndBlank() {
        let rs = [
            LabelRelease(groupID: "S", artist: "Seen", title: "Seen", date: "2025"),
            LabelRelease(groupID: "M", artist: "Mixer", title: "Mix", date: "2025", secondaryTypes: ["DJ-mix"]),
            LabelRelease(groupID: "N", artist: "  ", title: "No Artist", date: "2025"),
            LabelRelease(groupID: "T", artist: "", title: "  ", date: "2025"),
            LabelRelease(groupID: "X1", artist: "Nirvana", title: "Bleach", date: "2024"),
            LabelRelease(groupID: "X2", artist: "nirvana", title: "Bleach", date: "2023"),
        ]
        let out = LabelCatalog.albums(from: rs, skipping: ["S"])
        #expect(out.map(\.title) == ["Bleach"])
    }

    @Test func dateParsing() {
        func utc(_ y: Int, _ m: Int, _ d: Int) -> Date {
            var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
            return c.date(from: DateComponents(year: y, month: m, day: d))!
        }
        #expect(LabelCatalog.date("1989") == utc(1989, 1, 1))
        #expect(LabelCatalog.date("1989-06") == utc(1989, 6, 1))
        #expect(LabelCatalog.date("1989-06-15") == utc(1989, 6, 15))
        #expect(LabelCatalog.date("") == nil)
        #expect(LabelCatalog.date("19xx") == nil)
    }
}
