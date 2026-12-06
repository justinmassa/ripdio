import Foundation

extension QueueItem {
    /// A station's queue entry: "<Artist> station" or "You FM", subtitled "Station".
    public static func station(_ seed: StationSeed, trackURIs: [String]) -> QueueItem {
        QueueItem(kind: .station(seed), title: seed.kind.displayTitle, subtitle: "Station", trackURIs: trackURIs)
    }
}

extension StationKind {
    public var displayTitle: String {
        switch self {
        case .artist(let name), .autoPlay(let name): "\(name) station"
        case .youFM: "You FM"
        }
    }

    /// The artist a station is built around; nil for You FM.
    public var seedArtist: String? {
        switch self {
        case .artist(let name), .autoPlay(let name): name
        case .youFM: nil
        }
    }
}
