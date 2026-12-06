import AppKit
import RIPdioKit

extension PlayGesture {
    /// Rdio's click modifiers (spec 5.10): Cmd plays now then resumes, Shift adds to the top.
    /// Read at the click, before any await, so a slow track fetch can't change the answer.
    @MainActor static func current() -> PlayGesture {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) { return .command }
        if flags.contains(.shift) { return .shift }
        return .plain
    }
}
