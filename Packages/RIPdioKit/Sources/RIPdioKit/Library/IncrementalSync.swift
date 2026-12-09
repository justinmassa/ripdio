import Foundation

/// Brings a newest-first Spotify list (Liked Songs, saved albums) up to date by fetching only
/// what was added since the last sync: pages are read from the top until one holds an item the
/// last sync already had. Nothing new costs one request.
///
/// Removals made elsewhere don't show at the top, so page one's `total` is compared with the
/// merged count; a difference means the list needs a full reload (the caller decides whether
/// today's allowance permits one).
@MainActor
enum IncrementalSync {
    struct Result<T> {
        var items: [T]
        /// The list reached the end, or met the items the last sync had.
        var complete: Bool
        var needsFullReload: Bool
        var requests: Int
        /// Page one's `total`, when Spotify gave one.
        var total: Int?
        /// Null rows Spotify counted but `Page` dropped: in a whole read, all of them; in an
        /// incremental one, `knownSkipped` plus those on pages read through.
        var skipped: Int = 0
    }

    /// Fetches newest-first pages until an item whose key is in `known` appears; returns new + known.
    /// With `known` empty (or no known item left on Spotify) it reads the whole list and returns
    /// exactly what Spotify has. needsFullReload when page one's `total` != merged count.
    ///
    /// - Parameters:
    ///   - identity: when given, merged items with the same identity keep only the first (newest):
    ///     an item saved in the app is kept with a local date until Spotify's copy arrives.
    ///   - progress: during a whole-list read, everything fetched so far after each page.
    ///   - knownSkipped: null rows the last whole read skipped, which `known` lacks but Spotify's
    ///     `total` still counts.
    ///   - resume: a whole read that stopped partway carries on from where it stopped instead of
    ///     from the top: its rows so far, the offset to read next, and the null rows it skipped.
    ///     Only with `known` empty.
    ///   - reached: during a whole read, where it has got to after each page (the next offset,
    ///     the null rows skipped so far, page one's `total`), so a read that fails can resume.
    static func merge<T: Codable & Sendable>(known: [T], knownSkipped: Int = 0, key: (T) -> String,
                                             identity: ((T) -> String)? = nil,
                                             resume: (prefix: [T], at: WholeReadResume)? = nil,
                                             progress: (([T]) -> Void)? = nil,
                                             reached: ((WholeReadResume) -> Void)? = nil,
                                             fetch: (Int) async throws -> Page<T>) async throws -> Result<T> {
        let knownKeys = Set(known.map(key))
        let resume = known.isEmpty ? resume : nil
        var fresh: [T] = resume?.prefix ?? []
        var total: Int? = resume?.at.total
        var requests = 0
        var metKnown = false
        var offset = resume?.at.offset ?? 0
        var skipped = resume?.at.skipped ?? 0
        // Songs added at the top since a resumed read began shift the rest down, so a resumed
        // page can repeat the end of the prefix: only the first of each is kept.
        var seen: Set<String>? = resume.flatMap { r in identity.map { id in Set(r.prefix.map(id)) } }
        while true {
            let page = try await fetch(offset)
            requests += 1
            if total == nil || resume != nil { total = page.total }
            for item in page.items {
                if knownKeys.contains(key(item)) { metKnown = true; break }
                if seen != nil, let identity, seen?.insert(identity(item)).inserted == false { continue }
                fresh.append(item)
            }
            // Where a page's nulls sat is unknown, so only pages read through count theirs. A new
            // null above a known item reads as a mismatch: a whole reload, which counts it.
            if metKnown { break }
            skipped += max(page.rows - page.items.count, 0)
            // Spotify's offsets count null rows too.
            offset += page.rows
            if knownKeys.isEmpty {
                progress?(fresh)
                reached?(WholeReadResume(offset: offset, skipped: skipped, total: total))
            }
            if page.next == nil || page.rows == 0 { break }
        }
        var items = metKnown ? fresh + known : fresh
        if metKnown { skipped += knownSkipped }
        if let identity {
            var seen = Set<String>()
            items = items.filter { seen.insert(identity($0)).inserted }
        }
        return Result(items: items, complete: true,
                      needsFullReload: (total ?? items.count + skipped) != items.count + skipped,
                      requests: requests, total: total, skipped: skipped)
    }
}

/// Where a whole-list read that stopped partway got to: the offset to read next, the null rows it
/// had skipped, and page one's `total`. Kept on disk, so the next read carries on from there
/// instead of spending the first pages again (review: large libraries never finished loading).
public struct WholeReadResume: Codable, Sendable, Equatable {
    public var offset: Int
    public var skipped: Int
    public var total: Int?

    public init(offset: Int, skipped: Int = 0, total: Int? = nil) {
        self.offset = offset; self.skipped = skipped; self.total = total
    }
}
