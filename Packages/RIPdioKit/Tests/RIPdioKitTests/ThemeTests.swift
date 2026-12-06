import Foundation
import Testing
@testable import RIPdioKit

@Suite struct ThemeTests {
    @Test func hexParsesRGB() {
        let c = RGBColor(hex: "#008fd5")
        #expect(abs(c.r - 0) < 0.001)
        #expect(abs(c.g - Double(0x8f) / 255) < 0.001)
        #expect(abs(c.b - Double(0xd5) / 255) < 0.001)
    }

    @Test func hexWithoutHash() {
        let c = RGBColor(hex: "ffffff")
        #expect(c.r == 1 && c.g == 1 && c.b == 1)
    }

    @Test func metrics() {
        #expect(RdioTheme.Metric.playerBarHeight == 91)
        #expect(RdioTheme.Metric.sidebarWidth == 200)
        #expect(RdioTheme.Metric.gridTile == 191)
    }

    // MARK: Semantic tokens (dark mode)

    @Test func semanticTokensHaveLightAndDarkValues() {
        let expected: [(RdioTheme.Semantic, String, String)] = [
            (.page, "#ffffff", "#282a36"),
            (.toolbar, "#e8e9ed", "#21222c"),
            (.sidebar, "#ffffff", "#252733"),
            (.textPrimary, "#32393d", "#f8f8f2"),
            (.textSecondary, "#94999c", "#9aa0bf"),
            (.hairline, "#e1e6e9", "#3b3e51"),
            (.accent, "#008fd5", "#1aa3e8"),
        ]
        for (token, light, dark) in expected {
            #expect(token.light == RGBColor(hex: light), "\(token) light")
            #expect(token.dark == RGBColor(hex: dark), "\(token) dark")
            #expect(token.light.a == 1 && token.dark.a == 1, "\(token) is opaque")
        }
        #expect(RdioTheme.Semantic.allCases.count == 8)
    }

    @Test func selectionIsAccentAtTwelveAndTwentyTwoPercent() {
        let s = RdioTheme.Semantic.selection
        #expect(s.light == RGBColor(hex: "#008fd5").withAlpha(0.12))
        #expect(s.dark == RGBColor(hex: "#1aa3e8").withAlpha(0.22))
    }

    @Test func lightValuesMatchTheClassicTheme() {
        #expect(RdioTheme.Semantic.page.light == RdioTheme.Color.page)
        #expect(RdioTheme.Semantic.toolbar.light == RdioTheme.Color.toolbar)
        #expect(RdioTheme.Semantic.textPrimary.light == RdioTheme.Color.textPrimary)
        #expect(RdioTheme.Semantic.textSecondary.light == RdioTheme.Color.textSecondary)
        #expect(RdioTheme.Semantic.hairline.light == RdioTheme.Color.hairline)
        #expect(RdioTheme.Semantic.accent.light == RdioTheme.Color.accent)
    }

    @Test func resolvesByScheme() {
        #expect(RdioTheme.Semantic.page.resolved(dark: false) == RGBColor(hex: "#ffffff"))
        #expect(RdioTheme.Semantic.page.resolved(dark: true) == RGBColor(hex: "#282a36"))
    }

    @Test func darkTextMeetsWCAGContrast() {
        for surface in [RdioTheme.Semantic.page, .sidebar, .toolbar] {
            let bg = surface.dark
            #expect(Self.contrast(RdioTheme.Semantic.textPrimary.dark, bg) >= 4.5, "primary on \(surface)")
            #expect(Self.contrast(RdioTheme.Semantic.textSecondary.dark, bg) >= 3, "secondary on \(surface)")
        }
        // Sanity check of the helper: black on white is 21:1.
        #expect(abs(Self.contrast(RGBColor(hex: "#000000"), RGBColor(hex: "#ffffff")) - 21) < 0.01)
    }

    @Test func whiteTextOnAccentFillMeetsThreeToOne() {
        // The blue fill behind white text (search row, lit menu item, Play here) is the classic
        // accent in both modes; the brighter dark accent is only for blue text and icons.
        #expect(RdioTheme.Color.accentFill == RdioTheme.Color.accent)
        #expect(Self.contrast(RGBColor(hex: "#ffffff"), RdioTheme.Color.accentFill) >= 3)
    }

    @Test func whiteTextOnTheBlueButtonMeetsThreeToOne() {
        // "PLAY HERE INSTEAD" and the setup buttons: white text on the blue button's top stop
        // (the gradient's lightest point) and on its bottom stop.
        #expect(Self.contrast(RGBColor(hex: "#ffffff"), RdioTheme.Color.blueButtonTop) >= 3)
        #expect(Self.contrast(RGBColor(hex: "#ffffff"), RdioTheme.Color.accent) >= 3)
    }

    /// WCAG 2.x relative luminance: linearise each sRGB channel, then weight.
    static func luminance(_ c: RGBColor) -> Double {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
    }

    /// WCAG 2.x contrast ratio, (L1 + 0.05) / (L2 + 0.05) with L1 the lighter.
    static func contrast(_ a: RGBColor, _ b: RGBColor) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
}
