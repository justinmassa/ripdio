import Foundation

public enum StationKind: Codable, Hashable, Sendable {
    case artist(name: String)
    case youFM
    case autoPlay(fromArtist: String)
    /// A record label's station: songs from its albums (`id` is the MusicBrainz label ID).
    case label(id: String, name: String)
}

public struct StationSeed: Codable, Hashable, Sendable {
    public var kind: StationKind
    public var adventurousness: Double

    public init(kind: StationKind, adventurousness: Double) {
        self.kind = kind
        self.adventurousness = adventurousness
    }

    private enum CodingKeys: String, CodingKey { case kind, adventurousness }

    /// `kind` is required (an unknown one drops the item); the slider value defaults to the middle.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(StationKind.self, forKey: .kind)
        adventurousness = (try? c.decodeIfPresent(Double.self, forKey: .adventurousness)) ?? 0.5
    }
}
