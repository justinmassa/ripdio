import Foundation

/// MusicBrainz's record-label calls. `MusicBrainzLookup` conforms.
public protocol LabelReleaseSearching: Sendable {
    func label(id: String) async throws -> RecordLabel?
    /// Nil `years` asks for all of the label's albums, undated included.
    func labelReleases(labelID: String, years: ClosedRange<Int>?, offset: Int) async throws -> LabelReleasePage
}
extension MusicBrainzLookup: LabelReleaseSearching {}

/// Collects a label's albums from MusicBrainz, newest first. A label with up to 300 album
/// releases is read whole by one undated search (one to three pages); a bigger one a span of
/// years at a time. Nothing here asks Spotify: callers resolve the picks themselves (the label
/// page a page at a time, the label station in batches).
public struct LabelFetcher: Sendable {
    /// At most this many pages of 100 releases are read from one span; a bigger span is split first.
    public static let pagesPerSpan = 3
    static let pageSize = 100

    private let source: any LabelReleaseSearching
    private let now: @Sendable () -> Date

    public init(source: any LabelReleaseSearching, now: @escaping @Sendable () -> Date = { Date() }) {
        self.source = source
        self.now = now
    }

    /// The label's first albums. An undated search goes first: when the label has no more than
    /// `pagesPerSpan` pages of releases, they are all read now (undated albums last) and the list
    /// has no cursor. Otherwise that page is dropped and the label's year spans are used (from its
    /// founding year, to its closing year, when MusicBrainz has them); a failed label lookup only
    /// means the spans reach from this year back to 1900. Any failed request of a small label is
    /// thrown, since a part-read list would have nothing left to fetch the rest from.
    public func start(labelID: String, target: Int) async throws -> LazyAlbums {
        let small: [LabelRelease]?
        do { small = try await smallCatalog(labelID: labelID) } catch {
            if isCancellation(error) { throw CancellationError() }
            throw error
        }
        if let small { return LazyAlbums(pending: LabelCatalog.albums(from: small, skipping: [])) }
        var label: RecordLabel?
        do { label = try await source.label(id: labelID) } catch {
            if isCancellation(error) { throw CancellationError() }
        }
        let windows = LabelCatalog.windows(currentYear: currentYear, beginYear: label?.beginYear, endYear: label?.endYear)
        let list = LazyAlbums(cursor: LabelCursor(labelID: labelID, windows: windows))
        return try await fill(list, target: target)
    }

    /// Fetches spans until `target` albums are waiting or no spans remain. A failed fetch is
    /// thrown while nothing is waiting; otherwise it stops there and the span stays for next time.
    public func fill(_ list: LazyAlbums, target: Int) async throws -> LazyAlbums {
        guard var cursor = list.cursor else { return list }
        var pending = list.pending
        while pending.count < target, let span = cursor.windows.first {
            let rows: [LabelRelease]
            do {
                guard let fetched = try await fetch(span, labelID: cursor.labelID) else {
                    // Too big to read in a few pages: replace it with its two halves, newer first.
                    let mid = span.lowerBound + (span.upperBound - span.lowerBound + 1) / 2
                    cursor.windows.replaceSubrange(0..<1, with: [mid...span.upperBound, span.lowerBound...(mid - 1)])
                    continue
                }
                rows = fetched
            } catch {
                if isCancellation(error) { throw CancellationError() }
                if pending.isEmpty { throw error }
                break
            }
            pending += LabelCatalog.albums(from: rows, skipping: cursor.seenGroups)
            cursor.seenGroups.formUnion(rows.map(\.groupID))
            cursor.windows.removeFirst()
        }
        var out = list
        out.pending = pending
        out.cursor = cursor.windows.isEmpty ? nil : cursor
        return out
    }

    /// Up to `target` albums for the label, newest first, not looked up on Spotify.
    public func pool(labelID: String, target: Int) async throws -> [ExternalAlbum] {
        let list = try await start(labelID: labelID, target: target)
        return Array(list.pending.prefix(target))
    }

    /// All of the label's releases from the undated search, or nil when there are more than
    /// `pagesPerSpan` pages of them (the caller reads spans instead).
    private func smallCatalog(labelID: String) async throws -> [LabelRelease]? {
        let first = try await source.labelReleases(labelID: labelID, years: nil, offset: 0)
        guard first.total <= Self.pagesPerSpan * Self.pageSize else { return nil }
        var rows = first.releases
        var offset = Self.pageSize
        while offset < first.total {
            rows += try await source.labelReleases(labelID: labelID, years: nil, offset: offset).releases
            offset += Self.pageSize
        }
        return rows
    }

    /// The span's releases, or nil when it has too many for `pagesPerSpan` pages and covers
    /// more than one year (the caller splits it).
    private func fetch(_ span: ClosedRange<Int>, labelID: String) async throws -> [LabelRelease]? {
        var rows: [LabelRelease] = []
        var offset = 0
        for page in 0..<Self.pagesPerSpan {
            let result = try await source.labelReleases(labelID: labelID, years: span, offset: offset)
            if page == 0, result.total > Self.pagesPerSpan * Self.pageSize, span.count > 1 { return nil }
            rows += result.releases
            offset += Self.pageSize
            if offset >= result.total { break }
        }
        return rows
    }

    private var currentYear: Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.component(.year, from: now())
    }
}
