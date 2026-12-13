import Foundation

/// A record label as MusicBrainz describes it.
public struct RecordLabel: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public var type: String?
    public var area: String?
    public var beginYear: Int?
    public var endYear: Int?

    public init(id: String, name: String, type: String? = nil, area: String? = nil,
                beginYear: Int? = nil, endYear: Int? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.area = area
        self.beginYear = beginYear
        self.endYear = endYear
    }

    /// One short line under the name: kind, place, and years active, whichever are known.
    public var detailLine: String {
        let years: String?
        switch (beginYear, endYear) {
        case let (b?, e?): years = "\(b)\u{2013}\(e)"
        case let (b?, nil): years = "since \(b)"
        case let (nil, e?): years = "until \(e)"
        default: years = nil
        }
        return [type, area, years].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }
}

/// One album on a label's catalog page.
public struct LabelRelease: Sendable, Hashable {
    public let groupID: String
    public let artist: String
    public let title: String
    /// As MusicBrainz gives it ("2023", "2023-02", "2023-02-10"), or "" when it has none.
    public let date: String
    public let secondaryTypes: [String]

    public init(groupID: String, artist: String, title: String, date: String = "", secondaryTypes: [String] = []) {
        self.groupID = groupID
        self.artist = artist
        self.title = title
        self.date = date
        self.secondaryTypes = secondaryTypes
    }
}

/// One page of a label's catalog and how many releases MusicBrainz says match in all.
public struct LabelReleasePage: Sendable, Equatable {
    public let releases: [LabelRelease]
    public let total: Int

    public init(releases: [LabelRelease], total: Int) {
        self.releases = releases
        self.total = total
    }
}
