import Foundation

/// When the toolbar search's dropdown shows (F82): only while the field is focused and the person
/// has edited its text since it got focus. Focus coming back on its own (the window returning to
/// the front) never opens it with the stale query; clicking outside, Escape, navigating, the
/// window going inactive and Now playing close it until the next edit.
public struct SearchDropdownState: Equatable, Sendable {
    public private(set) var focused = false
    public private(set) var editing = false

    public init() {}

    /// The field gained or lost focus. Either way nothing shows until the next edit.
    public mutating func focusChanged(_ isFocused: Bool) {
        focused = isFocused
        editing = false
    }

    /// The text changed. Counts as editing only while the field has focus.
    public mutating func textEdited() {
        if focused { editing = true }
    }

    /// Closes the dropdown; the field may keep its focus and text.
    public mutating func close() { editing = false }

    /// What Return in the field searches for: its current text whenever the field has focus and
    /// holds any, edited or not (owner polish: Return on a query left from before did nothing).
    /// Nil when there is nothing to search or the key isn't the search field's.
    ///
    /// - Parameter editorInSearchField: whether the text being edited sits where the search field
    ///   is on screen; nil when that can't be told (then the focus record decides). When known it
    ///   wins, so a stale focus record neither drops Return nor takes it from another field.
    public func returnQuery(text: String, editorInSearchField: Bool? = nil) -> String? {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (editorInSearchField ?? focused) && !q.isEmpty ? q : nil
    }

    public func isShown(text: String, nowPlaying: Bool) -> Bool {
        focused && editing && !nowPlaying && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
