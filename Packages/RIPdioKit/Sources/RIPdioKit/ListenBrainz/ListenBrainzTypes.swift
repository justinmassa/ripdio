import Foundation

/// A ListenBrainz stats window.
public enum LBRange: String, Sendable, Codable {
    case thisWeek = "this_week", thisMonth = "this_month", thisYear = "this_year", allTime = "all_time"
}

public struct LBArtist: Sendable, Hashable, Codable {
    public var name: String
    public var mbid: String?
    public var listenCount: Int?
    public init(name: String, mbid: String? = nil, listenCount: Int? = nil) {
        self.name = name; self.mbid = mbid; self.listenCount = listenCount
    }
}

public struct LBReleaseGroup: Sendable, Hashable, Codable {
    public var artist: String
    public var title: String
    public var mbid: String?
    public var listenCount: Int?
    public init(artist: String, title: String, mbid: String? = nil, listenCount: Int? = nil) {
        self.artist = artist; self.title = title; self.mbid = mbid; self.listenCount = listenCount
    }
}

public struct LBRecording: Sendable, Hashable, Codable {
    public var artist: String
    public var title: String
    public var release: String?
    public var mbid: String?
    public var listenCount: Int?
    public init(artist: String, title: String, release: String? = nil, mbid: String? = nil, listenCount: Int? = nil) {
        self.artist = artist; self.title = title; self.release = release; self.mbid = mbid
        self.listenCount = listenCount
    }
}

public struct LBListen: Sendable, Hashable, Codable {
    public var artist: String
    public var track: String
    public var release: String?
    public var listenedAt: Date
    public init(artist: String, track: String, release: String? = nil, listenedAt: Date) {
        self.artist = artist; self.track = track; self.release = release; self.listenedAt = listenedAt
    }
}

/// The album a recording belongs to, as MusicBrainz names it.
public struct LBAlbumRef: Sendable, Hashable, Codable {
    public var artist: String
    public var title: String
    public var releaseGroupMBID: String?
    public init(artist: String, title: String, releaseGroupMBID: String? = nil) {
        self.artist = artist; self.title = title; self.releaseGroupMBID = releaseGroupMBID
    }
}

/// One page of collaborative-filtering picks: recording MBIDs, and how many exist in all.
public struct LBRecommendationPage: Sendable, Equatable {
    public var mbids: [String]
    public var total: Int
    public init(mbids: [String], total: Int) { self.mbids = mbids; self.total = total }
}
