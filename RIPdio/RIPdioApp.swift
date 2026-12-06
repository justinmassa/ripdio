import SwiftUI
import RIPdioKit

@main
struct RIPdioApp: App {
    @State private var model = AppModel.make()

    var body: some Scene {
        Window("RIPdio", id: "main") {
            MainWindow(model: model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1140, height: 780)
        .commands { ShellCommands(model: model) }
    }
}
