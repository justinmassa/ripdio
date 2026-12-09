import Foundation
import Testing
@testable import RIPdioKit

/// F88: a Home tile kept in place while its item changed (tiles are keyed by position) showed
/// the previous item's cover. An art view shows only a cover loaded for the URL it shows now.
@Suite struct ArtSlotTests {
    let infamous = URL(string: "https://i.scdn.co/image/infamous")!
    let flickering = URL(string: "https://i.scdn.co/image/flickering")!

    @Test func aCoverShowsForItsOwnURL() {
        var slot = ArtSlot<String>()
        slot.store("Mobb Deep cover", for: infamous)
        #expect(slot.image(for: infamous) == "Mobb Deep cover")
    }

    @Test func aCoverHeldForTheOldItemNeverShowsForTheNewOne() {
        // The tile at this position showed Flickering Resonance; The Infamous moved into it.
        var slot = ArtSlot<String>()
        slot.store("Pelican cover", for: flickering)
        #expect(slot.image(for: infamous) == nil)
    }

    @Test func aLateLoadForTheOldURLDoesNotReplaceTheNewCover() {
        var slot = ArtSlot<String>()
        slot.store("Mobb Deep cover", for: infamous)
        // The old item's load finishes after the new one's.
        slot.store("Pelican cover", for: flickering)
        #expect(slot.image(for: infamous) != "Pelican cover")
    }

    @Test func noURLShowsNothing() {
        var slot = ArtSlot<String>()
        slot.store("Mobb Deep cover", for: infamous)
        #expect(slot.image(for: nil) == nil)
    }
}

/// F88 follow-up: a playlist with no image of its own shows a mosaic of its first covers. The
/// mosaic is held with the playlist's ID and version, so a tile reused for another playlist
/// never keeps (or skips loading because it still has) the old one's covers.
@Suite struct HeldMosaicTests {
    let covers = [URL(string: "https://i.scdn.co/image/a")!]

    @Test func aMosaicShowsOnlyForThePlaylistItWasLoadedFor() {
        var held = HeldArt<String, [URL]>()
        held.store(covers, for: "summer|v1")
        #expect(held.art(for: "summer|v1") == covers)
        #expect(held.art(for: "winter|v1") == nil)
    }

    @Test func aNewVersionOfThePlaylistLoadsAgain() {
        var held = HeldArt<String, [URL]>()
        held.store(covers, for: "summer|v1")
        #expect(held.art(for: "summer|v2") == nil)
    }
}
