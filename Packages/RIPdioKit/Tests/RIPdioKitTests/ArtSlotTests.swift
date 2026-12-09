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
