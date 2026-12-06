import Foundation
import Testing
@testable import RIPdioKit

@Suite struct DiscoveryCacheTests {
    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ripdio-dc-\(UUID().uuidString)")
    }

    /// The Recommendations feed is account data: sign-out deletes its file, and the app builds the
    /// feed on the very URL `removeAccountData` deletes.
    @Test func accountKeysIncludeRecommendationsFeed() throws {
        #expect(DiscoveryCache.accountKeys.contains(DiscoveryCache.Key.recommendationsFeed))
        #expect(DiscoveryCache.Key.recommendationsFeed == "recommendations-feed")
        let dir = tempDir()
        let cache = DiscoveryCache(directory: dir)
        let url = cache.fileURL(DiscoveryCache.Key.recommendationsFeed)
        #expect(url.lastPathComponent == "recommendations-feed.json")
        #expect(url.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: url)
        cache.store(["x"], key: DiscoveryCache.Key.genre("jazz"))
        cache.removeAccountData()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        // Genre pages hold no account data.
        #expect(cache.load([String].self, key: DiscoveryCache.Key.genre("jazz")) != nil)
    }

    /// "More" saves the longer list without restarting its 24-hour clock.
    @Test func replaceKeepsTheStoredDate() {
        let dir = tempDir()
        let clock = LockedBox(Date(timeIntervalSince1970: 1_000_000))
        let cache = DiscoveryCache(directory: dir, now: { clock.value })
        let album = Album(id: "a", name: "A", uri: "spotify:album:a", artists: [], images: [])
        cache.store(LazyAlbums(albums: [album], pending: [ExternalAlbum(artist: "X", title: "Y", releaseDate: nil, upc: nil)]),
                    key: "trending-everyone")
        clock.mutate { $0 = $0.addingTimeInterval(3_600) }
        cache.replace(LazyAlbums(albums: [album, album], pending: []), key: "trending-everyone")
        let hit = cache.load(LazyAlbums.self, key: "trending-everyone")
        #expect(hit?.value.albums.count == 2)
        #expect(hit?.age == 3_600)
        // With nothing stored yet, replace stores with today's date.
        cache.replace(LazyAlbums(albums: [album], pending: []), key: "genre-jazz")
        #expect(cache.load(LazyAlbums.self, key: "genre-jazz")?.age == 0)
    }
}
