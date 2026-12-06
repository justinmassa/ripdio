import AppKit
import SwiftUI
import RIPdioKit

/// A cover, shown exactly as Spotify serves it: square, unframed, no rounding, tint or blur.
/// Loads through the app's art cache; a hairline-grey square stands in until it arrives.
struct ArtImage: View {
    let url: URL?
    @Environment(\.artDataLoader) private var loader
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Color(RdioTheme.Color.hairline)
            if let image = image ?? url.flatMap(ArtMemoryCache.shared.image) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            }
        }
        .clipped()
        .task(id: url) {
            guard let url, let loader else { image = nil; return }
            image = await ArtMemoryCache.shared.load(url, loader: loader)
        }
    }
}

/// Decoded covers, so scrolling back up a long grid doesn't re-decode.
@MainActor
final class ArtMemoryCache {
    static let shared = ArtMemoryCache()
    private let cache = NSCache<NSURL, NSImage>()

    init() { cache.countLimit = 600 }

    func image(_ url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }

    func load(_ url: URL, loader: ArtDataLoader) async -> NSImage? {
        if let hit = image(url) { return hit }
        guard let data = try? await loader.load(url), let img = NSImage(data: data) else { return nil }
        cache.setObject(img, forKey: url as NSURL)
        return img
    }
}
