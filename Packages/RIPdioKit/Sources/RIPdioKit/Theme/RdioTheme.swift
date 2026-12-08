import Foundation

/// A plain sRGB color, 0...1 per channel, with an opacity (`a`, 1 unless set). The app target
/// bridges it to SwiftUI `Color`.
public struct RGBColor: Sendable, Equatable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    /// The same color at another opacity.
    public func withAlpha(_ a: Double) -> RGBColor { RGBColor(r: r, g: g, b: b, a: a) }

    /// Accepts "#rrggbb" or "rrggbb". Malformed input yields black.
    public init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else {
            self.init(r: 0, g: 0, b: 0)
            return
        }
        self.init(r: Double((v >> 16) & 0xFF) / 255,
                  g: Double((v >> 8) & 0xFF) / 255,
                  b: Double(v & 0xFF) / 255)
    }
}

public enum RdioTheme {
    public enum Color {
        public static let accent = RGBColor(hex: "#008fd5")
        /// The blue fill behind white text, in both light and dark mode (white on it is 3.6:1;
        /// white on the dark-mode accent would be 2.8:1).
        public static let accentFill = accent
        /// Top stop of the blue button gradient (bottom stop: `accent`). Rdio's CSS used
        /// `#1ea1e3`; white on that is 2.9:1, so it is darkened to `#1496da` (3.3:1).
        public static let blueButtonTop = RGBColor(hex: "#1496da")
        public static let textPrimary = RGBColor(hex: "#32393d")
        public static let textSecondary = RGBColor(hex: "#94999c")
        public static let hairline = RGBColor(hex: "#e1e6e9")
        public static let toolbar = RGBColor(hex: "#e8e9ed")
        public static let page = RGBColor(hex: "#ffffff")
        public static let success = RGBColor(hex: "#2cb34f")
        public static let explicit = RGBColor(hex: "#cc4747")
    }

    /// Page, text and chrome colors with a light value (classic Rdio, identical to `Color`) and a
    /// dark value (RIPdio's optional dark mode: very dark grey with a slight cool blue-violet tint, same
    /// Rdio blue accent). The player bar,
    /// now playing and blurred backgrounds are dark in both modes and do not use these.
    public enum Semantic: String, CaseIterable, Sendable {
        case page, toolbar, sidebar, textPrimary, textSecondary, hairline, accent, selection

        public var light: RGBColor {
            switch self {
            case .page: Color.page
            case .toolbar: Color.toolbar
            case .sidebar: Color.page
            case .textPrimary: Color.textPrimary
            case .textSecondary: Color.textSecondary
            case .hairline: Color.hairline
            case .accent: Color.accent
            case .selection: Color.accent.withAlpha(0.12)
            }
        }

        public var dark: RGBColor {
            switch self {
            case .page: RGBColor(hex: "#282a36")
            case .toolbar: RGBColor(hex: "#21222c")
            case .sidebar: RGBColor(hex: "#252733")
            case .textPrimary: RGBColor(hex: "#f8f8f2")
            case .textSecondary: RGBColor(hex: "#9aa0bf")
            case .hairline: RGBColor(hex: "#3b3e51")
            case .accent: RGBColor(hex: "#1aa3e8")
            case .selection: RGBColor(hex: "#1aa3e8").withAlpha(0.22)
            }
        }

        public func resolved(dark isDark: Bool) -> RGBColor { isDark ? dark : light }
    }

    public enum Metric {
        public static let sidebarWidth: Double = 200
        public static let toolbarHeight: Double = 42
        public static let playerBarHeight: Double = 92
        public static let trackRowHeight: Double = 68
        public static let gridTile: Double = 191
        public static let gridGutter: Double = 30
        public static let albumHeaderArt: Double = 80
        public static let rowArt: Double = 36
        public static let sectionHeaderSize: Double = 10
    }
}
