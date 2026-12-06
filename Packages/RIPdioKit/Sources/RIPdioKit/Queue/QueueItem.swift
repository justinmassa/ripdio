import Foundation

public enum QueueItemKind: Codable, Hashable, Sendable {
    case album(id: String)
    case playlist(id: String)
    case track(id: String)
    case station(StationSeed)
}

public enum QueueRepeatMode: String, Codable, Hashable, Sendable {
    case off, item, track
}

/// One entry in the queue: a whole album, playlist, single track or station.
public struct QueueItem: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var kind: QueueItemKind
    public var title: String
    public var subtitle: String
    public var artURL: URL?
    public var trackURIs: [String]
    /// Where the item starts when it becomes current (a song picked on an album or playlist
    /// page); nil starts at the first track. Missing in queues saved before it existed.
    public var startIndex: Int?

    public init(id: UUID = UUID(), kind: QueueItemKind, title: String, subtitle: String = "",
                artURL: URL? = nil, trackURIs: [String], startIndex: Int? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.artURL = artURL
        self.trackURIs = trackURIs
        self.startIndex = startIndex
    }
}
