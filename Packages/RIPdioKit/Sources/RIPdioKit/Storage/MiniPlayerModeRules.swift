/// The mini player's mode decisions, kept apart from AppKit so they can be tested. The app feeds in
/// what it can see (the mode, whether the big window exists or is showing, whether a living view
/// can open a window) and does what comes back. The rule throughout: the mode only changes once
/// the window for the new mode is there, and RIPdio never ends up showing nothing.
public enum MiniPlayerModeRules {
    /// Leaving mini mode ("Back to full app", ⌥⌘M, the strip's close button).
    public enum ExitStep: Equatable, Sendable {
        /// The big window exists (hidden): show it, leave mini mode, close the strip.
        case showMain
        /// No big window: open one and stay in mini mode until it arrives; the mode changes and
        /// the strip closes only then.
        case openMain
        /// Nothing can open a window: stay as is (the strip keeps working).
        case stayMini
    }

    public static func exit(hasMainWindow: Bool, canOpenWindow: Bool) -> ExitStep {
        if hasMainWindow { return .showMain }
        return canOpenWindow ? .openMain : .stayMini
    }

    /// A strip window appeared (opened on purpose, or brought back by macOS).
    public enum StripStep: Equatable, Sendable {
        /// Mini mode: it is the strip.
        case keep
        /// Not mini mode and the big window is there: close the stray strip.
        case close
        /// Not mini mode and no big window: open the big window first, then close the strip, so
        /// RIPdio is never left with no window.
        case openMainThenClose
    }

    public static func stripAppeared(isMini: Bool, hasMainWindow: Bool) -> StripStep {
        if isMini { return .keep }
        return hasMainWindow ? .close : .openMainThenClose
    }

    /// The check a moment after launch: something must be on screen.
    public enum LaunchRepair: Equatable, Sendable {
        case none
        /// Mini mode with no strip: open the strip.
        case showStrip
        /// Show the existing big window (and leave mini mode).
        case showMain
        /// No big window exists: open one.
        case openMain
        /// No living view can open a window: ask the app's Window menu for the big window.
        case menuFallback
    }

    public static func launchRepair(isMini: Bool, mainShowing: Bool, stripShowing: Bool,
                                    hasMainWindow: Bool, canOpenWindow: Bool) -> LaunchRepair {
        if mainShowing || stripShowing { return .none }
        if isMini, canOpenWindow { return .showStrip }
        if hasMainWindow { return .showMain }
        return canOpenWindow ? .openMain : .menuFallback
    }

    // MARK: Closing and reopening the big window (F58, F45)

    /// RIPdio is a player: closing its window never quits it (QA checklist "Cmd-W"). The music
    /// keeps playing and the Dock icon brings the window back.
    public static let terminatesAfterLastWindowClosed = false

    /// What Cmd-W or the close button does to the big window.
    public enum CloseStep: Equatable, Sendable {
        /// Hide it (ordered out, still alive): it comes back on the same page.
        case hide
        /// Let it close: a full-screen window ordered out would leave an empty Space behind.
        case close
    }

    public static func closeMain(isFullScreen: Bool) -> CloseStep {
        isFullScreen ? .close : .hide
    }

    /// The Dock icon was clicked.
    public enum ReopenStep: Equatable, Sendable {
        /// Mini mode: show the strip.
        case showStrip
        /// Show the big window, hidden or not.
        case showMain
        /// No big window: open one.
        case openMain
        /// No big window and nothing of RIPdio's can open one: let AppKit's own reopen run.
        case systemDefault
    }

    public static func reopen(isMini: Bool, hasMainWindow: Bool, canOpenWindow: Bool) -> ReopenStep {
        if isMini { return .showStrip }
        if hasMainWindow { return .showMain }
        return canOpenWindow ? .openMain : .systemDefault
    }

    /// Quitting with the big window hidden (mini mode, or closed with Cmd-W): it is put back in the
    /// window list, still transparent, so macOS remembers it as open and the next launch shows a
    /// window (F45).
    public static func keepForRestore(hasMainWindow: Bool, mainVisible: Bool) -> Bool {
        hasMainWindow && !mainVisible
    }
}
