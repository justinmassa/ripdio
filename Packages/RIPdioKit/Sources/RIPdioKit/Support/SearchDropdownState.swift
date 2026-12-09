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

    public func isShown(text: String, nowPlaying: Bool) -> Bool {
        focused && editing && !nowPlaying && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
