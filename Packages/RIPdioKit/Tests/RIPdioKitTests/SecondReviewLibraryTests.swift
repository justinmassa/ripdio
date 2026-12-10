import Foundation
import Testing
@testable import RIPdioKit

// Second review (2026-12-10), spotify-library report.

private func savedAlbum(_ id: String, _ addedAt: String) -> SavedAlbum {
    let data = try! JSONEncoder().encode(makeAlbum(id, "Album \(id)", artist: "Artist \(id)"))
    return try! SpotifyAPI.decoder.decode(SavedAlbum.self,
        from: Data(#"{"added_at": "\#(addedAt)", "album": \#(String(data: data, encoding: .utf8)!)}"#.utf8))
}

// MARK: - M2: two refreshes at once share one read

@MainActor @Suite struct RefreshCoalescingTests {
    /// A second refresh while one is running (the wizard's "Start listening", a limit lift) waits
    /// for it instead of reading every list again beside it.
    @Test func aSecondRefreshWaitsForTheRunningOne() async {
        let api = FakeLibraryAPI(albums: (1...5).map { savedAlbum("\($0)", "2014-09-0\($0)T00:00:00Z") })
        let s = LibraryStore(api: api)
        let held = await api.holdNextLaterPage()
        let first = Task { await s.refresh() }
        for await _ in held { break }
        let second = Task { await s.refresh() }
        for _ in 0..<50 { await Task.yield() }
        await api.releasePage()
        await first.value
        await second.value
        #expect(await api.savedAlbumsCalls == 1)
        #expect(s.albums.count == 5)
    }

    /// After a reset (sign-out) a refresh never joins the old account's.
    @Test func aRefreshAfterResetStartsItsOwn() async {
        let api = FakeLibraryAPI(albums: (1...5).map { savedAlbum("\($0)", "2014-09-0\($0)T00:00:00Z") })
        let s = LibraryStore(api: api)
        let held = await api.holdNextLaterPage()
        let first = Task { await s.refresh() }
        for await _ in held { break }
        s.reset()
        let second = Task { await s.refresh() }
        for _ in 0..<50 { await Task.yield() }
        await api.releasePage()
        await first.value
        await second.value
        #expect(await api.savedAlbumsCalls == 2)
    }
}
