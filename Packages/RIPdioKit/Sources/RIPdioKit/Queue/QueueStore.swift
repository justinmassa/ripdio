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
    /// A file from a newer RIPdio, or one with items this version can't read, loads with those
    /// items dropped; before the next save replaces it, a full copy is kept as
    /// `queue.kept-<time>.json`.
    public func loadRecovering() -> (queue: QueueModel, notice: String?) {
        do {
            let queue = try load()
            guard let data = try? Data(contentsOf: fileURL), CorruptFile.lostSomething(data, decodedQueue: queue),
                  let kept = CorruptFile.keepCopy(fileURL, stem: "queue", at: now()) else { return (queue, nil) }
            return (queue, "Some of your saved queue came from a newer version of RIPdio and couldn't be read. "
                    + "The full file was kept as \(kept.lastPathComponent).")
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

/// Keeps what the user had when RIPdio can't read all of a saved file, so the next save can't
/// overwrite it: an unreadable file is moved aside, a partly readable one is copied aside.
enum CorruptFile {
    static func moveAside(_ url: URL, stem: String, at date: Date) -> URL? {
        let target = freeName(url, "\(stem).corrupt", date)
        return (try? FileManager.default.moveItem(at: url, to: target)) != nil ? target : nil
    }

    static func keepCopy(_ url: URL, stem: String, at date: Date) -> URL? {
        let target = freeName(url, "\(stem).kept", date)
        return (try? FileManager.default.copyItem(at: url, to: target)) != nil ? target : nil
    }

    /// True when the saved queue is from a newer format or lists more items than decoded.
    static func lostSomething(_ data: Data, decodedQueue q: QueueModel) -> Bool {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        if (raw["version"] as? Int ?? 0) > QueueModel.formatVersion { return true }
        let listed = ((raw["upNext"] as? [Any])?.count ?? 0) + ((raw["history"] as? [Any])?.count ?? 0)
            + ((raw["current"] is [String: Any]) ? 1 : 0)
        return q.upNext.count + q.history.count + (q.current == nil ? 0 : 1) < listed
    }

    private static func freeName(_ url: URL, _ prefix: String, _ date: Date) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let dir = url.deletingLastPathComponent()
        var target = dir.appendingPathComponent("\(prefix)-\(f.string(from: date)).json")
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = dir.appendingPathComponent("\(prefix)-\(f.string(from: date))-\(n).json")
            n += 1
        }
        return target
    }
}
