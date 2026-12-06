import SwiftUI
import RIPdioKit

@main
struct RIPdioApp: App {
    @State private var model = AppModel.make()

    var body: some Scene {
        WindowGroup("RIPdio") {
            MainWindow(model: model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1140, height: 780)
        .commands { ShellCommands(model: model) }
    }
}
