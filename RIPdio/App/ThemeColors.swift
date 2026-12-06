import AppKit
import SwiftUI
import RIPdioKit

extension Color {
    /// A fixed color: the same in light and dark mode. Use for surfaces that are deliberately white
    /// or dark in both modes (player bar, now playing, controls drawn over cover art).
    init(_ rgb: KitColor) {
        self.init(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b, opacity: rgb.a)
    }

    /// A page, text or chrome color that follows the window's appearance (light or dark).
    /// Backed by an `NSColor` dynamic provider, so switching appearance repaints without a rebuild.
    static func rdio(_ token: RdioTheme.Semantic) -> Color {
        Color(nsColor: .rdio(token))
    }

    /// An app-only light/dark pair (chrome details not in `RdioTheme.Semantic`).
    static func dynamic(light: KitColor, dark: KitColor) -> Color {
        Color(nsColor: .dynamic(light: light, dark: dark))
    }
}

extension NSColor {
    static func rdio(_ token: RdioTheme.Semantic) -> NSColor {
        dynamic(light: token.light, dark: token.dark)
    }

    static func dynamic(light: KitColor, dark: KitColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
        }
    }
}

/// App-only shades not in `RdioTheme` (chrome details sampled from the 2014 Mac app). Light values
/// are the classic Rdio ones; dark values are RIPdio's, chosen to sit on the dark palette.
enum ShellColor {
    static let toolbarHairline = Color.dynamic(light: KitColor(hex: "#c9ced2"), dark: KitColor(hex: "#191a22"))
    static let toolbarTop = Color.dynamic(light: KitColor(hex: "#eceef1"), dark: KitColor(hex: "#272833"))
    static let controlBorder = Color.dynamic(light: KitColor(hex: "#b8c3c9"), dark: KitColor(hex: "#44475a"))
    static let controlIcon = Color.dynamic(light: KitColor(hex: "#7d878d"), dark: KitColor(hex: "#a4a9c4"))
    /// Rdio's bordered-button gradient, top and bottom.
    static let borderedTop = Color.dynamic(light: KitColor(hex: "#ffffff"), dark: KitColor(hex: "#383a4a"))
    static let borderedBottom = Color.dynamic(light: KitColor(hex: "#f5f7fa"), dark: KitColor(hex: "#30323f"))
    /// A pressed-in segment.
    static let pressed = Color.dynamic(light: KitColor(hex: "#e3e8eb"), dark: KitColor(hex: "#1e1f29"))
    /// Text field capsules (toolbar search, Favorites filter).
    static let field = Color.dynamic(light: KitColor(hex: "#ffffff"), dark: KitColor(hex: "#313343"))
    /// Menus, the search dropdown and the drag card.
    static let popover = Color.dynamic(light: KitColor(hex: "#ffffff"), dark: KitColor(hex: "#303241"))
    /// The 1pt border around a popover.
    static let popoverBorder = Color.dynamic(light: KitColor(hex: "#c9ced2"), dark: KitColor(hex: "#44475a"))
    /// A hovered row inside a popover.
    static let popoverHover = Color.dynamic(light: KitColor(hex: "#f2f4f5"), dark: KitColor(hex: "#3a3d4f"))
    /// The error strip under the toolbar.
    static let strip = Color.dynamic(light: KitColor(hex: "#f2f4f5"), dark: KitColor(hex: "#303241"))

    // Fixed (same in both modes): dark surfaces and the blue button.
    static let playerFallback = Color(KitColor(hex: "#2a2f33"))
    static let blueButtonTop = Color(RdioTheme.Color.blueButtonTop)
    static let blueButtonBorder = Color(KitColor(hex: "#0070a8"))
}

/// Applies `Settings.appearance` to the whole app via `NSApp.appearance`, and again whenever the
/// setting changes. In DEBUG, `-RIPdioAppearance dark|light|system` wins over the setting.
@MainActor
final class AppearanceController {
    static let shared = AppearanceController()
    private var observer: NSObjectProtocol?
    private var lastApplied: AppearanceMode?

    func start() {
        apply()
        guard observer == nil else { return }
        // Settings writes go to the standard defaults; re-read on every change (cheap, deduped).
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
    }

    private func apply() {
        var mode = Settings(defaults: .standard).appearance
        #if DEBUG
        if let o = AppearanceMode.launchOverride(in: CommandLine.arguments) { mode = o }
        #endif
        guard mode != lastApplied else { return }
        lastApplied = mode
        NSApp.appearance = switch mode {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: nil
        }
    }
}
