import Foundation

/// Rolling record of the queue items RIPdio has started, most recent last on disk.
/// JSON at `~/Library/Application Support/RIPdio/playlog.json`, capped at 500 entries.
public struct PlayLog: Sendable {
    public static let maxEntries = 500
    /// Bump when the saved shape changes. Files before version 1 are a bare array of entries.
    public static let formatVersion = 1

    public let directory: URL
    private let now: @Sendable () -> Date

    public init(directory: URL = QueueStore.defaultDirectory, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.now = now
    }

    public var fileURL: URL { directory.appendingPathComponent("playlog.json") }

    private struct Entry: Codable {
        var item: QueueItem
        var playedAt: Date
    }

    /// The file: `{"version": 1, "entries": [...]}`. Entries this version can't read are skipped.
    private struct File: Encodable {
        var version = PlayLog.formatVersion
        var entries: [Entry]
    }

    private struct ReadFile: Decodable {
        var entries: [Entry]
        private enum CodingKeys: String, CodingKey { case entries }
        init(from decoder: Decoder) throws {
            // Before version 1 the file was the bare array.
            if let bare = try? decoder.singleValueContainer().decode(Lossy<Entry>.self) {
                entries = bare.items
                return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            entries = (try c.decodeIfPresent(Lossy<Entry>.self, forKey: .entries))?.items ?? []
        }
    }

    public func append(_ item: QueueItem, at date: Date) {
        _ = checkIntegrity()
        var entries = load()
        entries.append(Entry(item: item, playedAt: date))
        if entries.count > Self.maxEntries { entries.removeFirst(entries.count - Self.maxEntries) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(File(entries: entries)) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    /// Moves an unreadable play log aside to `playlog.corrupt-<time>.json` (so the next append
    /// can't overwrite it) and returns a notice for the error strip; nil when the file is fine
    /// or missing.
    @discardableResult
    public func checkIntegrity() -> String? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        if (try? JSONDecoder().decode(ReadFile.self, from: data)) != nil { return nil }
        guard let kept = CorruptFile.moveAside(fileURL, stem: "playlog", at: now()) else {
            return "Your listening history couldn't be read."
        }
        return "Your listening history couldn't be read, so RIPdio started a new one. "
            + "The old file was kept as \(kept.lastPathComponent)."
    }

    /// Deletes the play log (sign-out).
    public func remove() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// One started item and when it started.
    public struct Played: Sendable, Equatable {
        public let item: QueueItem
        public let playedAt: Date
    }

    /// Most recent first. Items with the same content (kind, title, tracks) count once; ids differ per queueing.
    public func recent(limit: Int) -> [QueueItem] {
        recentPlayed(limit: limit).map(\.item)
    }

    /// `recent(limit:)` with the time each item was last started.
    public func recentPlayed(limit: Int) -> [Played] {
        struct Key: Hashable { var kind: QueueItemKind; var title: String; var tracks: [String] }
        var seen = Set<Key>()
        var out: [Played] = []
        for entry in load().reversed() {
            guard out.count < limit else { break }
            let key = Key(kind: entry.item.kind, title: entry.item.title, tracks: entry.item.trackURIs)
            if seen.insert(key).inserted { out.append(Played(item: entry.item, playedAt: entry.playedAt)) }
        }
        return out
    }

    private func load() -> [Entry] {
        guard let data = try? Data(contentsOf: fileURL),
              let file = try? JSONDecoder().decode(ReadFile.self, from: data) else { return [] }
        return file.entries
    }
}
