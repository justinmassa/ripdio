import Foundation
import Testing
@testable import RIPdioKit

/// The black wash over the blurred art: 42% (the 2014 look) unless the art is light enough that
/// white text would drop under 4.5:1 or white icons under 3:1; never more than 65%.
@Suite struct OverlayOpacityTests {
    /// White on the art after `opacity` black, as a WCAG ratio.
    static func whiteContrast(overArtLuminance l: Double, opacity: Double) -> Double {
        1.05 / (OverlayOpacity.darkened(luminance: l, by: opacity) + 0.05)
    }

    @Test func darkArtKeepsTheTwentyFourteenLook() {
        #expect(OverlayOpacity.required(forBackgroundLuminance: 0.0) == OverlayOpacity.base)
        #expect(OverlayOpacity.required(forBackgroundLuminance: 0.05) == 0.42)
        #expect(OverlayOpacity.base == 0.42)
    }

    @Test func midArtIsRaisedJustEnoughForText() {
        // Mid grey already passes at 42%; a light grey needs more.
        #expect(OverlayOpacity.required(forBackgroundLuminance: RGBColor(hex: "#a0a0a0").relativeLuminance) == 0.42)
        let l = RGBColor(hex: "#e0e0e0").relativeLuminance
        let a = OverlayOpacity.required(forBackgroundLuminance: l)
        #expect(a > 0.42 && a <= 0.65)
        #expect(Self.whiteContrast(overArtLuminance: l, opacity: a) >= 4.5 - 1e-9)
        // Just enough: a point less fails.
        #expect(Self.whiteContrast(overArtLuminance: l, opacity: a - 0.01) < 4.5)
    }

    @Test func nearWhiteArtIsRaisedButStaysUnderTheCap() {
        let a = OverlayOpacity.required(forBackgroundLuminance: 1.0)
        #expect(a > 0.5 && a <= 0.65)
        #expect(Self.whiteContrast(overArtLuminance: 1.0, opacity: a) >= 4.5 - 1e-9)
    }

    @Test func anUnreachableRatioStopsAtSixtyFivePercent() {
        #expect(OverlayOpacity.maximum == 0.65)
        #expect(OverlayOpacity.required(forBackgroundLuminance: 1.0, textMin: 10) == 0.65)
    }

    @Test func iconsAloneCanRaiseIt() {
        // With a lax text minimum the icon minimum decides.
        let a = OverlayOpacity.required(forBackgroundLuminance: 1.0, textMin: 1, iconMin: 3.5)
        #expect(a > 0.42)
        #expect(Self.whiteContrast(overArtLuminance: 1.0, opacity: a) >= 3.5 - 1e-9)
    }

    @Test func luminanceOfPixelsUsesTheUpperPercentile() {
        // 90 black pixels and 10 white: the 90th percentile is white, so text over the light
        // patch still counts.
        var rgba: [UInt8] = []
        for i in 0..<100 { let v: UInt8 = i < 90 ? 0 : 255; rgba += [v, v, v, 255] }
        #expect(OverlayOpacity.backgroundLuminance(rgba: rgba, percentile: 0.9) == 1)
        #expect(OverlayOpacity.backgroundLuminance(rgba: rgba, percentile: 0.5) == 0)
        #expect(OverlayOpacity.backgroundLuminance(rgba: [], percentile: 0.9) == 0)
    }

    @Test func meshUsesItsLightestColor() {
        let l = OverlayOpacity.backgroundLuminance(colors: [RGBColor(hex: "#202020"), RGBColor(hex: "#ffffff")])
        #expect(l == 1)
    }
}
