import Foundation

/// What an art view shows: only a cover loaded for the URL it shows now (F88). SwiftUI keeps a
/// view, and its state, in place when the item at its position changes (Home's rows key tiles
/// by position), and a load for the old URL can finish after the new one. A cover is held with
/// the URL it was loaded for, so neither can put one item's art on another.
public struct ArtSlot<Image> {
    private var held: (url: URL, image: Image)?

    public init() {}

    /// The cover loaded for `url`; nil when what's held belongs to another URL, or none is.
    public func image(for url: URL?) -> Image? {
        guard let url, let held, held.url == url else { return nil }
        return held.image
    }

    /// Keeps `image` as the cover for `url`.
    public mutating func store(_ image: Image, for url: URL) {
        held = (url, image)
    }
}
