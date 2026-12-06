import Foundation

/// Rolling record of the queue items RIPdio has started, most recent last on disk.
/// JSON at `~/Library/Application Support/RIPdio/playlog.json`, capped at 500 entries.
public struct PlayLog: Sendable {
    public static let maxEntries = 500

    public let directory: URL

    public init(directory: URL = QueueStore.defaultDirectory) {
        self.directory = directory
    }

    public var fileURL: URL { directory.appendingPathComponent("playlog.json") }

    private struct Entry: Codable {
        var item: QueueItem
        var playedAt: Date
    }

    public func append(_ item: QueueItem, at date: Date) {
        var entries = load()
        entries.append(Entry(item: item, playedAt: date))
        if entries.count > Self.maxEntries { entries.removeFirst(entries.count - Self.maxEntries) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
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
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries
    }
}
