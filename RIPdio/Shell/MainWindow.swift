import AppKit
import SwiftUI
import RIPdioKit

/// The whole window: toolbar row, sidebar and content, remote bar, player bar.
struct MainWindow: View {
    let model: AppModel
    @State private var suggestions = SearchSuggestions()

    var body: some View {
        VStack(spacing: 0) {
            ShellToolbar(model: model)
                .zIndex(1)
            HStack(spacing: 0) {
                Sidebar(model: model)
                ContentArea(model: model)
            }
            if case .remote(let device) = model.coordinator.mode {
                RemoteBar(deviceName: device) { model.coordinator.playHereInstead() }
            }
            PlayerBar(model: model)
        }
        .overlay(alignment: .topLeading) { searchDropdown }
        .overlay { ActionMenuHost(model: model) }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 940, minHeight: 600)
        .background(Color(RdioTheme.Color.page))
        .background(WindowConfigurator())
        .environment(\.artDataLoader, model.artLoader)
        .task { model.start() }
        .task(id: model.searchText) { await suggestions.update(model.searchText, catalog: model.catalog) }
        .onChange(of: model.route) { model.actionMenu = nil }
        .task(id: model.coordinator.nowPlaying?.album?.id) {
            await model.refreshBlur(for: model.coordinator.nowPlaying)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refreshLibraryIfStale() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            model.willTerminate()
        }
    }
}

extension MainWindow {
    /// Shown under the toolbar's search field while it has focus and text.
    @ViewBuilder private var searchDropdown: some View {
        if model.searchFieldFocused, !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            SearchDropdown(model: model, suggestions: suggestions)
                .padding(.leading, ShellToolbar.searchFieldLeading)
                .padding(.top, RdioTheme.Metric.toolbarHeight - 6)
        }
    }
}

/// The content area: the current route, the error strip, and the now-playing overlay.
private struct ContentArea: View {
    let model: AppModel

    var body: some View {
        ZStack(alignment: .top) {
            RouteView(model: model)
            // Library actions never fail silently: their errors take the strip first.
            if let error = model.actionError {
                ErrorStrip(error: error, action: {}, dismiss: { model.actionError = nil })
            } else if let error = model.library.lastError {
                ErrorStrip(error: error, action: {}, dismiss: { model.library.lastError = nil })
            } else if let error = model.coordinator.lastError {
                ErrorStrip(error: error) { model.navigate(.settings) }
            }
            if model.showNowPlaying {
                NowPlayingPlaceholder(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(RdioTheme.Color.page))
    }
}

/// Stand-in for every route until later tasks add real screens.
struct RoutePlaceholder: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(model.route.title)
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(Color(RdioTheme.Color.textPrimary))
            if !model.isSpotifyConfigured {
                SetUpSpotifyNote { model.navigate(.settings) }
            }
            Spacer()
        }
        .padding(.leading, 40)
        .padding(.top, 22)
        .padding(.trailing, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Shown when no Spotify Client ID is stored. Onboarding arrives in a later task.
private struct SetUpSpotifyNote: View {
    let open: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text("RIPdio plays music through your Spotify account.")
                .font(.system(size: 13))
                .foregroundStyle(Color(RdioTheme.Color.textSecondary))
            Button(action: open) {
                Text("Set up Spotify")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(RdioTheme.Color.textPrimary))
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
                .foregroundStyle(Color(RdioTheme.Color.textPrimary))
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
        .frame(height: 32)
        .background(Color(KitColor(hex: "#f2f4f5")))
        .overlay(alignment: .bottom) { Color(RdioTheme.Color.hairline).frame(height: 1) }
    }
}

/// Full-window now playing comes in a later task; for now Cmd-U shows the art and a close button.
private struct NowPlayingPlaceholder: View {
    let model: AppModel

    var body: some View {
        ZStack(alignment: .topTrailing) {
            BlurredArtBackground(source: model.blurSource ?? .mesh([]))
            VStack(alignment: .leading, spacing: 6) {
                Text("UP NEXT")
                    .font(.system(size: RdioTheme.Metric.sectionHeaderSize))
                    .foregroundStyle(.white.opacity(0.6))
                Text(model.coordinator.queue.current?.title ?? "Nothing playing")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(.white)
            }
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let track = model.coordinator.nowPlaying {
                SpotifyAttribution(uri: track.uri, background: .dark)
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            Button { model.showNowPlaying = false } label: {
                Image(systemName: Icons.close)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(14)
            .accessibilityLabel("Close now playing")
        }
    }
}

/// Window chrome AppKit has to do: hidden title, full-size content, and the traffic lights
/// re-centred in the 41pt toolbar row.
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ConfiguringView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class ConfiguringView: NSView {
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.backgroundColor = .white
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
