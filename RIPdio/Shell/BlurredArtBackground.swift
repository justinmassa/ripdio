import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import SwiftUI
import RIPdioKit

extension EnvironmentValues {
    /// Fetches art bytes through the app's disk cache. Nil in previews and tests.
    @Entry var artDataLoader: ArtDataLoader?
}

/// Blur radius for the player bar and now playing. The black over the art is per album:
/// `OverlayOpacity` (Kit) starts at 0.42, the light 2014 look, and raises it for light art so
/// white text keeps 4.5:1 and icons 3:1, up to 0.65.
enum BlurStyle {
    static let radius: Double = 40
}

/// Blurred, darkened album art behind the player bar and now playing (spec 5.9).
/// `.image` is a non-Spotify copy, blurred here; `.mesh` paints the cover's dominant colors.

struct BlurredArtBackground: View {
    let source: BlurSource
    @Environment(\.artDataLoader) private var loader
    @State private var blurred: CGImage?

    init(source: BlurSource) {
        self.source = source
    }

    /// Measured once per album: the cached blur's luminance, or the mesh's lightest color.
    private var overlay: Double {
        switch source {
        case .image(let url):
            BlurredImageCache.shared.luminance(url).map { OverlayOpacity.required(forBackgroundLuminance: $0) }
                ?? OverlayOpacity.base
        case .mesh(let colors):
            OverlayOpacity.required(forBackgroundLuminance: OverlayOpacity.backgroundLuminance(colors: colors))
        }
    }

    var body: some View {
        // The fill-mode art reports a size larger than its box; drawn as an overlay of a
        // flexible clear view, it always takes exactly the space it is given.
        Color.clear.overlay {
            layers
        }
        .clipped()
        .allowsHitTesting(false)
        .task(id: source) {
            guard case .image(let url) = source, let loader else { blurred = nil; return }
            blurred = await BlurredImageCache.shared.blurred(url, loader: loader)
        }
    }

    @ViewBuilder private var layers: some View {
        ZStack {
            switch source {
            case .image(let url):
                if let image = blurred ?? BlurredImageCache.shared.cached(url) {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ShellColor.playerFallback
                }
            case .mesh(let colors):
                ColorMesh(colors: colors)
            }
            Color.black.opacity(overlay)
        }
    }
}

/// Soft color field for `.mesh`: a MeshGradient on macOS 15, a diagonal gradient on 14.
private struct ColorMesh: View {
    let colors: [KitColor]

    var body: some View {
        let cs = colors.map { Color($0) }
        if cs.isEmpty {
            ShellColor.playerFallback
        } else if #available(macOS 15.0, *) {
            MeshGradient(width: 3, height: 3,
                         points: [[0, 0], [0.5, 0], [1, 0],
                                  [0, 0.5], [0.5, 0.5], [1, 0.5],
                                  [0, 1], [0.5, 1], [1, 1]],
                         colors: [0, 1, 2, 1, 2, 0, 2, 0, 1].map { cs[$0 % cs.count] })
        } else {
            LinearGradient(colors: cs.count == 1 ? [cs[0], cs[0]] : cs,
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

/// One blurred CGImage per URL, kept for the life of the app.
@MainActor
final class BlurredImageCache {
    static let shared = BlurredImageCache()
    private var images: [URL: CGImage] = [:]
    /// Upper-percentile luminance of each blurred image, for the overlay's darkness.
    private var luminances: [URL: Double] = [:]

    func cached(_ url: URL) -> CGImage? { images[url] }
    func luminance(_ url: URL) -> Double? { luminances[url] }

    func blurred(_ url: URL, loader: ArtDataLoader) async -> CGImage? {
        if let hit = images[url] { return hit }
        guard let data = try? await loader.load(url),
              let image = await Self.blur(data) else { return nil }
        luminances[url] = await Self.luminance(image)
        images[url] = image
        return image
    }

    /// Draws the image at 32x32 and takes the 90th-percentile luminance.
    @concurrent
    private static func luminance(_ image: CGImage) async -> Double {
        let side = 32
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = bytes.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drawn ? OverlayOpacity.backgroundLuminance(rgba: bytes, percentile: 0.9) : 0
    }

    @concurrent
    private static func blur(_ data: Data) async -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let input = CIImage(cgImage: cg)
        let filter = CIFilter.gaussianBlur()
        // Clamp first so the edges don't blur toward transparent black, then crop back.
        filter.inputImage = input.clampedToExtent()
        filter.radius = Float(BlurStyle.radius)
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        return CIContext(options: [.useSoftwareRenderer: false]).createCGImage(output, from: input.extent)
    }
}
