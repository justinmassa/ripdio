import Foundation

/// Each artist's first page of albums and singles (`artists/{id}/albums`), kept 7 days in
/// `artist-albums.json`. Spotify's Development Mode gives that endpoint a small daily allowance
/// (spent again on 2026-12-08), so New Releases and the Stations catalog share one copy and each
/// artist costs one request a week at most. A nil directory keeps everything in memory (tests).
public actor ArtistAlbumsCache {
    public static let ttl: TimeInterval = 7 * 86_400
    public static let fileName = "artist-albums.json"
    /// What every caller asks Spotify for, so one fetch serves New Releases and Stations alike.
    public static let groups: [AlbumGroup] = [.album, .single]
    /// Kept per artist: the first albums on the page (Stations plays the first two) and anything
    /// released in the last 90 days (New Releases looks back 28), whatever Spotify's order.
    static let keepFirst = 10
    static let keepRecent: TimeInterval = 90 * 86_400
    /// Entries this old are dropped when the file is written (artists no longer followed).
    static let forgetAfter: TimeInterval = 30 * 86_400

    struct Entry: Codable, Sendable {
        var storedAt: Date
        var albums: [Album]
    }

    private let fileURL: URL?
    private let now: @Sendable () -> Date
    private var entries: [String: Entry]
    /// Fetches that failed this session (not saved): a failing artist goes behind the others
    /// instead of taking a refresh's slots every time.
    private var lastFailure: [String: Date] = [:]

    /// - Parameter directory: where `artist-albums.json` lives; nil keeps the cache in memory.
    public init(directory: URL? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        let url = directory?.appendingPathComponent(Self.fileName)
        self.fileURL = url
        self.now = now
        entries = url.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    /// The albums on file for an artist, however old; nil when it was never fetched.
    func albums(_ id: String) -> [Album]? { entries[id]?.albums }

    /// Fetched less than 7 days ago.
    func isFresh(_ id: String) -> Bool {
        guard let e = entries[id] else { return false }
        let age = now().timeIntervalSince(e.storedAt)
        return age >= 0 && age < Self.ttl
    }

    /// Which of `ids` need a fetch (never fetched, or older than 7 days), at most `limit`: the
    /// longest-unrefreshed first, never-fetched before everything else, list order breaking ties.
    /// A failure this session counts as a refresh for ordering, so it waits its turn again.
    func due(_ ids: [String], limit: Int) -> [String] {
        var waiting: [(offset: Int, id: String, at: Date)] = []
        for (offset, id) in ids.enumerated() where !isFresh(id) {
            let stored = entries[id]?.storedAt ?? .distantPast
            let failed = lastFailure[id] ?? .distantPast
            waiting.append((offset, id, max(stored, failed)))
        }
        waiting.sort { $0.at == $1.at ? $0.offset < $1.offset : $0.at < $1.at }
        return waiting.prefix(max(0, limit)).map(\.id)
    }

    /// Saves fresh pages (an empty page is an answer too) and notes failed artists.
    func record(fetched: [String: [Album]], failed: [String]) {
        let t = now()
        for id in failed { lastFailure[id] = t }
        guard !fetched.isEmpty else { return }
        for (id, albums) in fetched {
            entries[id] = Entry(storedAt: t, albums: trim(albums))
            lastFailure[id] = nil
        }
        save()
    }

    /// One artist's albums (Stations): the fresh copy, or one fetch that is then kept. When the
    /// fetch fails the old copy is used if there is one; otherwise the error is passed on.
    public func albums(for id: String, fetch: @Sendable () async throws -> [Album]) async throws -> [Album] {
        if isFresh(id), let cached = entries[id]?.albums { return cached }
        do {
            let albums = try await fetch()
            record(fetched: [id: albums], failed: [])
            return entries[id]?.albums ?? albums
        } catch {
            if isCancellation(error) { throw CancellationError() }
            if let stale = entries[id]?.albums { return stale }
            throw error
        }
    }

    private func trim(_ albums: [Album]) -> [Album] {
        let since = now().addingTimeInterval(-Self.keepRecent)
        return albums.enumerated().filter { i, a in
            i < Self.keepFirst || (DayDate.parse(a.releaseDate).map { $0 >= since } ?? false)
        }.map(\.element)
    }

    private func save() {
        let t = now()
        entries = entries.filter { t.timeIntervalSince($0.value.storedAt) < Self.forgetAfter }
        guard let fileURL, let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
