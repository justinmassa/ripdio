import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import SwiftUI
import RIPdioKit

extension EnvironmentValues {
    /// Fetches art bytes through the app's disk cache. Nil in previews and tests.
    @Entry var artDataLoader: ArtDataLoader?
}

/// Blur and darkening for the player bar and now playing.
enum BlurStyle {
    static let radius: Double = 40
    /// Black over the blurred art. The 2014 app darkened far less than 2013 (task 18 sampled the
    /// references), so this was lowered from 0.55. Don't go below 0.42: over pure white art the
    /// white title is then 3:1 (the 85% time labels 2.6:1, the 50% icons 1.8:1). Owner call.
    static let overlayOpacity: Double = 0.42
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

    var body: some View {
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
            Color.black.opacity(BlurStyle.overlayOpacity)
        }
        .clipped()
        .task(id: source) {
            guard case .image(let url) = source, let loader else { blurred = nil; return }
            blurred = await BlurredImageCache.shared.blurred(url, loader: loader)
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

    func cached(_ url: URL) -> CGImage? { images[url] }

    func blurred(_ url: URL, loader: ArtDataLoader) async -> CGImage? {
        if let hit = images[url] { return hit }
        guard let data = try? await loader.load(url),
              let image = await Self.blur(data) else { return nil }
        images[url] = image
        return image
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
