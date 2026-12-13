import Foundation

/// What `AlbumLabels` needs from MusicBrainz; `MusicBrainzLookup` is the real one.
public protocol AlbumLabelLooking: Sendable {
    func releaseLabels(barcode: String) async throws -> [RecordLabel]
    func releaseLabels(artist: String, title: String) async throws -> [RecordLabel]
}

extension MusicBrainzLookup: AlbumLabelLooking {}

/// The record labels behind an album: asks by barcode first, then by artist and title.
/// Answers are kept on disk (found 30 days, none found 7; older ones are dropped whenever the
/// file is written). A failed lookup returns no labels and keeps nothing, so the next ask tries again.
public actor AlbumLabels {
    static let hitTTL: TimeInterval = 30 * 86400
    static let missTTL: TimeInterval = 7 * 86400

    private struct Entry: Codable { var labels: [RecordLabel]; var storedAt: Date }

    private let musicBrainz: any AlbumLabelLooking
    private let fileURL: URL
    private let now: @Sendable () -> Date
    private var cache: [String: Entry]

    public init(musicBrainz: any AlbumLabelLooking,
                cacheDirectory: URL = SpotifyResolver.defaultCacheDirectory,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.musicBrainz = musicBrainz
        self.fileURL = cacheDirectory.appendingPathComponent("album-labels.json")
        self.now = now
        if let data = try? Data(contentsOf: fileURL),
           let loaded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            cache = loaded
        } else {
            cache = [:]
        }
    }

    public func labels(for album: Album) async -> [RecordLabel] {
        if let e = cache[album.id], isFresh(e) { return e.labels }
        do {
            var found: [RecordLabel] = []
            if let upc = album.upc, !upc.isEmpty {
                found = try await musicBrainz.releaseLabels(barcode: upc)
            }
            if found.isEmpty, let artist = album.artists.first?.name {
                found = try await musicBrainz.releaseLabels(artist: artist, title: album.name)
            }
            cache[album.id] = Entry(labels: found, storedAt: now())
            persist()
            return found
        } catch {
            return []
        }
    }

    private func isFresh(_ e: Entry) -> Bool {
        now().timeIntervalSince(e.storedAt) <= (e.labels.isEmpty ? Self.missTTL : Self.hitTTL)
    }

    /// Writes the cache, first dropping entries past their time.
    private func persist() {
        cache = cache.filter { isFresh($0.value) }
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(cache) { try? data.write(to: fileURL, options: .atomic) }
    }
}
