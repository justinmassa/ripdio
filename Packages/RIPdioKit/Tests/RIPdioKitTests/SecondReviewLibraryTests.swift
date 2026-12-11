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
        // The refresh that waited is not a failure (owner polish).
        #expect(s.loadError == nil)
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

// MARK: - M3: the "waits a day" strip names the list and the right day

@Suite struct EmptyListWaitMessageTests {
    private static let cal = Calendar.current
    private static let monday8pm = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 20))!

    @Test func saysTomorrowOnTheDayItFailed() {
        let until = Self.monday8pm.addingTimeInterval(86_400)
        let m = LibraryStore.emptyListWaitMessage(list: "albums", until: until, now: Self.monday8pm.addingTimeInterval(60))
        let time = until.formatted(date: .omitted, time: .shortened)
        #expect(m == "Your saved albums didn\u{2019}t load from Spotify. RIPdio tries again after tomorrow at \(time).")
    }

    @Test func saysTodayTheNextDay() {
        let until = Self.monday8pm.addingTimeInterval(86_400)
        let tuesdayMorning = Self.monday8pm.addingTimeInterval(13 * 3_600)
        let m = LibraryStore.emptyListWaitMessage(list: "tracks", until: until, now: tuesdayMorning)
        let time = until.formatted(date: .omitted, time: .shortened)
        #expect(m == "Your Liked Songs didn\u{2019}t load from Spotify. RIPdio tries again after today at \(time).")
    }
}
