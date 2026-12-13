import Foundation

/// Record-label calls on MusicBrainz: find a label, look one up, list what it released, and
/// find which label put out a given album.
extension MusicBrainzLookup {
    /// Label kinds that are not a label you would browse: rights holders, distributors and the like.
    static let excludedLabelTypes: Set<String> = ["Publisher", "Distributor", "Manufacturer",
                                                  "Rights Society", "Bootleg Production", "Broadcaster"]
    /// MusicBrainz's stand-in for "[no label]".
    static let noLabelID = "157afde4-4bf5-4039-8ad2-5a15acc85176"

    /// Labels whose name matches `text`, best first, at least a 60 score, with rights holders and
    /// distributors left out. At most `limit`.
    public func searchLabels(_ text: String, limit: Int) async throws -> [RecordLabel] {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, limit > 0 else { return [] }
        // Ask for extra: the filter below drops some.
        let data = try await get("label", query: "label:\"\(Self.escape(name))\"", limit: min(25, limit * 3))
        let hits = try Self.decode(LabelSearch.self, data).labels
        return Array(hits.filter { ($0.score ?? 0) >= 60 && !Self.excludedLabelTypes.contains($0.type ?? "") }
            .prefix(limit).map { $0.recordLabel })
    }

    /// One label by MBID, remembered for the life of the app. Nil for an unknown or malformed ID.
    public func label(id: String) async throws -> RecordLabel? {
        guard let mbid = Self.validMBID(id) else { return nil }
        if let known = labelInfo[mbid] { return known }
        guard let url = URL(string: "https://musicbrainz.org/ws/2/label/\(mbid)?fmt=json") else { return nil }
        let found: RecordLabel?
        if let data = try await get(url, acceptingNotFound: true) {
            found = try Self.decode(LabelHit.self, data).recordLabel
        } else {
            found = nil
        }
        labelInfo[mbid] = .some(found)
        return found
    }

    /// A page of the label's official albums released in `years`, or of all of them, undated
    /// included, when `years` is nil. Nothing is sent for a malformed ID.
    public func labelReleases(labelID: String, years: ClosedRange<Int>?, offset: Int) async throws -> LabelReleasePage {
        guard let mbid = Self.validMBID(labelID) else { return LabelReleasePage(releases: [], total: 0) }
        var q = "laid:\(mbid) AND primarytype:album AND status:official"
        if let years { q += " AND date:[\(years.lowerBound) TO \(years.upperBound)]" }
        let data = try await get("release", query: q, limit: 100, offset: offset)
        let result = try Self.decode(ReleaseSearch.self, data)
        let releases = result.releases.compactMap { r -> LabelRelease? in
            guard let artist = r.artistCredit?.first?.name, !artist.isEmpty else { return nil }
            return LabelRelease(groupID: r.releaseGroup.id, artist: artist, title: r.title, date: r.date ?? "",
                                secondaryTypes: r.releaseGroup.secondaryTypes ?? [])
        }
        return LabelReleasePage(releases: releases, total: result.count ?? releases.count)
    }

    /// The labels behind an album, found by barcode (digits only; anything else is dropped).
    public func releaseLabels(barcode: String) async throws -> [RecordLabel] {
        let digits = barcode.filter(\.isNumber)
        guard !digits.isEmpty else { return [] }
        let data = try await get("release", query: "barcode:\(digits)", limit: 10)
        return Self.chooseLabels(try Self.decode(ReleaseSearch.self, data).releases)
    }

