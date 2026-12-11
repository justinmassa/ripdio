import Testing
@testable import RIPdioKit

/// Owner polish 2026-12-10: the "+" menu's submenu followed the pointer only one way (it opened,
/// but moving to "Play later" left it open and two rows lit).
@Suite struct HoverMenuStateTests {
    static let playlist = "Add to playlist"

    @Test func restingOnTheSubmenuRowOpensIt() throws {
        var s = HoverMenuState(submenuRow: Self.playlist)
        let r1 = s.entered(row: Self.playlist)
        #expect(r1 == nil)
        #expect(s.submenuOpen)
        #expect(s.highlighted == Self.playlist)
    }

    @Test func movingToAnotherRowLightsOnlyThatRowAndClosesTheSubmenuAfterTheGrace() throws {
        var s = HoverMenuState(submenuRow: Self.playlist)
        _ = s.entered(row: Self.playlist)
        let close = s.entered(row: "Play later")
        s.exited(row: Self.playlist)
        #expect(s.highlighted == "Play later")   // one lit row, not two
        let generation = try #require(close)
        #expect(s.submenuOpen)                  // still open during the grace
        s.closeFired(generation)
        #expect(!s.submenuOpen)
        #expect(s.highlighted == "Play later")
    }

    @Test func exitBeforeEnterOrderGivesTheSameResult() throws {
        var s = HoverMenuState(submenuRow: Self.playlist)
        _ = s.entered(row: Self.playlist)
        s.exited(row: Self.playlist)
        #expect(s.highlighted == Self.playlist)   // submenu open: its row stays lit
        let closeRaw = s.entered(row: "Add to favorites")
        let close = try #require(closeRaw)
        #expect(s.highlighted == "Add to favorites")
        s.closeFired(close)
        #expect(!s.submenuOpen)
    }

    @Test func movingIntoTheSubmenuKeepsItOpen() throws {
        var s = HoverMenuState(submenuRow: Self.playlist)
        _ = s.entered(row: Self.playlist)
        s.exited(row: Self.playlist)
        s.enteredSubmenu()
        s.entered(submenuRow: "Road trip")
        #expect(s.submenuOpen)
        #expect(s.highlighted == Self.playlist)
        #expect(s.submenuHighlighted == "Road trip")
    }

    @Test func aDiagonalMoveAcrossALowerRowIntoTheSubmenuKeepsItOpen() throws {
        var s = HoverMenuState(submenuRow: Self.playlist)
        _ = s.entered(row: Self.playlist)
        let closeRaw = s.entered(row: "Start station")
        let close = try #require(closeRaw)
        s.exited(row: Self.playlist)
        s.exited(row: "Start station")
        s.enteredSubmenu()
        s.closeFired(close)   // the grace ran out while the pointer was already inside
        #expect(s.submenuOpen)
        #expect(s.highlighted == Self.playlist)   // the parent row takes the light back
    }

    @Test func aLaterMoveSupersedesAnEarlierClose() throws {
        var s = HoverMenuState(submenuRow: Self.playlist)
        _ = s.entered(row: Self.playlist)
        let firstRaw = s.entered(row: "Start station")
        let first = try #require(firstRaw)
        _ = s.entered(row: Self.playlist)   // back on the row before the grace ran out
        s.closeFired(first)
        #expect(s.submenuOpen)
        #expect(s.highlighted == Self.playlist)
    }

    @Test func leavingTheMenuUnlightsAPlainRow() throws {
        var s = HoverMenuState(submenuRow: Self.playlist)
        _ = s.entered(row: "Open in Spotify")
        s.exited(row: "Open in Spotify")
        #expect(s.highlighted == nil)
        #expect(!s.submenuOpen)
    }

    @Test func leavingTheSubmenuToTheOutsideLeavesItOpenAndUnlightsItsRow() throws {
        var s = HoverMenuState(submenuRow: Self.playlist)
        _ = s.entered(row: Self.playlist)
        s.enteredSubmenu()
        s.entered(submenuRow: "Road trip")
        s.exited(submenuRow: "Road trip")
        s.exitedSubmenu()
        #expect(s.submenuOpen)
        #expect(s.submenuHighlighted == nil)
        #expect(s.highlighted == Self.playlist)
    }

    @Test func aDisabledSubmenuRowLightsAndOpensNothing() throws {
        var s = HoverMenuState(submenuRow: Self.playlist)
        let r2 = s.entered(row: Self.playlist, enabled: false)
        #expect(r2 == nil)
        #expect(!s.submenuOpen)
        #expect(s.highlighted == nil)
        s.enteredSubmenu()
        #expect(!s.pointerInSubmenu)
    }

    @Test func plainRowsNeedNoCloseWhenNothingIsOpen() throws {
        var s = HoverMenuState(submenuRow: Self.playlist)
        let r3 = s.entered(row: "Play later")
        #expect(r3 == nil)
        let r4 = s.entered(row: "Add to favorites")
        #expect(r4 == nil)
        #expect(s.highlighted == "Add to favorites")
    }

    @Test func backOnAParentRowClosesTheSubmenuEvenIfItsExitNeverArrived() throws {
        var s = HoverMenuState(submenuRow: Self.playlist)
        _ = s.entered(row: Self.playlist)
        s.enteredSubmenu()
        s.entered(submenuRow: "Road trip")
        let raw = s.entered(row: "Play later")   // no exitedSubmenu() first
        let close = try #require(raw)
        #expect(s.submenuHighlighted == nil)
        s.closeFired(close)
        #expect(!s.submenuOpen)
        #expect(s.highlighted == "Play later")
    }
}
