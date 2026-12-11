import Testing
@testable import RIPdioKit

/// Owner polish: the artist bio was too busy; it now shows three lines with "More" / "Less".
@Suite struct ArtistBioExpansionTests {
    @Test func startsCollapsedAtThreeLines() {
        var e = ArtistBioExpansion()
        e.show(artistID: "a")
        #expect(e.lineLimit == 3)
        #expect(e.control(truncated: true) == .more)
        #expect(e.control(truncated: false) == ArtistBioExpansion.Control.none)
    }

    @Test func moreOpensItAndLessClosesIt() {
        var e = ArtistBioExpansion()
        e.show(artistID: "a")
        e.toggle()
        #expect(e.lineLimit == nil)
        #expect(e.control(truncated: true) == .less)
        e.toggle()
        #expect(e.lineLimit == 3)
    }

    @Test func anotherArtistStartsCollapsed() {
        var e = ArtistBioExpansion()
        e.show(artistID: "a")
        e.toggle()
        e.show(artistID: "a")            // the same page again keeps it open
        #expect(e.expanded)
        e.show(artistID: "b")
        #expect(!e.expanded)
    }
}
