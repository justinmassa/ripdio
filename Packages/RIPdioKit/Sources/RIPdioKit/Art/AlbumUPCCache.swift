import Foundation

/// Each album's UPC (or the fact that it has none), on disk by album ID, so the blurred
/// background asks Spotify for an album (`/albums/{id}`) once, ever. One small file per album.
public struct AlbumUPCCache: Sendable {
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory.appendingPathComponent("album-upc", isDirectory: true)
    }

    private struct Entry: Codable { let upc: String? }

    /// Nil: never looked up. `.some(nil)`: looked up, and Spotify has no UPC for it.
    public func upc(albumID: String) -> String?? {
        guard let file = file(albumID), let data = try? Data(contentsOf: file),
              let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
        return .some(entry.upc)
    }

    /// Store only what a successful lookup said; a failed lookup must not be remembered.
    public func store(_ upc: String?, albumID: String) {
        guard let file = file(albumID), let data = try? JSONEncoder().encode(Entry(upc: upc)) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// Spotify IDs are base-62; anything else is refused rather than turned into a path.
    private func file(_ albumID: String) -> URL? {
        guard !albumID.isEmpty, albumID.count <= 64,
              albumID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return directory.appendingPathComponent("\(albumID).json")
    }
}
