import AppKit
import SwiftUI
import RIPdioKit

/// The whole window: toolbar row, sidebar and content, remote (or following-Spotify) bar, player bar.
struct MainWindow: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var suggestions = SearchSuggestions()
    private var chrome: ChromeStyle { ChromeStyle(modern: model.modernChrome) }

    var body: some View {
        VStack(spacing: 0) {
            if chrome == .classic {
                ShellToolbar(model: model)
                    .zIndex(1)
            }
            HStack(spacing: 0) {
                Sidebar(model: model)
                ContentArea(model: model)
            }
            // While now playing covers them, the sidebar and page are out of VoiceOver and the
            // focus loop (now playing itself, added below, stays in both).
            .accessibilityHidden(model.showNowPlaying)
            .disabled(model.showNowPlaying)
            // Now playing covers everything between the toolbar and the player bar (refs #21, #23).
            .overlay { NowPlayingHost(model: model) }
            // Modern look: the glass toolbar floats over the top of the sidebar and content, which
            // get a matching top inset so pages start below it and scroll underneath.
            .safeAreaInset(edge: .top, spacing: 0) {
                if chrome == .modern { Color.clear.frame(height: RdioTheme.Metric.toolbarHeight) }
            }
            .overlay(alignment: .top) {
                if chrome == .modern { ShellToolbar(model: model) }
            }
            if case .remote(let device) = model.coordinator.mode {
                RemoteBar(deviceName: device) { model.coordinator.playHereInstead() }
            } else if model.coordinator.isFollowingSpotify {
                FollowingSpotifyBar { model.coordinator.backToQueue() }
            }
            PlayerBar(model: model)
        }
        .overlay(alignment: .topLeading) { searchDropdown }
        .overlay { ActionMenuHost(model: model) }
        // The same for everything under the setup wizard.
        .accessibilityHidden(model.showOnboarding)
        .disabled(model.showOnboarding)
        .overlay {
            if model.showOnboarding { OnboardingFlow(model: model) }
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 940, minHeight: 600)
        .background(Color.rdio(.page))
        .background(WindowConfigurator { model.attachMainWindow($0) })
        .onAppear {
            // The model opens the mini player strip through SwiftUI's openWindow.
            model.mainViewAppeared(openWindow)
        }
        .environment(\.artDataLoader, model.artLoader)
        .task { model.start() }
        .task(id: model.searchText) { await suggestions.update(model.searchText, catalog: model.catalog) }
        .onChange(of: model.route) {
            model.actionMenu = nil
            // Back and forward change the route without `navigate` (F82).
            model.searchDropdown.close()
        }
        .onAppear { model.installSearchClickMonitor() }
        // The window going to the background closes the dropdown; focus coming back never
        // reopens it (`SearchDropdownState`).
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            model.searchDropdown.close()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if let window = note.object as? NSWindow, window === model.mainWindow { model.searchDropdown.close() }
        }
        .task(id: model.coordinator.nowPlaying?.album.map(AppModel.blurKey)) {
            await model.refreshBlur(for: model.coordinator.nowPlaying)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            model.willTerminate()
        }
    }
}

extension MainWindow {
    /// Shown under the toolbar's search field while it has focus and is being edited (F82).
    @ViewBuilder private var searchDropdown: some View {
        if model.isSearchDropdownShown {
            SearchDropdown(model: model, suggestions: suggestions)
                .background(GlobalFrameReader { model.searchDropdownFrame = $0 })
                .padding(.leading, ShellToolbar.searchFieldLeading)
                .padding(.top, RdioTheme.Metric.toolbarHeight - 6)
        }
    }
}

/// The content area: the error strip, then the current route below it. The strip takes its own
/// room, so a page's title starts under it, never behind it.
private struct ContentArea: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            strip
            RouteView(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // A page wider than its room (a row of fixed-size tiles) overflows and is clipped here,
        // never pushing the window's stack wider than the window, which centres it and cuts the
        // sidebar off at the left.
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .background(Color.rdio(.page))
    }

    @ViewBuilder private var strip: some View {
        Group {
            // Library actions never fail silently: their errors take the strip first.
            if let error = model.actionError {
                ErrorStrip(error: error, action: { model.navigate(.settings) }, dismiss: { model.actionError = nil })
            } else if model.waitingForSpotifyPermission {
                // Songs still play (over Connect); this says why Spotify's app isn't driven.
                ErrorStrip(error: UserFacingError(message: UserFacingError.permissionWaitingMessage,
                                                  actionTitle: "Ask again"),
                           action: { model.askSpotifyPermissionAgain() })
            } else if let error = model.library.lastError {
                ErrorStrip(error: error, action: {}, dismiss: { model.library.lastError = nil })
            } else if let error = model.library.loadError {
                ErrorStrip(error: error, action: { model.navigate(.settings) },
                           dismiss: { model.library.loadError = nil })
            } else if model.route.isDiscovery, let error = model.discovery.error {
                // A cause fixed in Spotify setup opens it; anything else retries.
                ErrorStrip(error: error,
                           action: { if error.action != nil { model.navigate(.settings) } else { model.discovery.retry() } },
                           dismiss: { model.discovery.error = nil })
            } else if let error = model.coordinator.lastError {
                ErrorStrip(error: error) { model.navigate(.settings) }
            }
        }
    }
}

