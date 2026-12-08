import SwiftUI
import RIPdioKit

@main
struct RIPdioApp: App {
    @State private var model: AppModel
    @NSApplicationDelegateAdaptor private var appDelegate: RIPdioAppDelegate

    init() {
        let model = AppModel.make()
        _model = State(initialValue: model)
        RIPdioAppDelegate.sharedModel = model
    }

    var body: some Scene {
        Window("RIPdio", id: "main") {
            MainWindow(model: model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1140, height: 780)
        .commands { ShellCommands(model: model) }

        // The mini player strip, in place of the big window (Window ▸ Mini Player, ⌥⌘M). Titled
        // "RIPdio" for Mission Control and ⌘-Tab; its automatic Window-menu item is removed so
        // it only opens through the mode switch.
        Window("RIPdio", id: "mini") {
            MiniPlayerView(model: model)
        }
        // The strip's height is set by its configurator on the window frame
        // (`MiniPlayerLayout`); SwiftUI only keeps a minimum, so it never adds a title-bar band.
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .defaultPosition(.topTrailing)
        .commandsRemoved()
    }
}
