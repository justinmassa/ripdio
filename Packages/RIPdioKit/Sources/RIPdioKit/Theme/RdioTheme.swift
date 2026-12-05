import Foundation

/// A plain sRGB color, 0...1 per channel. The app target bridges it to SwiftUI `Color`.
public struct RGBColor: Sendable, Equatable {
    public let r: Double
    public let g: Double
    public let b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = r; self.g = g; self.b = b
    }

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
        public static let textPrimary = RGBColor(hex: "#32393d")
        public static let textSecondary = RGBColor(hex: "#94999c")
        public static let hairline = RGBColor(hex: "#e1e6e9")
        public static let toolbar = RGBColor(hex: "#e8e9ed")
        public static let page = RGBColor(hex: "#ffffff")
        public static let success = RGBColor(hex: "#2cb34f")
        public static let explicit = RGBColor(hex: "#cc4747")
    }

    public enum Metric {
        public static let sidebarWidth: Double = 200
        public static let toolbarHeight: Double = 41
        public static let playerBarHeight: Double = 91
        public static let trackRowHeight: Double = 68
        public static let gridTile: Double = 191
        public static let gridGutter: Double = 30
        public static let albumHeaderArt: Double = 80
        public static let rowArt: Double = 36
        public static let sectionHeaderSize: Double = 10
    }
}
