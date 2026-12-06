import Foundation

/// Persists the queue as JSON. Default location: ~/Library/Application Support/RIPdio/queue.json
public struct QueueStore: Sendable {
    public let directory: URL
    private let now: @Sendable () -> Date

    public init(directory: URL = QueueStore.defaultDirectory, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.now = now
    }

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RIPdio", isDirectory: true)
    }

    public var fileURL: URL { directory.appendingPathComponent("queue.json") }

    public func save(_ queue: QueueModel) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(queue)
        try data.write(to: fileURL, options: .atomic)
    }

    /// Empty queue when the file is missing; throws on corrupt JSON.
    public func load() throws -> QueueModel {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return QueueModel() }
        return try JSONDecoder().decode(QueueModel.self, from: Data(contentsOf: fileURL))
    }

    /// The saved queue, or an empty one. A file that can't be read at all is moved aside to
    /// `queue.corrupt-<time>.json` (never overwritten), and `notice` says so for the error strip.
    public func loadRecovering() -> (queue: QueueModel, notice: String?) {
        do {
            return (try load(), nil)
        } catch {
            guard let kept = CorruptFile.moveAside(fileURL, stem: "queue", at: now()) else {
                return (QueueModel(), "Your saved queue couldn't be read, so RIPdio started a new one.")
            }
            return (QueueModel(), "Your saved queue couldn't be read, so RIPdio started a new one. "
                    + "The old file was kept as \(kept.lastPathComponent).")
        }
    }

    /// Deletes the saved queue (sign-out).
    public func remove() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// Moves an unreadable file aside so the next save can't overwrite what the user had.
enum CorruptFile {
    static func moveAside(_ url: URL, stem: String, at date: Date) -> URL? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let dir = url.deletingLastPathComponent()
        var target = dir.appendingPathComponent("\(stem).corrupt-\(f.string(from: date)).json")
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = dir.appendingPathComponent("\(stem).corrupt-\(f.string(from: date))-\(n).json")
            n += 1
        }
        do {
            try FileManager.default.moveItem(at: url, to: target)
            return target
        } catch {
            return nil
        }
    }
}
