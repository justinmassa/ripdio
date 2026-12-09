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

    // F58: Cmd-W hides the big window and RIPdio keeps running; the Dock icon brings it back.

    @Test func closingTheBigWindowHidesItAndKeepsRIPdioRunning() {
        #expect(R.closeMain(isFullScreen: false) == .hide)
        // A full-screen window really closes (hiding it would leave an empty Space); the Dock
        // icon then opens a new one.
        #expect(R.closeMain(isFullScreen: true) == .close)
        #expect(R.terminatesAfterLastWindowClosed == false)
    }

    @Test func theDockIconBringsBackWhatWasThere() {
        #expect(R.reopen(isMini: true, hasMainWindow: true, canOpenWindow: true) == .showStrip)
        #expect(R.reopen(isMini: false, hasMainWindow: true, canOpenWindow: true) == .showMain)
        #expect(R.reopen(isMini: false, hasMainWindow: true, canOpenWindow: false) == .showMain)
        #expect(R.reopen(isMini: false, hasMainWindow: false, canOpenWindow: true) == .openMain)
        // Nothing of RIPdio's can open it: AppKit's own reopen runs (SwiftUI opens its window).
        #expect(R.reopen(isMini: false, hasMainWindow: false, canOpenWindow: false) == .systemDefault)
    }

    @Test func aHiddenBigWindowIsKeptForTheNextLaunch() {
        // Mini mode, or closed with Cmd-W: put back in the window list so macOS reopens it (F45).
        #expect(R.keepForRestore(hasMainWindow: true, mainVisible: false))
        #expect(!R.keepForRestore(hasMainWindow: true, mainVisible: true))
        #expect(!R.keepForRestore(hasMainWindow: false, mainVisible: false))
    }
}
