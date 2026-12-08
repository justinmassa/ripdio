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
    static func merge<T: Codable & Sendable>(known: [T], knownSkipped: Int = 0, key: (T) -> String,
                                             identity: ((T) -> String)? = nil,
                                             progress: (([T]) -> Void)? = nil,
                                             fetch: (Int) async throws -> Page<T>) async throws -> Result<T> {
        let knownKeys = Set(known.map(key))
        var fresh: [T] = []
        var total: Int?
        var requests = 0
        var metKnown = false
        var offset = 0
        var skipped = 0
        while true {
            let page = try await fetch(offset)
            requests += 1
            if total == nil { total = page.total }
            for item in page.items {
                if knownKeys.contains(key(item)) { metKnown = true; break }
                fresh.append(item)
            }
            // Where a page's nulls sat is unknown, so only pages read through count theirs. A new
            // null above a known item reads as a mismatch: a whole reload, which counts it.
            if metKnown { break }
            skipped += max(page.rows - page.items.count, 0)
            if knownKeys.isEmpty { progress?(fresh) }
            // Spotify's offsets count null rows too.
            offset += page.rows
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
