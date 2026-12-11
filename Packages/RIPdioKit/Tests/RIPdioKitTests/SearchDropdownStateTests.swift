import Testing
@testable import RIPdioKit

/// F82: with "pelican" still in the toolbar field, the dropdown re-opened by itself over Now
/// playing when the window came back, and a click elsewhere didn't close it.
@Suite struct SearchDropdownStateTests {
    private func typed(_ text: String = "pelican") -> SearchDropdownState {
        var s = SearchDropdownState()
        s.focusChanged(true)
        s.textEdited()
        return s
    }

    @Test func typingInTheFocusedFieldOpensIt() {
        #expect(typed().isShown(text: "pelican", nowPlaying: false))
    }

    @Test func focusComingBackWithAStaleQueryDoesNotOpenIt() {
        var s = typed()
        s.focusChanged(false)          // the window went to the background
        s.focusChanged(true)           // and came back with the field focused again
        #expect(!s.isShown(text: "pelican", nowPlaying: false))
        s.textEdited()
        #expect(s.isShown(text: "pelican2", nowPlaying: false))
    }

    @Test func aTextChangeWithoutFocusDoesNotOpenIt() {
        var s = SearchDropdownState()
        s.textEdited()
        #expect(!s.isShown(text: "pelican", nowPlaying: false))
    }

    @Test func closingKeepsItClosedUntilTheNextEdit() {
        var s = typed()
        s.close()                      // click outside, Escape, navigating, window inactive
        #expect(!s.isShown(text: "pelican", nowPlaying: false))
        s.textEdited()
        #expect(s.isShown(text: "pelican!", nowPlaying: false))
    }

    @Test func nowPlayingHidesIt() {
        #expect(!typed().isShown(text: "pelican", nowPlaying: true))
    }

    @Test func blankTextHidesIt() {
        #expect(!typed().isShown(text: "   ", nowPlaying: false))
    }

    // MARK: Owner polish: Return on a query left from before

    @Test func returnOnUntouchedTextSearchesIt() {
        var s = typed()
        s.close()                      // a row was picked or a click landed elsewhere
        s.focusChanged(false)
        s.focusChanged(true)           // back in the field, text not edited since
        #expect(!s.isShown(text: "pelican", nowPlaying: false))
        #expect(s.returnQuery(text: "pelican") == "pelican")
    }

    @Test func returnSearchesTheTrimmedTextWhileEditingToo() {
        #expect(typed().returnQuery(text: "  pelican \n") == "pelican")
    }

    @Test func returnDoesNothingWithoutTextOrFocus() {
        var s = SearchDropdownState()
        #expect(s.returnQuery(text: "pelican") == nil)
        s.focusChanged(true)
        #expect(s.returnQuery(text: "   ") == nil)
    }

    /// Where the edited text sits wins over the focus record, either way.
    @Test func theFieldsPlaceOnScreenWinsOverAStaleFocusRecord() {
        let unfocused = SearchDropdownState()
        #expect(unfocused.returnQuery(text: "pelican", editorInSearchField: true) == "pelican")
        #expect(typed().returnQuery(text: "pelican", editorInSearchField: false) == nil)
        #expect(typed().returnQuery(text: "pelican", editorInSearchField: nil) == "pelican")
    }
}
