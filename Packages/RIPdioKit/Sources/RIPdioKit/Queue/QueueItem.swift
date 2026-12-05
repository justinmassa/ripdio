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

    public init(id: UUID = UUID(), kind: QueueItemKind, title: String, subtitle: String = "",
                artURL: URL? = nil, trackURIs: [String]) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.artURL = artURL
        self.trackURIs = trackURIs
    }
}
