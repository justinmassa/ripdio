import Foundation
import Testing
@testable import RIPdioKit

/// The blur's album lookup (`/albums/{id}`, for the UPC) is asked once per album, ever.
@Suite struct AlbumUPCCacheTests {
    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ripdio-upc-\(UUID().uuidString)")
    }

    @Test func storesAndReadsUPC() {
        let dir = tempDir()
        AlbumUPCCache(directory: dir).store("0123456789012", albumID: "alb1")
        // A fresh instance reads it from disk.
        #expect(AlbumUPCCache(directory: dir).upc(albumID: "alb1") == .some("0123456789012"))
    }

    @Test func remembersAlbumWithoutUPC() {
        let cache = AlbumUPCCache(directory: tempDir())
        cache.store(nil, albumID: "alb2")
        #expect(cache.upc(albumID: "alb2") == .some(nil))
    }

    @Test func unknownIsNil() {
        let cache = AlbumUPCCache(directory: tempDir())
        #expect(cache.upc(albumID: "never") == nil)
        #expect(cache.upc(albumID: "") == nil)
    }
}
