import Foundation

/// How much black goes over the blurred art behind the player bar and now playing. The 2014 app
/// darkened lightly, so the wash starts at `base`; a light album raises it just enough that white
/// text keeps 4.5:1 and white icons 3:1 against the art, up to `maximum`. (Very light art can
/// still fall short at the cap; that is accepted to keep the art visible.)
public enum OverlayOpacity {
    public static let base = 0.42
    public static let maximum = 0.65

    /// The opacity for art whose (upper-percentile) WCAG relative luminance is `l`, 0...1.
    public static func required(forBackgroundLuminance l: Double,
                                textMin: Double = 4.5, iconMin: Double = 3) -> Double {
        let needed = max(needed(l, ratio: textMin), needed(l, ratio: iconMin))
        return min(max(needed, base), maximum)
    }

    /// Smallest black opacity that leaves white at `ratio` over art of luminance `l`.
    private static func needed(_ l: Double, ratio: Double) -> Double {
        let maxLum = 1.05 / ratio - 0.05
        let v = encode(min(max(l, 0), 1))
        guard maxLum < l, v > 0 else { return 0 }
        return 1 - encode(maxLum) / v
    }

    /// Luminance after `a` black over art of luminance `l` (black over a color scales its
    /// encoded sRGB channels by 1 - a).
    static func darkened(luminance l: Double, by a: Double) -> Double {
        decode((1 - a) * encode(l))
    }

    /// The luminance at `percentile` (0...1) of RGBA8 pixels, so a light patch under the text
    /// counts even when the rest of the art is dark. 0 for no pixels.
    public static func backgroundLuminance(rgba: [UInt8], percentile: Double = 0.9) -> Double {
        let n = rgba.count / 4
        guard n > 0 else { return 0 }
        var lums = (0..<n).map { i in
            RGBColor(r: Double(rgba[i * 4]) / 255, g: Double(rgba[i * 4 + 1]) / 255,
                     b: Double(rgba[i * 4 + 2]) / 255).relativeLuminance
        }
        lums.sort()
        let index = min(n - 1, max(0, Int((Double(n) * percentile).rounded(.down))))
        return lums[index]
    }

    /// A mesh fallback: its lightest color (the mesh shows each color at full strength somewhere).
    public static func backgroundLuminance(colors: [RGBColor]) -> Double {
        colors.map(\.relativeLuminance).max() ?? 0
    }

    static func decode(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    static func encode(_ l: Double) -> Double { l <= 0.0031308 ? l * 12.92 : 1.055 * pow(l, 1 / 2.4) - 0.055 }
}

extension RGBColor {
    /// WCAG 2.x relative luminance (alpha ignored).
    public var relativeLuminance: Double {
        0.2126 * OverlayOpacity.decode(r) + 0.7152 * OverlayOpacity.decode(g) + 0.0722 * OverlayOpacity.decode(b)
    }
}
