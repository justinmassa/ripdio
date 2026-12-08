import Testing
@testable import RIPdioKit

@Suite struct MiniPlayerModeRulesTests {
    typealias R = MiniPlayerModeRules

    @Test func exitShowsAnExistingBigWindow() {
        #expect(R.exit(hasMainWindow: true, canOpenWindow: false) == .showMain)
        #expect(R.exit(hasMainWindow: true, canOpenWindow: true) == .showMain)
    }

    @Test func exitWithNoBigWindowOpensOneAndStaysMiniUntilItArrives() {
        #expect(R.exit(hasMainWindow: false, canOpenWindow: true) == .openMain)
        #expect(R.exit(hasMainWindow: false, canOpenWindow: false) == .stayMini)
    }

    /// The owner's bug: exit flipped the mode before a window existed, so each toggle alternated
    /// between "enter" (strip already up) and "exit" (no window). Pressing exit again and again with
    /// no window arriving must keep asking for the big window, never switch to entering.
    @Test func repeatedExitsWithNoWindowNeverDesync() {
        var isMini = true
        for _ in 0..<4 {
            switch R.exit(hasMainWindow: false, canOpenWindow: true) {
            case .showMain: isMini = false
            case .openMain, .stayMini: break   // the mode waits for the window
            }
            #expect(isMini == true)
        }
    }

    @Test func strayStripOutsideMiniModeNeverLeavesNoWindow() {
        #expect(R.stripAppeared(isMini: true, hasMainWindow: false) == .keep)
        #expect(R.stripAppeared(isMini: false, hasMainWindow: true) == .close)
        #expect(R.stripAppeared(isMini: false, hasMainWindow: false) == .openMainThenClose)
    }

    @Test func somethingShowingNeedsNoRepair() {
        #expect(R.launchRepair(isMini: true, mainShowing: false, stripShowing: true,
                               hasMainWindow: true, canOpenWindow: true) == .none)
        #expect(R.launchRepair(isMini: false, mainShowing: true, stripShowing: false,
                               hasMainWindow: true, canOpenWindow: true) == .none)
    }

    @Test func nothingShowingAlwaysGetsAWindow() {
        #expect(R.launchRepair(isMini: true, mainShowing: false, stripShowing: false,
                               hasMainWindow: true, canOpenWindow: true) == .showStrip)
        #expect(R.launchRepair(isMini: true, mainShowing: false, stripShowing: false,
                               hasMainWindow: true, canOpenWindow: false) == .showMain)
        #expect(R.launchRepair(isMini: false, mainShowing: false, stripShowing: false,
                               hasMainWindow: true, canOpenWindow: true) == .showMain)
        #expect(R.launchRepair(isMini: false, mainShowing: false, stripShowing: false,
                               hasMainWindow: false, canOpenWindow: true) == .openMain)
        #expect(R.launchRepair(isMini: false, mainShowing: false, stripShowing: false,
                               hasMainWindow: false, canOpenWindow: false) == .menuFallback)
    }
}
