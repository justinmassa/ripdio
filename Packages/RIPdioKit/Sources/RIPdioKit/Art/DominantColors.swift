import CoreGraphics
import Foundation

/// The `count` dominant colors of an image, most common first.
///
/// Downsamples to 32x32 and runs k-means with farthest-point initialization, so the
/// same image always yields the same colors.
public func dominantColors(of cgImage: CGImage, count: Int = 3) -> [RGBColor] {
    let k = max(1, count)
    let side = 32
    var bytes = [UInt8](repeating: 0, count: side * side * 4)
    let drew: Bool = bytes.withUnsafeMutableBytes { buf in
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: buf.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: side * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        return true
    }
    guard drew else { return Array(repeating: RGBColor(r: 0, g: 0, b: 0), count: k) }

    // Premultiplied against an opaque assumption; un-premultiply partially transparent pixels.
    var pixels: [(Double, Double, Double)] = []
    pixels.reserveCapacity(side * side)
    for i in 0..<(side * side) {
        let a = Double(bytes[i * 4 + 3]) / 255
        guard a > 0 else { continue }
        pixels.append((min(1, Double(bytes[i * 4]) / 255 / a),
                       min(1, Double(bytes[i * 4 + 1]) / 255 / a),
                       min(1, Double(bytes[i * 4 + 2]) / 255 / a)))
    }
    guard !pixels.isEmpty else { return Array(repeating: RGBColor(r: 0, g: 0, b: 0), count: k) }

    func dist(_ p: (Double, Double, Double), _ c: (Double, Double, Double)) -> Double {
        let dr = p.0 - c.0, dg = p.1 - c.1, db = p.2 - c.2
        return dr * dr + dg * dg + db * db
    }

    // Farthest-point initialization, starting from the first pixel.
    var centers = [pixels[0]]
    while centers.count < k {
        var best = pixels[0], bestD = -1.0
        for p in pixels {
            let d = centers.map { dist(p, $0) }.min() ?? 0
            if d > bestD { bestD = d; best = p }
        }
        centers.append(best)
    }

    var sizes = [Int](repeating: 0, count: k)
    for _ in 0..<12 {
        var sums = [(Double, Double, Double)](repeating: (0, 0, 0), count: k)
        sizes = [Int](repeating: 0, count: k)
        for p in pixels {
            var bi = 0, bd = Double.infinity
            for (i, c) in centers.enumerated() {
                let d = dist(p, c)
                if d < bd { bd = d; bi = i }
            }
            sums[bi] = (sums[bi].0 + p.0, sums[bi].1 + p.1, sums[bi].2 + p.2)
            sizes[bi] += 1
        }
        var moved = false
        for i in 0..<k where sizes[i] > 0 {
            let n = Double(sizes[i])
            let c = (sums[i].0 / n, sums[i].1 / n, sums[i].2 / n)
            if dist(c, centers[i]) > 1e-9 { moved = true }
            centers[i] = c
        }
        if !moved { break }
    }

    return centers.enumerated()
        .sorted { sizes[$0.offset] != sizes[$1.offset] ? sizes[$0.offset] > sizes[$1.offset] : $0.offset < $1.offset }
        .map { RGBColor(r: $0.element.0, g: $0.element.1, b: $0.element.2) }
}
