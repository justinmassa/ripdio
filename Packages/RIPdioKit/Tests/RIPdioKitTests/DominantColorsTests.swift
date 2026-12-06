import CoreGraphics
import Foundation
import Testing
@testable import RIPdioKit

/// Vertical bands of pure colors; widths are fractions of `size`.
func bandImage(_ bands: [(RGBColor, Double)], size: Int = 120) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    var x = 0.0
    for (c, frac) in bands {
        ctx.setFillColor(red: c.r, green: c.g, blue: c.b, alpha: 1)
        ctx.fill(CGRect(x: x * Double(size), y: 0, width: frac * Double(size) + 1, height: Double(size)))
        x += frac
    }
    return ctx.makeImage()!
}

let red = RGBColor(r: 1, g: 0, b: 0)
let green = RGBColor(r: 0, g: 1, b: 0)
let blue = RGBColor(r: 0, g: 0, b: 1)

func close(_ a: RGBColor, _ b: RGBColor, _ tol: Double = 0.12) -> Bool {
    abs(a.r - b.r) < tol && abs(a.g - b.g) < tol && abs(a.b - b.b) < tol
}

@Suite struct DominantColorsTests {
    @Test func threeBandsYieldThreeColors() {
        let colors = dominantColors(of: bandImage([(red, 1.0 / 3), (green, 1.0 / 3), (blue, 1.0 / 3)]))
        #expect(colors.count == 3)
        for target in [red, green, blue] {
            #expect(colors.contains { close($0, target) })
        }
    }

    @Test func sortedByClusterSizeDescending() {
        let colors = dominantColors(of: bandImage([(blue, 0.2), (red, 0.5), (green, 0.3)]))
        #expect(colors.count == 3)
        #expect(close(colors[0], red))
        #expect(close(colors[1], green))
        #expect(close(colors[2], blue))
    }

    @Test func deterministic() {
        let img = bandImage([(red, 0.4), (green, 0.35), (blue, 0.25)])
        #expect(dominantColors(of: img) == dominantColors(of: img))
    }

    @Test func solidImageStillReturnsRequestedCount() {
        let colors = dominantColors(of: bandImage([(red, 1)]))
        #expect(colors.count == 3)
        #expect(colors.allSatisfy { close($0, red) })
    }
}
