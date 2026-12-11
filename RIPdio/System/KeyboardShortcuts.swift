import AppKit
import SwiftUI

/// Rdio's keyboard (spec 5.10): Space play/pause, `[` `]` and the arrow keys for previous/next,
/// Cmd-U now playing (Escape closes it), Cmd-F search. Plain keys pass through while a text
/// field is being edited.
@MainActor
final class KeyboardShortcuts {
    private weak var model: AppModel?
    private var monitor: Any?

    private enum Key {
        static let space: UInt16 = 49
        static let leftBracket: UInt16 = 33
        static let rightBracket: UInt16 = 30
        static let left: UInt16 = 123
        static let right: UInt16 = 124
        static let u: UInt16 = 32
        static let f: UInt16 = 3
        static let escape: UInt16 = 53
        static let returnKey: UInt16 = 36
        static let keypadEnter: UInt16 = 76
    }

    init(model: AppModel) {
        self.model = model
    }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let flags = event.modifierFlags
            let windowNumber = event.windowNumber
            let used = MainActor.assumeIsolated {
                self?.handle(keyCode: keyCode, flags: flags, windowNumber: windowNumber) ?? false
            }
            return used ? nil : event
        }
    }

    /// True when the event was used.
    private func handle(keyCode: UInt16, flags: NSEvent.ModifierFlags, windowNumber: Int) -> Bool {
        guard let model, let window = NSApp.keyWindow, window.windowNumber == windowNumber else { return false }
        // The setup wizard covers the window: its own fields and buttons get every key, and
        // nothing reaches the player or the page underneath. (The menu items check too.)
        guard !model.showOnboarding else { return false }
        let mods = flags.intersection([.command, .option, .control, .shift])

        if mods == .command {
            switch keyCode {
            case Key.u: model.toggleNowPlaying(); return true
            case Key.f: model.focusSearch(); return true
            default: return false
            }
        }
        // Return in the toolbar search field always opens the results page for its text, edited
        // or not (owner polish). Not while an input method is composing: Return commits that.
        if mods.isEmpty, keyCode == Key.returnKey || keyCode == Key.keypadEnter,
           window === model.mainWindow, let editor = window.firstResponder as? NSTextView,
           !editor.hasMarkedText() {
            return model.submitSearchFromReturn(editor: editor)
        }
        guard mods.isEmpty, !(window.firstResponder is NSText) else { return false }
        // A focused grid (collection view) moves its selection with the arrows; let it.
        // Up/Down are never taken, so lists keep them. Space always plays/pauses.
        if keyCode == Key.left || keyCode == Key.right, window.firstResponder is NSCollectionView {
            return false
        }
        // Escape closes now playing, unless the "+" menu is open (it closes that first).
        if keyCode == Key.escape {
            guard model.showNowPlaying, model.actionMenu == nil else { return false }
            model.showNowPlaying = false
            return true
        }
        let c = model.coordinator
        switch keyCode {
        case Key.space: c.togglePlay()
        case Key.leftBracket, Key.left: c.previous()
        case Key.rightBracket, Key.right: c.next()
        default: return false
        }
        return true
    }
}

/// Menu items for the same actions, so they're discoverable from the menu bar.
struct ShellCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // The menu bar's openWindow outlives every window: the model's last way to open the big
        // window when none exists (F45).
        let _ = model.registerCommandsOpenWindow(openWindow)
        // Single window: a File menu with Close (Cmd-W) only, never New Window. On current macOS a
        // lone `Window` scene gets no File menu at all, so the group is filled explicitly.
        CommandGroup(replacing: .newItem) {
            Button("Close") {
                let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
                // The strip hides its standard close button, so closing it is the mode switch.
                if let window, window === model.miniWindow {
                    model.exitMiniPlayer()
                } else if let window, window === model.mainWindow {
                    // Hidden, not closed: RIPdio and the music keep going (F58).
                    model.closeMainWindow()
                } else {
                    window?.performClose(nil)
                }
            }
            .keyboardShortcut("w", modifiers: .command)
        }
        CommandGroup(replacing: .saveItem) {}
        CommandGroup(replacing: .appSettings) {
            Button("Settings\u{2026}") {
                guard !model.showOnboarding else { return }
                model.showMainWindow()
                model.navigate(.settings)
            }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(model.showOnboarding)
        }
        CommandGroup(after: .appInfo) {
            Button("How RIPdio works") {
                guard !model.showOnboarding else { return }
                model.showMainWindow()
                model.navigate(.howItWorks)
            }
                .disabled(model.showOnboarding)
            Button("Check for updates\u{2026}") { Updater.shared.checkForUpdates() }
                .disabled(!Updater.shared.isEnabled)
                .help(Updater.shared.isEnabled ? "" : "Updates turn on with the first signed release")
        }
        CommandGroup(before: .windowArrangement) {
            MiniPlayerCommand(model: model)
            Divider()
        }
        CommandMenu("Controls") {
            Button("Play/pause") { model.coordinator.togglePlay() }
            Button("Next") { model.coordinator.next() }
            Button("Previous") { model.coordinator.previous() }
            // RIPdio doesn't watch phones or speakers; this brings Spotify back after one took over.
            Button("Move Spotify to This Mac") { model.coordinator.playOnThisMac() }
            Divider()
            // Both do nothing while the setup wizard is open (see AppModel).
            Button("Now playing") { model.toggleNowPlaying() }
                .keyboardShortcut("u", modifiers: .command)
                .disabled(model.showOnboarding)
            Button("Search") { model.focusSearch() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(model.showOnboarding)
        }
    }
}
