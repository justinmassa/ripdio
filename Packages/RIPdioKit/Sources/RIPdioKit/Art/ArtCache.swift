import CryptoKit
import Foundation

/// Disk cache for downloaded art, least-recently-used eviction past `limitBytes`.
public actor ArtCache {
    public static let defaultLimitBytes: Int64 = 500 * 1024 * 1024

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RIPdio/art", isDirectory: true)
    }

    private let directory: URL
    private let limitBytes: Int64
    private let session: URLSession

    public init(directory: URL = ArtCache.defaultDirectory,
                limitBytes: Int64 = ArtCache.defaultLimitBytes,
                session: URLSession = .shared) {
        self.directory = directory
        self.limitBytes = limitBytes
        self.session = session
    }

    /// Cached bytes for `url`, downloading on first use.
    public func data(for url: URL) async throws -> Data {
        let file = path(for: url)
        if let d = try? Data(contentsOf: file) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return d
        }
        let (d, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try d.write(to: file, options: .atomic)
        evictIfNeeded()
        return d
    }

    /// Total bytes currently on disk.
    public func cachedSize() -> Int64 {
        entries().reduce(0) { $0 + $1.size }
    }

    private func path(for url: URL) -> URL {
        let hash = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hash)
    }

    private func entries() -> [(url: URL, size: Int64, date: Date)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        return urls.compactMap { u in
            guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return nil }
            return (u, Int64(v.fileSize ?? 0), v.contentModificationDate ?? .distantPast)
        }
    }

    private func evictIfNeeded() {
        var all = entries().sorted { $0.date < $1.date }
        var total = all.reduce(0) { $0 + $1.size }
        while total > limitBytes, all.count > 1 {
            let oldest = all.removeFirst()
            try? FileManager.default.removeItem(at: oldest.url)
            total -= oldest.size
        }
    }
}
