import RIPdioKit

/// Another framework imported by the app files (via SwiftUI/AppKit) also declares an `RGBColor`,
/// and `RIPdioKit.RGBColor` resolves to the `RIPdioKit` enum, so app files name the Kit's color
/// through this alias.
typealias KitColor = RGBColor
