import Foundation

/// What an art view shows: only art loaded for what it shows now (F88). SwiftUI keeps a view,
/// and its state, in place when the item at its position changes (Home's rows key tiles by
/// position), and a load for the old item can finish after the new one. Art is held with the
/// key it was loaded for (a cover's URL, a playlist's ID and version), so neither can put one
/// item's art on another.
public struct HeldArt<Key: Equatable, Art> {
    private var held: (key: Key, art: Art)?

    public init() {}

    /// The art loaded for `key`; nil when what's held belongs to another key, or none is.
    public func art(for key: Key?) -> Art? {
        guard let key, let held, held.key == key else { return nil }
        return held.art
    }

    /// Keeps `art` as what was loaded for `key`.
    public mutating func store(_ art: Art, for key: Key) {
        held = (key, art)
    }
}

/// A single cover, held with its URL.
public typealias ArtSlot<Image> = HeldArt<URL, Image>

extension HeldArt where Key == URL {
    /// The cover loaded for `url`; nil when what's held belongs to another URL, or none is.
    public func image(for url: URL?) -> Art? { art(for: url) }
}
