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
}
