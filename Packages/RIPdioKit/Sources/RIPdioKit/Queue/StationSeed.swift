import Foundation

public enum StationKind: Codable, Hashable, Sendable {
    case artist(name: String)
    case youFM
    case autoPlay(fromArtist: String)
}

public struct StationSeed: Codable, Hashable, Sendable {
    public var kind: StationKind
    public var adventurousness: Double

    public init(kind: StationKind, adventurousness: Double) {
        self.kind = kind
        self.adventurousness = adventurousness
    }
}
