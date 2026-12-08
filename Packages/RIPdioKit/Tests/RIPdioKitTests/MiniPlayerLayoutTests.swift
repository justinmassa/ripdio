import Testing
@testable import RIPdioKit

@Suite struct MiniPlayerLayoutTests {
    @Test func stripIsExactly64WhateverTheList() {
        #expect(MiniPlayerLayout.windowHeight(flipped: false, lines: 0) == 64)
        #expect(MiniPlayerLayout.windowHeight(flipped: false, lines: 5) == 64)
    }

    @Test func flipSideFitsItsLines() {
        #expect(MiniPlayerLayout.windowHeight(flipped: true, lines: 1) == 64 + 1 + 34 + 8)
        #expect(MiniPlayerLayout.windowHeight(flipped: true, lines: 3) == 64 + 1 + 3 * 34 + 8)
        #expect(MiniPlayerLayout.windowHeight(flipped: true, lines: 5) == 64 + 1 + 5 * 34 + 8)
    }

    @Test func flipSideKeepsOneLineAndCapsAtFive() {
        #expect(MiniPlayerLayout.windowHeight(flipped: true, lines: 0) == MiniPlayerLayout.windowHeight(flipped: true, lines: 1))
        #expect(MiniPlayerLayout.windowHeight(flipped: true, lines: 9) == MiniPlayerLayout.windowHeight(flipped: true, lines: 5))
    }
}
