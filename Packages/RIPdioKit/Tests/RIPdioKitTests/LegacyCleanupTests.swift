import Foundation
import Testing
@testable import RIPdioKit

@Suite struct LegacyCleanupTests {
    private func rig() throws -> (KeychainStore, UserDefaults, URL, () -> Void) {
        let name = "ripdio.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ripdio-legacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("discovery"), withIntermediateDirectories: true)
        let store = KeychainStore(service: "app.ripdio.tests.\(UUID().uuidString)")
        return (store, d, dir, {
            d.removePersistentDomain(forName: name)
            store.deleteItem()
            try? FileManager.default.removeItem(at: dir)
        })
    }

    private func touch(_ url: URL) throws { try Data("x".utf8).write(to: url) }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func cleanupRemovesEverything() throws {
        let (store, d, dir, done) = try rig()
        defer { done() }
        let disc = dir.appendingPathComponent("discovery")
        try store.set("keep", for: .spotifyClientID)
        try store.setRaw("lfm", for: "lastfmAPIKey")
        d.set("bob", forKey: "lastfmUsername")
        d.set("rob", forKey: "listenBrainzUsername")
        for f in ["lastfm-listeners.json", "spotify-new-releases.json"] { try touch(dir.appendingPathComponent(f)) }
        for f in ["trending-everyone.json", "recommendations.json", "tags.json", "tag-jazz.json", "tag-hip hop.json",
                  "keep-listening.json", "trending-you.json", "new-releases.json"] {
            try touch(disc.appendingPathComponent(f))
        }

        LegacyCleanup.run(keychain: store, defaults: d, cacheDirectory: dir)

        #expect(store.getRaw("lastfmAPIKey") == nil)
        #expect(store.get(.spotifyClientID) == "keep")
        #expect(d.object(forKey: "lastfmUsername") == nil)
        #expect(d.string(forKey: "listenBrainzUsername") == "rob")
        #expect(!exists(dir.appendingPathComponent("lastfm-listeners.json")))
        for f in ["trending-everyone.json", "recommendations.json", "tags.json", "tag-jazz.json", "tag-hip hop.json"] {
            #expect(!exists(disc.appendingPathComponent(f)), "\(f) should be gone")
        }
        for f in ["keep-listening.json", "trending-you.json", "new-releases.json"] {
            #expect(exists(disc.appendingPathComponent(f)), "\(f) should remain")
        }
        #expect(exists(dir.appendingPathComponent("spotify-new-releases.json")))
        #expect(d.bool(forKey: "legacyLastFMCleanupDone"))
    }

    @Test func secondRunIsNoOp() throws {
        let (store, d, dir, done) = try rig()
        defer { done() }
        LegacyCleanup.run(keychain: store, defaults: d, cacheDirectory: dir)
        // Things that appear after the first run are left alone: the flag makes it one-time.
        d.set("late", forKey: "lastfmUsername")
        let late = dir.appendingPathComponent("lastfm-listeners.json")
        try touch(late)
        LegacyCleanup.run(keychain: store, defaults: d, cacheDirectory: dir)
        #expect(d.string(forKey: "lastfmUsername") == "late")
        #expect(exists(late))
    }
}
