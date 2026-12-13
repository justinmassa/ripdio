import Foundation

/// Where a label's catalog browsing stands: the spans of years still to fetch (newest first)
/// and the albums already shown, so a later "More" never repeats one.
public struct LabelCursor: Codable, Sendable, Equatable {
    public let labelID: String
    public var windows: [ClosedRange<Int>]
    public var seenGroups: Set<String>

    public init(labelID: String, windows: [ClosedRange<Int>], seenGroups: Set<String> = []) {
        self.labelID = labelID; self.windows = windows; self.seenGroups = seenGroups
    }
}

/// Turns a label's MusicBrainz releases into the albums to look up on Spotify.
public enum LabelCatalog {
    /// Releases of these kinds are not albums to browse.
    public static let excludedSecondaryTypes: Set<String> = [
        "DJ-mix", "Mixtape/Street", "Interview", "Audiobook", "Audio drama", "Spokenword", "Demo", "Field recording",
    ]

    /// The spans of years to fetch, newest first. The first covers recent and just-announced
    /// releases, the rest are six years each, and the last stops at the label's founding year
    /// (less one) or at 1900 when the founding is unknown. A label that has closed (`endYear`
    /// before this year) starts from its last year instead, so no empty recent spans are asked for.
    public static func windows(currentYear: Int, beginYear: Int?, endYear: Int? = nil) -> [ClosedRange<Int>] {
        let year = endYear.map { min($0, currentYear) } ?? currentYear
        let floor = beginYear.map { max(1900, min($0, year - 2) - 1) } ?? 1900
        var out: [ClosedRange<Int>] = [(year - 2)...(year + 1)]
        var lo = year - 2
        while lo - 1 > floor {
            let span = max(lo - 6, floor)...(lo - 1)
            out.append(span)
            lo = span.lowerBound
        }
        return out
    }

    /// One album per release group, newest first, undated last (ties keep input order).
    /// A group sits at the newest date among its releases. Groups in `seen`, excluded kinds,
    /// blank names and repeats of the same artist and title are left out.
    public static func albums(from releases: [LabelRelease], skipping seen: Set<String>) -> [ExternalAlbum] {
        var order: [String] = []
        var first: [String: LabelRelease] = [:]
        var newest: [String: Date] = [:]
        var excluded: Set<String> = []
        for r in releases where !seen.contains(r.groupID) {
            if !Set(r.secondaryTypes).isDisjoint(with: excludedSecondaryTypes) { excluded.insert(r.groupID) }
            if first[r.groupID] == nil { first[r.groupID] = r; order.append(r.groupID) }
            if let d = date(r.date), d > (newest[r.groupID] ?? .distantPast) { newest[r.groupID] = d }
        }
        let ranked = order.enumerated().filter { !excluded.contains($0.element) }.sorted { a, b in
            switch (newest[a.element], newest[b.element]) {
            case let (x?, y?): return x != y ? x > y : a.offset < b.offset
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }
        var keys: Set<String> = []
        var out: [ExternalAlbum] = []
        for (_, id) in ranked {
            guard let r = first[id] else { continue }
            let artist = r.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = r.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !artist.isEmpty, !title.isEmpty else { continue }
            guard keys.insert(TitleNormalizer.normalize(artist) + "|" + TitleNormalizer.normalize(title)).inserted else { continue }
            out.append(ExternalAlbum(artist: artist, title: title, releaseDate: newest[id], upc: nil))
        }
        return out
    }

    /// "1989", "1989-06" or "1989-06-15" as UTC midnight, or nil for anything else.
    static func date(_ s: String) -> Date? {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts[0].count == 4,
              let y = Int(parts[0]),
              let m = parts.count > 1 ? Int(parts[1]) : 1,
              let d = parts.count > 2 ? Int(parts[2]) : 1,
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: DateComponents(year: y, month: m, day: d))
    }
}
