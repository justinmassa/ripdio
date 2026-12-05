import Foundation

/// Persists the queue as JSON. Default location: ~/Library/Application Support/RIPdio/queue.json
public struct QueueStore: Sendable {
    public let directory: URL

    public init(directory: URL = QueueStore.defaultDirectory) {
        self.directory = directory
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
}
