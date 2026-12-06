import SwiftUI
import RIPdioKit

extension Color {
    init(_ rgb: KitColor) {
        self.init(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b, opacity: 1)
    }
}

/// App-only shades not in `RdioTheme` (chrome details sampled from the 2014 Mac app).
enum ShellColor {
    static let toolbarHairline = Color(KitColor(hex: "#c9ced2"))
    static let controlBorder = Color(KitColor(hex: "#b8c3c9"))
    static let controlIcon = Color(KitColor(hex: "#7d878d"))
    static let playerFallback = Color(KitColor(hex: "#2a2f33"))
    static let blueButtonTop = Color(KitColor(hex: "#1ea1e3"))
    static let blueButtonBorder = Color(KitColor(hex: "#0070a8"))
}
