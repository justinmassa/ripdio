import Foundation

/// Which row of RIPdio's own "+" menu is lit and whether its one submenu is open, driven by the
/// pointer the way a native Mac menu is (owner polish 2026-12-10): one row lit at a time; resting
/// on the submenu's row opens it; moving onto another row lights that row at once and closes the
/// submenu after a short grace (`closeDelay`) unless the pointer reaches the submenu first, so a
/// diagonal move across a lower row into the submenu keeps it open. Leaving the menu altogether
/// leaves an open submenu open, as on the Mac.
public struct HoverMenuState: Equatable, Sendable {
    /// The grace before a submenu closes after the pointer moves to another row, in seconds.
    public static let closeDelay: Double = 0.3

    /// The parent row that opens the submenu.
    public let submenuRow: String
    /// The lit row of the main menu, if any. Stays on the submenu's row while the submenu is open
    /// and the pointer is in it or outside the menu.
    public private(set) var highlighted: String?
    /// The lit row inside the submenu, if any.
    public private(set) var submenuHighlighted: String?
    public private(set) var submenuOpen = false
    public private(set) var pointerInSubmenu = false
    /// Counts scheduled closes; only the latest one may close the submenu.
    public private(set) var closeGeneration = 0

    public init(submenuRow: String) { self.submenuRow = submenuRow }

    /// The pointer entered a main-menu row. Returns a close to schedule (`closeFired(_:)` after
    /// `closeDelay`) when an open submenu should go.
    /// - Parameter enabled: false for a disabled row ("Add to playlist" with no playlists):
    ///   it lights nothing and opens nothing, but still closes an open submenu.
    public mutating func entered(row: String, enabled: Bool = true) -> Int? {
        highlighted = enabled ? row : nil
        // On a main-menu row the pointer has left the submenu, even if its exit never arrived.
        pointerInSubmenu = false
        submenuHighlighted = nil
        if row == submenuRow {
            closeGeneration += 1   // cancels a pending close
            if enabled { submenuOpen = true; return nil }
        }
        guard submenuOpen else { return nil }
        closeGeneration += 1
        return closeGeneration
    }

    /// The pointer left a main-menu row (to another row, the submenu or outside the menu).
    public mutating func exited(row: String) {
        guard highlighted == row else { return }   // another row already took the light
        if row == submenuRow, submenuOpen { return }   // the open submenu keeps its row lit
        highlighted = nil
    }

    /// The pointer entered the submenu: it stays open and its parent row is the lit one.
    public mutating func enteredSubmenu() {
        guard submenuOpen else { return }
        pointerInSubmenu = true
        closeGeneration += 1
        highlighted = submenuRow
    }

    public mutating func exitedSubmenu() {
        pointerInSubmenu = false
        submenuHighlighted = nil
    }

    public mutating func entered(submenuRow row: String) {
        guard submenuOpen else { return }
        submenuHighlighted = row
    }

    public mutating func exited(submenuRow row: String) {
        if submenuHighlighted == row { submenuHighlighted = nil }
    }

    /// A close scheduled by `entered(row:)` came due. Ignored if a later move superseded it or the
    /// pointer is in the submenu.
    public mutating func closeFired(_ generation: Int) {
        guard generation == closeGeneration, !pointerInSubmenu, submenuOpen else { return }
        submenuOpen = false
        submenuHighlighted = nil
    }

    /// Opens the submenu with no pointer (the DEBUG preview's forced hover).
    public mutating func forceOpen() {
        submenuOpen = true
        highlighted = submenuRow
    }
}
