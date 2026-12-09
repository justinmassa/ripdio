import AppKit
import SwiftUI
import RIPdioKit

/// A cover, shown exactly as Spotify serves it: square, unframed, no rounding, tint or blur.
/// Loads through the app's art cache; a hairline-grey square stands in until it arrives.
/// Only a cover loaded for `url` ever shows (`ArtSlot`, F88): a view reused at the same position
/// for another item, or a load for the old URL finishing late, can't show another item's art.
/// A failed load is tried again (`ArtRetry`, F91), first with `fallbacks` (the same cover's
/// other sizes), so one failed fetch doesn't leave the grey square until the URL changes.
struct ArtImage: View {
    let url: URL?
    var fallbacks: [URL] = []
    @Environment(\.artDataLoader) private var loader
    @State private var slot = ArtSlot<NSImage>()

    var body: some View {
        Color.rdio(.hairline).overlay {
            if let image = slot.image(for: url) ?? url.flatMap(ArtMemoryCache.shared.image) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            }
        }
        .clipped()
        // Keyed on the fallbacks too: a song first known with one size (Spotify's app) and then
        // with all of them (the library) has the same first URL, and must still get its fallbacks.
        // The cover held for `url` stays on screen meanwhile.
        .task(id: [url].compactMap { $0 } + fallbacks) {
            guard let url, let loader else { return }
            if slot.image(for: url) != nil { return }
            let urls = [url] + fallbacks.filter { $0 != url }
            let loaded = await ArtRetry.load(urls) { await ArtMemoryCache.shared.load($0, loader: loader) }
            // A task SwiftUI cancelled (the URL changed) never stores.
            guard !Task.isCancelled, let loaded else { return }
            slot.store(loaded.image, for: url)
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