    /// The labels behind an album, found by artist and title for albums with no barcode match.
    /// One edition suffix is dropped from the title first ("Abbey Road (Remastered 2009)" is
    /// searched as "Abbey Road"). Only releases whose title and first artist match after
    /// normalizing count (so "Bleach (Deluxe Edition)" matches "Bleach" and a tribute band does
    /// not match the band).
    public func releaseLabels(artist: String, title: String) async throws -> [RecordLabel] {
        let artistName = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleText = Self.droppingEdition(title.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !artistName.isEmpty, !titleText.isEmpty else { return [] }
        let q = "release:\"\(Self.escape(titleText))\" AND artist:\"\(Self.escape(artistName))\" AND status:official"
        let data = try await get("release", query: q, limit: 10)
        let wantTitle = TitleNormalizer.normalize(titleText), wantArtist = TitleNormalizer.normalize(artistName)
        let matches = try Self.decode(ReleaseSearch.self, data).releases.filter {
            TitleNormalizer.normalize($0.title) == wantTitle
                && TitleNormalizer.normalize($0.artistCredit?.first?.name ?? "") == wantArtist
        }
        return Self.chooseLabels(matches)
    }

    // MARK: - Private

    /// Labels on at least half of the releases (each counted once per release), never "[no label]",
    /// most releases first then first seen, at most two.
    private static func chooseLabels(_ releases: [ReleaseSearch.Release]) -> [RecordLabel] {
        guard !releases.isEmpty else { return [] }
        var counts: [String: Int] = [:], first: [String: (order: Int, label: RecordLabel)] = [:]
        for release in releases {
            var seen = Set<String>()
            for info in release.labelInfo ?? [] {
                guard let label = info.label, label.id != noLabelID, seen.insert(label.id).inserted else { continue }
                counts[label.id, default: 0] += 1
                if first[label.id] == nil { first[label.id] = (first.count, RecordLabel(id: label.id, name: label.name)) }
            }
        }
        let needed = (releases.count + 1) / 2
        return counts.filter { $0.value >= needed }
            .sorted { ($0.value, -first[$0.key]!.order) > ($1.value, -first[$1.key]!.order) }
            .prefix(2).compactMap { first[$0.key]?.label }
    }

    /// Words that mark a title's last part as an edition, not part of the album's name.
    private static let editionWords = ["remaster", "deluxe", "edition", "expanded", "anniversary", "bonus", "reissue"]

    /// `title` without one trailing edition suffix: a final " (...)" or " [...]" group, or else a
    /// final " - ..." part, that names an edition. Anything else, or a title that would be left
    /// empty, comes back unchanged.
    static func droppingEdition(_ title: String) -> String {
        func isEdition(_ s: Substring) -> Bool {
            let lower = s.lowercased()
            return editionWords.contains { lower.contains($0) }
        }
        var kept: Substring?
        if let close = title.last, close == ")" || close == "]" {
            let open: Character = close == ")" ? "(" : "["
            let body = title.dropLast()
            if let start = body.lastIndex(of: open), start > body.startIndex,
               body[body.index(before: start)] == " " {
                let inner = body[body.index(after: start)...]
                if !inner.contains(open), !inner.contains(close), isEdition(inner) {
                    kept = body[..<body.index(before: start)]
                }
            }
        }
        if kept == nil, let dash = title.range(of: " - ", options: .backwards), isEdition(title[dash.upperBound...]) {
            kept = title[..<dash.lowerBound]
        }
        let out = (kept.map(String.init) ?? title).trimmingCharacters(in: .whitespaces)
        return out.isEmpty ? title : out
    }

    private static func validMBID(_ id: String) -> String? {
        let s = id.lowercased()
        return s.count == 36 && s.allSatisfy({ $0.isHexDigit || $0 == "-" }) ? s : nil
    }

    private static func year(_ s: String?) -> Int? { s.flatMap { Int($0.prefix(4)) } }

    private struct LabelHit: Decodable {
        struct Area: Decodable { let name: String? }
        struct LifeSpan: Decodable { let begin: String?; let end: String? }
        let id: String
        let name: String
        let type: String?
        let score: Int?
        let area: Area?
        let lifeSpan: LifeSpan?
        enum CodingKeys: String, CodingKey { case id, name, type, score, area, lifeSpan = "life-span" }

        var recordLabel: RecordLabel {
            RecordLabel(id: id, name: name, type: type, area: area?.name,
                        beginYear: MusicBrainzLookup.year(lifeSpan?.begin), endYear: MusicBrainzLookup.year(lifeSpan?.end))
        }
    }

    private struct LabelSearch: Decodable { let labels: [LabelHit] }

    private struct ReleaseSearch: Decodable {
        struct Credit: Decodable { let name: String }
        struct Group: Decodable {
            let id: String
            let secondaryTypes: [String]?
            enum CodingKeys: String, CodingKey { case id, secondaryTypes = "secondary-types" }
        }
        struct Info: Decodable {
            struct Label: Decodable { let id: String; let name: String }
            let label: Label?
        }
        struct Release: Decodable {
            let title: String
            let date: String?
            let artistCredit: [Credit]?
            let releaseGroup: Group
            let labelInfo: [Info]?
            enum CodingKeys: String, CodingKey {
                case title, date, artistCredit = "artist-credit", releaseGroup = "release-group", labelInfo = "label-info"
            }
        }
        let count: Int?
        let releases: [Release]
    }
}
