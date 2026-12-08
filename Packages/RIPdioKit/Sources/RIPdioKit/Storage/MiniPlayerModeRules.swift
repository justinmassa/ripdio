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
}
