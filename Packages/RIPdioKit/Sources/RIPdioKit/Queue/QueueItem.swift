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

    private enum CodingKeys: String, CodingKey { case id, kind, title, subtitle, artURL, trackURIs, startIndex }

    /// Only `kind` must be readable (an unknown kind fails this item, and the queue drops it);
    /// every other field has a default, so a field added later never breaks an older file.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(QueueItemKind.self, forKey: .kind)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        subtitle = (try? c.decodeIfPresent(String.self, forKey: .subtitle)) ?? ""
        artURL = (try? c.decodeIfPresent(URL.self, forKey: .artURL)) ?? nil
        trackURIs = (try? c.decodeIfPresent([String].self, forKey: .trackURIs)) ?? []
        startIndex = (try? c.decodeIfPresent(Int.self, forKey: .startIndex)) ?? nil
    }
}
