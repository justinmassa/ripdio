import AppKit
import SwiftUI
import RIPdioKit

/// The unified top row: traffic lights, back/forward, pill search, name menu and rAIdio sparkle.
struct ShellToolbar: View {
    @Bindable var model: AppModel
    @FocusState private var searchFocused: Bool

    /// Room left of the controls for the window's traffic lights.
    static let trafficLightInset: CGFloat = 82
    /// Where the search field starts: inset, back/forward pair (27+1+27), spacing.
    static let searchFieldLeading: CGFloat = trafficLightInset + 55 + 10

    private var style: ChromeStyle { ChromeStyle(modern: model.modernChrome) }

    var body: some View {
        HStack(spacing: 10) {
            backForward
            searchField
            Spacer(minLength: 12)
            nameMenu
            sparkle
        }
        .padding(.leading, Self.trafficLightInset)
        .padding(.trailing, 16)
        .frame(height: RdioTheme.Metric.toolbarHeight)
        .frame(maxWidth: .infinity)
        .rdioToolbarChrome(style)
        .onChange(of: model.searchFocusRequest) { searchFocused = true }
        .onChange(of: model.searchDismissRequest) { searchFocused = false }
        .onChange(of: searchFocused) { _, f in model.searchDropdown.focusChanged(f) }
        .onChange(of: model.searchText) { model.searchDropdown.textEdited() }
    }

    private var backForward: some View {
        HStack(spacing: 0) {
            navButton(Icons.back, enabled: model.canGoBack, label: "Back") { model.goBack() }
            ShellColor.controlBorder.frame(width: 1, height: 22)
            navButton(Icons.forward, enabled: model.canGoForward, label: "Forward") { model.goForward() }
        }
        .rdioToolbarControl(style, in: RoundedRectangle(cornerRadius: style == .modern ? 11 : 4))
    }

    private func navButton(_ symbol: String, enabled: Bool, label: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ShellColor.controlIcon.opacity(enabled ? 1 : 0.45))
                .frame(width: 27, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: Icons.search)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ShellColor.controlIcon)
            TextField("", text: $model.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textPrimary))
                .focused($searchFocused)
                .onSubmit {
                    model.submitSearch()
                    searchFocused = false   // hand Space and the arrow keys back to playback
                }
                .onExitCommand { model.dismissSearch() }
                .accessibilityLabel("Search")
        }
        .padding(.horizontal, 9)
        .frame(width: 250, height: 24)
        .rdioToolbarControl(style, in: Capsule(), fill: ShellColor.field)
        .background(GlobalFrameReader { model.searchFieldFrame = $0 })
    }

    private var nameMenu: some View {
        Menu {
            Button("Settings") { model.navigate(.settings) }
            Button("Sign out") { model.signOut() }
                .disabled(!model.isSignedIn && model.userName == nil)
        } label: {
            HStack(spacing: 8) {
                // Signed in but the name not loaded yet (Spotify's daily limit, no connection).
                Text(model.userName ?? (model.isSignedIn ? "Spotify" : "Not signed in"))
                    .font(.system(size: 13))
                    .foregroundStyle(Color.rdio(.textSecondary))
                ShellColor.controlBorder.frame(width: 1, height: 16)
                Image(systemName: Icons.caret)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Color.rdio(.textSecondary))
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .modernGlass(style, horizontalPadding: 12)
    }

    private var sparkle: some View {
        Button { model.navigate(.raidio) } label: {
            Image(systemName: Icons.sparkle)
                .font(.system(size: 14))
                .foregroundStyle(model.route == .raidio ? Color.rdio(.accent) : ShellColor.controlIcon)
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modernGlass(style, horizontalPadding: 2)
        .padding(.leading, 6)
        .accessibilityLabel("rAIdio")
        .help("rAIdio")
    }
}

/// Rdio's bordered-button fill: white fading to #f5f7fa (a slate pair in dark mode).
struct BorderedFill: View {
    var body: some View {
        LinearGradient(colors: [ShellColor.borderedTop, ShellColor.borderedBottom], startPoint: .top, endPoint: .bottom)
    }
}

/// Lets the custom toolbar row drag the window and double-click to zoom, like a real title bar.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.performZoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}

/// Reports its view's frame in window coordinates (top-left origin) when it appears and changes.
struct GlobalFrameReader: View {
    let report: (CGRect) -> Void

    var body: some View {
        GeometryReader { g in
            let frame = g.frame(in: .global)
            Color.clear
                .onAppear { report(frame) }
                .onChange(of: frame) { _, f in report(f) }
        }
    }
}
