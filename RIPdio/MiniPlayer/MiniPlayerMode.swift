import SwiftUI
import RIPdioKit

/// The strip's fixed size (spec: about 460 by 64, from the player bar's metrics).
enum MiniPlayerMetric {
    static let width: CGFloat = 460
    /// The window frame's height unflipped (`MiniPlayerLayout`, the one source of truth).
    static let height = CGFloat(MiniPlayerLayout.stripHeight)
    /// The window's frame autosave name: where the strip was is remembered across quits.
    static let frameAutosaveName = "RIPdioMiniPlayer"
}

/// Window ▸ Mini Player (⌥⌘M), checked while the strip shows.
struct MiniPlayerCommand: View {
    let model: AppModel

    var body: some View {
        Toggle("Mini Player", isOn: Binding(get: { model.isMiniPlayer },
                                            set: { _ in model.toggleMiniPlayer() }))
            .keyboardShortcut("m", modifiers: [.option, .command])
            .disabled(model.showOnboarding)
    }
}

/// Opens the strip from the app delegate (Dock icon) and keeps the mode across quits.
@MainActor
final class RIPdioAppDelegate: NSObject, NSApplicationDelegate {
    /// Set where the model is made (`RIPdioApp.init`), not by a window's view: a launch that shows
    /// only the strip must still have it.
    static var sharedModel: AppModel?
    var model: AppModel? { Self.sharedModel }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Polling, keys, Now Playing, the app-activation observer (the launch repair's second look,
        // F45) and the quota-lift timer start here, not only from a window's view: a background or
        // login launch may make no window at all (second review I-3). `start()` runs once.
        model?.start()
        // Never nothing on screen: a moment after launch, the big window or the strip must show.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.model?.checkSomethingShows()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model?.handleReopen() ?? true
    }

    /// The big window's view says the same; this one runs even when that window is gone.
    func applicationWillTerminate(_ notification: Notification) {
        model?.willTerminate()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Windows closing from here on are the quit, not the person leaving mini mode.
        model?.prepareForQuit()
        return .terminateNow
    }

    /// A player keeps running with no window (QA checklist "Cmd-W", F58): Cmd-W and the close
    /// button only hide the big window, and the Dock icon brings it back (`handleReopen`).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MiniPlayerModeRules.terminatesAfterLastWindowClosed
    }
}
