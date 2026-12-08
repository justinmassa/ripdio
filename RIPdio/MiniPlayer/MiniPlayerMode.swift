import SwiftUI

/// The strip's fixed size (spec: about 460 by 64, from the player bar's metrics).
enum MiniPlayerMetric {
    static let width: CGFloat = 460
    static let height: CGFloat = 64
    /// The tallest the flip side gets: the strip row, the hairline, five songs and a little space.
    static var flippedMaxHeight: CGFloat {
        height + MiniUpNextMetric.hairline + CGFloat(MiniUpNextMetric.limit) * MiniUpNextMetric.rowHeight
            + MiniUpNextMetric.bottomPadding
    }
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
    weak var model: AppModel?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model?.handleReopen() ?? true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Windows closing from here on are the quit, not the person leaving mini mode.
        model?.isTerminating = true
        return .terminateNow
    }

    /// One window, as before the strip existed: closing the big window quits RIPdio. In mini mode
    /// the big window is only hidden, and leaving mini mode shows it before the strip closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