/// Shows now playing over the sidebar and content with a short fade; none with Reduce Motion on.
private struct NowPlayingHost: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if model.showNowPlaying {
                NowPlayingView(model: model)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.showNowPlaying)
    }
}

/// Stand-in for every route until later tasks add real screens.
struct RoutePlaceholder: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(model.route.title)
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(Color.rdio(.textPrimary))
            if !model.isSpotifyConfigured {
                SetUpSpotifyNote { model.showOnboarding = true }
            } else if !model.isSignedIn {
                SetUpSpotifyNote(text: "Sign in to Spotify first. RIPdio plays music through your Spotify account.",
                                 button: "Sign in to Spotify") { model.navigate(.settings) }
            }
            Spacer()
        }
        .padding(.leading, 40)
        .padding(.top, 22)
        .padding(.trailing, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Shown when no Spotify Client ID is stored (opens the setup wizard), or when signed out.
private struct SetUpSpotifyNote: View {
    var text = "RIPdio plays music through your Spotify account."
    var button = "Set up Spotify"
    let open: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textSecondary))
            Button(action: open) {
                Text(button)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.rdio(.textPrimary))
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(BorderedFill().clipShape(RoundedRectangle(cornerRadius: 4)))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(ShellColor.controlBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }
}

private struct ErrorStrip: View {
    let error: UserFacingError
    let action: () -> Void
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Text(error.message)
                .font(.system(size: 12))
                .foregroundStyle(Color.rdio(.textPrimary))
            if let title = error.actionTitle {
                Button(title, action: action)
                    .buttonStyle(.link)
                    .font(.system(size: 12))
            }
            Spacer(minLength: 0)
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: Icons.close).font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(ShellColor.controlIcon)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 4)
        // A long message (the permission one) wraps to a second line instead of being cut.
        .frame(minHeight: 32)
        .background(ShellColor.strip)
        .overlay(alignment: .bottom) { Color.rdio(.hairline).frame(height: 1) }
    }
}

/// Window chrome AppKit has to do: hidden title, full-size content, and the traffic lights
/// re-centred in the 41pt toolbar row.
struct WindowConfigurator: NSViewRepresentable {
    /// Called with the window once the view is in it (the model keeps it to hide and show it).
    var onWindow: @MainActor (NSWindow) -> Void = { _ in }

    func makeNSView(context: Context) -> NSView {
        let view = ConfiguringView()
        view.onWindow = onWindow
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class ConfiguringView: NSView {
        var onWindow: @MainActor (NSWindow) -> Void = { _ in }
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            AppearanceController.shared.start()
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.backgroundColor = .rdio(.page)
            window.title = "RIPdio"
            let names: [Notification.Name] = [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                                              NSWindow.didExitFullScreenNotification, NSWindow.didBecomeKeyNotification,
                                              NSWindow.didResignKeyNotification]
            for name in names {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.centerTrafficLights() }
                })
            }
            centerTrafficLights()
            DispatchQueue.main.async { [weak self] in self?.centerTrafficLights() }
            onWindow(window)
        }

        /// Moves close/minimise/zoom so their centres sit halfway down the toolbar row.
        private func centerTrafficLights() {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            let rowCenterFromTop = RdioTheme.Metric.toolbarHeight / 2
            for kind in kinds {
                guard let button = window.standardWindowButton(kind), let bar = button.superview else { continue }
                let h = bar.bounds.height
                let size = button.frame.size
                let fromTop = rowCenterFromTop - size.height / 2
                let y = bar.isFlipped ? fromTop : h - fromTop - size.height
                button.setFrameOrigin(NSPoint(x: button.frame.origin.x, y: max(0, y)))
            }
        }
    }
}
