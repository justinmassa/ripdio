import Foundation
import Observation
import os

let libraryLog = Logger(subsystem: "app.ripdio", category: "library")

/// The Spotify calls `LibraryStore` needs, so tests can supply a fake.
public protocol LibraryAPI: Sendable {
    func savedAlbums(offset: Int) async throws -> Page<SavedAlbum>
    func savedTracks(offset: Int) async throws -> Page<SavedTrack>
    func followedArtists(after: String?) async throws -> Page<Artist>
    func myPlaylists(offset: Int) async throws -> Page<Playlist>
    func setSaved(_ uris: [String], saved: Bool) async throws
    func isSaved(_ uris: [String]) async throws -> [Bool]
}

extension SpotifyAPI: LibraryAPI {}

/// Rdio's Favorites sort menu, minus "Most played" (Spotify has no play counts).
public enum LibrarySort: String, CaseIterable, Sendable {
    case dateAdded, album, artist

    public var title: String {
        switch self {
        case .dateAdded: "Recently added"
        case .album: "Name"
        case .artist: "Artist"
        }
    }
}

/// Favorites (saved albums, songs, followed artists) and the user's playlists, kept on disk
/// between launches (`LibraryDiskStore`). A launch shows the saved library at once (`restore`);
/// a refresh then asks Spotify only for what changed: songs and albums added since the last sync
/// (one request when nothing is new), followed artists once a day, and a whole list again only
/// when its count no longer matches Spotify's, at most once a day per list. The very first load
/// shows pages as they arrive; later loads swap each list in when it is done.
@MainActor @Observable
public final class LibraryStore {
    public private(set) var albums: [Album] = []
    public private(set) var tracks: [Track] = []
    public private(set) var artists: [Artist] = []
    public private(set) var playlists: [Playlist] = []
    public private(set) var isLoading = false
    /// Liked Songs matched Spotify's count at the last sync: a song not in `tracks` is not liked.
    public private(set) var tracksComplete = false
    /// The same for saved albums.
    public private(set) var albumsComplete = false
    /// Set when a save or unsave fails (after the heart is put back). The UI clears it.
    public var lastError: UserFacingError?
    /// Set when a library load stops early (whatever loaded stays on screen). Stays while the
    /// next refresh runs and is cleared once a refresh ends with nothing failing; the UI may also
    /// dismiss it.
    public var loadError: UserFacingError?

    /// Every URI known to be in the library (albums, tracks), for hearts.
    private var saved: Set<String> = []
    /// The rows behind `albums` and `tracks`, with when each was added: what is saved to disk and
    /// what incremental sync compares against.
    @ObservationIgnored private var albumRows: [SavedAlbum] = []
    @ObservationIgnored private var trackRows: [SavedTrack] = []
    @ObservationIgnored private var artistsFetchedAt: Date?
    /// When each list was last read whole, to the end. A read that failed partway sets nothing,
    /// so the next sync tries again.
    @ObservationIgnored private var fullReloadAt: [String: Date] = [:]
    /// Null rows the last whole read of each list skipped: Spotify's `total` counts them.
    @ObservationIgnored private var skippedRows: [String: Int] = [:]
    /// Lists whose last whole read failed partway without a stamp. Only one such retry is free:
    /// the next failure is stamped, so a page that never loads costs a whole read once a day,
    /// not at every sync.
    @ObservationIgnored private var wholeReadFailed: Set<String> = []
    /// Where each list's whole read stopped partway, when the rows held are that read's first
    /// pages: the next whole read carries on from there instead of from the top.
    @ObservationIgnored private var wholeReadResume: [String: WholeReadResume] = [:]
    /// An empty list whose whole read failed twice (not Spotify's limit) waits until then.
    @ObservationIgnored private var emptyReadWaitsUntil: [String: Date] = [:]
    /// Something in the refresh running now failed (its error is in `loadError`).
    @ObservationIgnored private var refreshFailed = false
    @ObservationIgnored private var editCount = 0
    /// When (by `editCount`) each URI's heart was last toggled or answered by Spotify here, so a
    /// sync that started earlier does not overrule it.
    @ObservationIgnored private var touched: [String: Int] = [:]
    @ObservationIgnored private var albumEdits: [String: Edit<SavedAlbum>] = [:]
    @ObservationIgnored private var trackEdits: [String: Edit<SavedTrack>] = [:]
    @ObservationIgnored private var addedAt: [String: String] = [:]
    @ObservationIgnored private var searchKey: [String: String] = [:]
    @ObservationIgnored private var artistKey: [String: String] = [:]
    @ObservationIgnored private var nameKey: [String: String] = [:]
    @ObservationIgnored private let api: any LibraryAPI
    @ObservationIgnored private let disk: LibraryDiskStore?
    @ObservationIgnored private let now: @Sendable () -> Date
    /// Whose library this is; nothing is written to disk until it is known (`restore`).
    @ObservationIgnored private var userID: String?
    @ObservationIgnored private var lastRefresh: ContinuousClock.Instant?
    /// Bumped by `reset()`; a load started before it stops writing.
    @ObservationIgnored private var generation = 0
    /// Songs whose saved check is out now.
    @ObservationIgnored private var checking: Set<String> = []
    /// URIs whose saved state is known (`saved` holds the ones that are saved).
    @ObservationIgnored private var known: Set<String> = []
    /// URIs in the saved albums and Liked Songs lists themselves: their state needs no check.
    @ObservationIgnored private var listed: Set<String> = []
    /// URIs Spotify answered for (or the user toggled) since their list last synced: not asked
    /// again until the next sync, so an incomplete list costs one check per song, not per play.
    /// A sync forgets them, so a heart changed on the phone heals at the next check.
    @ObservationIgnored private var checkedSinceSync: Set<String> = []

    /// When the library group's daily allowance comes back, from the app's quota record.
    @ObservationIgnored private let quotaBlockedUntil: @Sendable () -> Date?
    @ObservationIgnored private var blockedUntilStored: Date?

    /// Followed artists are fetched again after this long.
    static let artistsMaxAge: TimeInterval = 24 * 60 * 60
    /// A list is reloaded whole at most this often.
    static let fullReloadInterval: TimeInterval = 24 * 60 * 60

    /// Set while Spotify's daily limit blocks the library group; the heart reads it. Nil when not
    /// blocked.
    public var heartsBlockedUntil: Date? {
        guard let d = blockedUntilStored, d > now() else { return nil }
        return d
    }

    /// - Parameters:
    ///   - quotaBlockedUntil: when the library group's daily allowance comes back (the app passes
    ///     `SpotifyQuota.persistent.blockedUntil(path: "/me/library")`), nil when it isn't spent.
    ///   - disk: where the library is kept between launches; nil keeps it in memory only.
    public init(api: any LibraryAPI, quotaBlockedUntil: @escaping @Sendable () -> Date? = { nil },
                disk: LibraryDiskStore? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.api = api
        self.quotaBlockedUntil = quotaBlockedUntil
        self.disk = disk
        self.now = now
    }

    /// Re-reads the quota record; true while the library group is blocked.
    @discardableResult
    private func refreshBlock() -> Bool {
        if let d = quotaBlockedUntil(), d > now() { blockedUntilStored = d }
        else if let d = blockedUntilStored, d <= now() { blockedUntilStored = nil }
        return heartsBlockedUntil != nil
    }

    /// The plain "limit used up until ..." error when `error` is Spotify's daily limit, and the
    /// library group is remembered as blocked until then.
    private func quotaError(_ error: Error, _ feature: QuotaFeature) -> UserFacingError? {
        guard case SpotifyError.rateLimited(let seconds, quotaExceeded: true) = error else { return nil }
        let until = now().addingTimeInterval(TimeInterval(seconds))
        if until > (blockedUntilStored ?? .distantPast) { blockedUntilStored = until }
        return .quotaBlocked(feature, until: until)
    }

    // MARK: Disk

    /// Shows the library saved for this user, without any request. Only before the first refresh
    /// (a library already loaded from Spotify is newer); either way, later syncs are saved for them.
    public func restore(userID: String) {
        guard self.userID != userID else { return }
        self.userID = userID
        guard lastRefresh == nil, let s = disk?.load(userID: userID) else { return }
        setAlbumRows(s.albums)
        setTrackRows(s.tracks)
        artists = s.artists
        playlists = s.playlists
        albumsComplete = s.albumsComplete
        tracksComplete = s.tracksComplete
        artistsFetchedAt = s.artistsFetchedAt
        fullReloadAt = s.fullReloadAt
        skippedRows = s.skippedRows ?? [:]
        wholeReadFailed = Set((s.wholeReadFailed ?? [:]).filter(\.value).keys)
        wholeReadResume = s.wholeReadResume ?? [:]
        emptyReadWaitsUntil = s.emptyReadWaitsUntil ?? [:]
    }

    /// Writes the library for the user it belongs to; nothing before `restore` names them.
    private func persist() {
        guard let disk, let userID else { return }
        do {
            try disk.save(LibraryDiskSnapshot(
                userID: userID, albums: albumRows, tracks: trackRows, artists: artists, playlists: playlists,
                albumsComplete: albumsComplete, tracksComplete: tracksComplete,
                artistsFetchedAt: artistsFetchedAt, fullReloadAt: fullReloadAt,
                skippedRows: skippedRows.isEmpty ? nil : skippedRows,
                wholeReadFailed: wholeReadFailed.isEmpty ? nil
                    : Dictionary(uniqueKeysWithValues: wholeReadFailed.map { ($0, true) }),
                wholeReadResume: wholeReadResume.isEmpty ? nil : wholeReadResume,
                emptyReadWaitsUntil: emptyReadWaitsUntil.isEmpty ? nil : emptyReadWaitsUntil))
        } catch {
            libraryDiskLog.error("Couldn't save the library: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// An edit RIPdio made handed back the playlist's new version, so its cached rows are found
    /// under the right key before the next refresh.
    public func noteSnapshot(_ snapshotID: String, playlistID: String) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }),
              playlists[i].snapshotID != snapshotID else { return }
        playlists[i] = playlists[i].withSnapshotID(snapshotID)
        persist()
    }

    // MARK: Loading

    /// Forgets the whole library (sign-out), on disk too. A load still running when this is
    /// called writes nothing more.
    public func reset() {
        albums = []; tracks = []; artists = []; playlists = []
        albumRows = []; trackRows = []
        albumsComplete = false; tracksComplete = false
        artistsFetchedAt = nil; fullReloadAt = [:]; skippedRows = [:]; wholeReadFailed = []; wholeReadResume = [:]
        emptyReadWaitsUntil = [:]
        refreshFailed = false
        saved = []; addedAt = [:]; searchKey = [:]; artistKey = [:]; nameKey = [:]
        checking.removeAll(); known.removeAll(); listed.removeAll(); checkedSinceSync.removeAll()
        albumEdits = [:]; trackEdits = [:]; touched = [:]
        userID = nil
        lastRefresh = nil
        isLoading = false
        lastError = nil
        loadError = nil
        generation += 1
        disk?.removeAll()
    }

    /// Refreshes unless the last refresh started less than `olderThan` ago (screens appearing,
    /// the window becoming active).
    public func refreshIfStale(olderThan: Duration = .seconds(60)) async {
        if let last = lastRefresh, olderThan > .zero {
            let age: Duration = ContinuousClock.now - last
            if age < olderThan { return }
        }
        await refresh()
    }

    /// Brings the library up to date (see the type's notes for what each list costs), then saves it.
    /// A refresh asked for while one is running for the same account waits for that one instead of
    /// reading every list again beside it (second review M2); cancelling the caller that started it
    /// cancels it.
    public func refresh() async {
        if let running, running.gen == generation {
            libraryLog.notice("a library refresh is already running; waiting for it")
            await running.task.value
            return
        }
        let gen = generation
        let task = Task { await self.refreshNow() }
        running = (gen, task)
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if running?.task == task { running = nil }
    }

    /// The refresh running now, and for which `generation`.
    @ObservationIgnored private var running: (gen: Int, task: Task<Void, Never>)?

    private func refreshNow() async {
        let gen = generation
        lastRefresh = .now
        isLoading = true
        refreshFailed = false
        defer { if gen == generation { isLoading = false } }
        async let a: Void = syncAlbums(gen)
        async let t: Void = syncTracks(gen)
        async let r: Void = loadArtists(gen)
        async let p: Void = loadPlaylists(gen)
        _ = await (a, t, r, p)
        guard gen == generation else { return }
        // The last error stays on screen until a refresh gets through with nothing failing.
        if !refreshFailed { loadError = nil }
        persist()
    }

    private func syncAlbums(_ gen: Int) async {
        let since = editCount
        let outcome = await sync("albums", gen, rows: albumRows, complete: albumsComplete,
                                 key: { "\($0.album.uri)|\($0.addedAt)" }, identity: { $0.album.uri },
                                 show: { [weak self] in self?.applyAlbums($0, since: since, progressive: true) },
                                 fetch: { [api] in try await api.savedAlbums(offset: $0) })
        guard let outcome else { return }
        if let rows = outcome.rows {
            applyAlbums(rows, since: since)
            albumEdits = albumEdits.filter { $0.value.stamp > since }
            forgetChecks(prefix: "spotify:album:", since: since)
        }
        albumsComplete = outcome.complete
        if outcome.complete, outcome.rows != nil { dropUnlistedAnswers(prefix: "spotify:album:", since: since) }
    }

    private func syncTracks(_ gen: Int) async {
        let since = editCount
        let outcome = await sync("tracks", gen, rows: trackRows, complete: tracksComplete,
                                 key: { "\($0.track.uri)|\($0.addedAt)" }, identity: { $0.track.uri },
                                 show: { [weak self] in self?.applyTracks($0, since: since) },
                                 fetch: { [api] in try await api.savedTracks(offset: $0) })
        guard let outcome else { return }
        if let rows = outcome.rows {
            applyTracks(rows, since: since)
            trackEdits = trackEdits.filter { $0.value.stamp > since }
            forgetChecks(prefix: "spotify:track:", since: since)
        }
        tracksComplete = outcome.complete
        if outcome.complete, outcome.rows != nil { dropUnlistedAnswers(prefix: "spotify:track:", since: since) }
    }

    /// A list that synced completely is the truth: a heart answered earlier (by a check or a
    /// toggle) for a URI the list lacks is stale, unless it was touched after this sync started.
    private func dropUnlistedAnswers(prefix: String, since: Int) {
        for uri in saved where uri.hasPrefix(prefix) && !listed.contains(uri) && (touched[uri] ?? 0) <= since {
            saved.remove(uri)
        }
    }

    /// After a list synced, its songs or albums may be asked about again (answers given after
    /// the sync started are kept).
    private func forgetChecks(prefix: String, since: Int) {
        checkedSinceSync = checkedSinceSync.filter { !$0.hasPrefix(prefix) || (touched[$0] ?? 0) > since }
    }

    // MARK: Heart edits during a sync

    /// A heart confirmed by Spotify: the row it added, or nil for a removal, numbered in order.
    private struct Edit<Row> { var stamp: Int; var row: Row? }

    /// Hearts confirmed while a sync may be running. A sync's rows were read when it started, so
    /// the edits made after that are applied again on top of what it returns; once a sync that
    /// started after an edit lands, the edit is in Spotify's answer and is dropped.
    private func noteEdit(album uri: String, _ row: SavedAlbum?) {
        editCount += 1
        albumEdits[uri] = Edit(stamp: editCount, row: row)
    }

    private func noteEdit(track uri: String, _ row: SavedTrack?) {
        editCount += 1
        trackEdits[uri] = Edit(stamp: editCount, row: row)
    }

    private func applyAlbums(_ fetched: [SavedAlbum], since: Int, progressive: Bool = false) {
        let edits = albumEdits.filter { $0.value.stamp > since }.sorted { $0.value.stamp < $1.value.stamp }
        guard !edits.isEmpty else { setAlbumRows(fetched, appending: progressive); return }
        var rows = fetched
        for (uri, e) in edits {
            rows.removeAll { $0.album.uri == uri }
            if let r = e.row { rows.insert(r, at: 0) }
        }
        setAlbumRows(rows)
    }

    private func applyTracks(_ fetched: [SavedTrack], since: Int) {
        var rows = fetched
        for (uri, e) in trackEdits.filter({ $0.value.stamp > since }).sorted(by: { $0.value.stamp < $1.value.stamp }) {
            rows.removeAll { $0.track.uri == uri }
            if let r = e.row { rows.insert(r, at: 0) }
        }
        setTrackRows(rows)
    }

    private func fullReloadAllowed(_ list: String) -> Bool {
        guard let last = fullReloadAt[list] else { return true }
        let age = now().timeIntervalSince(last)
        return age < 0 || age >= Self.fullReloadInterval
    }

    /// One newest-first list. Empty: read whole, shown page by page. Otherwise only what was added
    /// since; read whole again when the count disagrees with Spotify's or an earlier read stopped
    /// short, if no whole read finished in the last day. A count that only went down (a song
    /// un-liked elsewhere) keeps a complete list complete when that reload has to wait: every
    /// liked song is still listed, and the stale heart clears at tomorrow's reload. Returns nil
    /// when signed out meanwhile; `rows` nil keeps the current rows (a failure: whatever had
    /// arrived stays, marked incomplete unless only an incremental read failed; no whole-read
    /// stamp is set, so the next sync reads the list again).
    ///
    /// A whole read that stops partway keeps the pages it read and where it stopped
    /// (`wholeReadResume`); the next whole read of that list carries on from there, after the
    /// usual check of the top (whatever was added meanwhile moves the mark down that much).
    private func sync<T: Codable & Sendable>(
        _ list: String, _ gen: Int, rows: [T], complete: Bool,
        key: (T) -> String, identity: @escaping (T) -> String,
        show: @escaping ([T]) -> Void,
        fetch: @escaping @Sendable (Int) async throws -> Page<T>
    ) async -> (rows: [T]?, complete: Bool)? {
        var stage = rows.isEmpty ? "full" : "incremental"
        // Where the whole read running now has got to, kept if it fails.
        var reached: WholeReadResume?
        let mark: (WholeReadResume) -> Void = { reached = $0 }
        do {
            if rows.isEmpty {
                // An empty list that never completed obeys the once-a-day rule too: after a stamped
                // failure it waits for tomorrow, as the log said (F46). A daily-limit stop is never
                // stamped (`wholeReadStopped`), so it reads again as soon as the limit lifts.
                if !complete, let until = emptyReadWaitsUntil[list], until > now() {
                    libraryLog.notice("\(list, privacy: .public) is empty; its whole read waits for tomorrow")
                    if !refreshFailed {
                        refreshFailed = true
                        loadError = UserFacingError(message: Self.emptyListWaitMessage(list: list, until: until, now: now()))
                    }
                    return (nil, false)
                }
                wholeReadResume[list] = nil
                let r = try await IncrementalSync.merge(
                    known: [], key: key, identity: identity,
                    progress: { [weak self] in if gen == self?.generation { show($0) } },
                    reached: mark, fetch: fetch)
                guard gen == generation else { return nil }
                return finishWhole(list, r)
            }
            let r = try await IncrementalSync.merge(known: rows, knownSkipped: skippedRows[list] ?? 0,
                                                    key: key, identity: identity, fetch: fetch)
            guard gen == generation else { return nil }
            // The rows are a stopped read's first pages: anything added at the top since pushed
            // the rest down by that much. Only when Spotify's count grew by exactly that: anything
            // else (a song removed meanwhile) leaves the offsets out of line, and a stale row would
            // hide the gap, so the read starts over from the top.
            var resume = complete ? nil : wholeReadResume[list]
            if let mark = resume {
                let added = r.items.count - rows.count
                if let then = mark.total, let total = r.total, added >= 0, total == then + added {
                    // Moved down, and now matching Spotify's count, so the next sync compares
                    // against it; kept at once, so a resume that fails on its first page (or waits
                    // for tomorrow) still resumes from here (second review I2).
                    resume!.offset += added
                    resume!.total = total
                    wholeReadResume[list] = resume
                } else {
                    libraryLog.notice("\(list, privacy: .public) changed since its read stopped; reading it whole again")
                    resume = nil
                    wholeReadResume[list] = nil
                }
            }
            if r.needsFullReload || !complete {
                guard fullReloadAllowed(list) else {
                    // Removals only (Spotify counts no more than the merged list): still complete.
                    let stillComplete = complete && covers(r)
                    if !stillComplete { logIncomplete(list, r, why: "whole reload waits for tomorrow") }
                    if let resume { wholeReadResume[list] = resume }
                    return (r.items, stillComplete)
                }
                stage = "full"
                let whole: IncrementalSync.Result<T>
                if let resume {
                    // Show the new top at once; the resumed pages are added as they arrive.
                    show(r.items)
                    libraryLog.notice("\(list, privacy: .public) whole read resumes at \(resume.offset)")
                    whole = try await IncrementalSync.merge(
                        known: [], key: key, identity: identity, resume: (r.items, resume),
                        progress: { [weak self] in if gen == self?.generation { show($0) } },
                        reached: mark, fetch: fetch)
                } else {
                    wholeReadResume[list] = nil
                    whole = try await IncrementalSync.merge(known: [], key: key, identity: identity, fetch: fetch)
                }
                guard gen == generation else { return nil }
                return finishWhole(list, whole)
            }
            return (r.items, true)
        } catch {
            guard gen == generation else { return nil }
            // An incremental check of a list that was complete leaves it as it was: the library on
            // screen (and on disk) is intact.
            report(error, list: list, intact: stage == "incremental" && complete)
            if stage == "full" {
                wholeReadStopped(list, error)
                // The rows shown are this read's pages so far: the next whole read resumes after them.
                if let reached { wholeReadResume[list] = reached }
            }
            return (nil, stage == "incremental" ? complete : false)
        }
    }

    /// The strip for an empty list whose whole read waits a day: names the list and says the
    /// right day (the retry is at the first sync after that time; second review M3).
    nonisolated static func emptyListWaitMessage(list: String, until: Date, now: Date) -> String {
        let name = list == "tracks" ? "Your Liked Songs" : list == "albums" ? "Your saved albums" : "Your library"
        let time = until.formatted(date: .omitted, time: .shortened)
        let cal = Calendar.current
        let day: String
        if cal.isDate(until, inSameDayAs: now) {
            day = "today at \(time)"
        } else if let tomorrow = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(until, inSameDayAs: tomorrow) {
            day = "tomorrow at \(time)"
        } else {
            day = until.formatted(date: .abbreviated, time: .shortened)
        }
        return "\(name) didn\u{2019}t load from Spotify. RIPdio tries again after \(day)."
    }

    /// A whole read reached the end: stamped (even when it falls short of Spotify's count, so a
    /// list that never matches isn't read whole at every sync), with the null rows it skipped.
    private func finishWhole<T>(_ list: String, _ r: IncrementalSync.Result<T>) -> (rows: [T]?, complete: Bool) {
        fullReloadAt[list] = now()
        wholeReadFailed.remove(list)
        wholeReadResume[list] = nil
        emptyReadWaitsUntil[list] = nil
        skippedRows[list] = r.skipped
        let complete = covers(r)
        if !complete { logIncomplete(list, r, why: "whole read falls short of Spotify's count") }
        return (r.items, complete)
    }

    /// A whole read failed partway. The first time it isn't stamped, so the next sync tries again
    /// (a blip at launch heals). A second failure in a row, or one that will repeat (a page that
    /// can't be decoded), is stamped: the list waits for tomorrow's reload instead of costing a
    /// whole read at every sync. A cancellation counts as neither.
    private func wholeReadStopped(_ list: String, _ error: Error) {
        guard !Self.isCancellation(error) else { return }
        // Spotify's daily limit: no request goes out until it lifts, and the app retries then.
        // Not a failed read, so neither flagged nor stamped.
        if case SpotifyError.rateLimited(_, quotaExceeded: true) = error {
            libraryLog.notice("\(list, privacy: .public) whole read waits for Spotify's daily limit to lift")
            return
        }
        let deterministic: Bool = if case SpotifyError.decoding = error { true } else { error is DecodingError }
        if deterministic || wholeReadFailed.contains(list) {
            fullReloadAt[list] = now()
            if rowCount(list) == 0 { emptyReadWaitsUntil[list] = now().addingTimeInterval(Self.fullReloadInterval) }
            libraryLog.notice("\(list, privacy: .public) whole read failed again; next whole read tomorrow")
        } else {
            wholeReadFailed.insert(list)
            libraryLog.notice("\(list, privacy: .public) whole read stopped partway; left incomplete, retried at the next sync")
        }
    }

    private func rowCount(_ list: String) -> Int { list == "tracks" ? trackRows.count : albumRows.count }

    /// A read is complete only if it holds at least what Spotify's page one counted (null rows
    /// included): a spurious empty page must not mark a real library empty.
    private func covers<T>(_ r: IncrementalSync.Result<T>) -> Bool { r.items.count + r.skipped >= (r.total ?? 0) }

    /// Counts only, never names: an incomplete list costs heart checks, so it should be visible.
    private func logIncomplete<T>(_ list: String, _ r: IncrementalSync.Result<T>, why: String) {
        libraryLog.notice("""
            \(list, privacy: .public) incomplete (\(why, privacy: .public)): \(r.items.count) rows + \
            \(r.skipped) skipped, Spotify counts \(r.total ?? -1)
            """)
    }

    private func loadArtists(_ gen: Int) async {
        if let at = artistsFetchedAt {
            let age = now().timeIntervalSince(at)
            if age >= 0, age < Self.artistsMaxAge { return }
        }
        let progressive = artists.isEmpty
        var fresh: [Artist] = []
        var after: String?
        while true {
            guard let page = await fetchPage(gen, list: "artists", intact: !progressive,
                                             { [api, after] in try await api.followedArtists(after: after) })
            else { return }
            fresh += page.items
            if progressive { artists = fresh }
            after = page.cursorAfter
            if after == nil || page.items.isEmpty { break }
        }
        artists = fresh
        artistsFetchedAt = now()
    }

    private func loadPlaylists(_ gen: Int) async {
        let progressive = playlists.isEmpty
        var fresh: [Playlist] = []
        var offset = 0
        while true {
            guard let page = await fetchPage(gen, list: "playlists", intact: !progressive,
                                             { [api, offset] in try await api.myPlaylists(offset: offset) })
            else { return }
            fresh += page.items
            if progressive { playlists = fresh }
            offset += page.rows  // Spotify's offsets count null rows too
            if page.next == nil || page.rows == 0 { break }
        }
        playlists = fresh
    }

    /// Replaces the saved albums. Albums no longer saved lose their hearts. `appending`: the rows
    /// extend the current ones (a first load arriving page by page), so only the new tail is indexed.
    private func setAlbumRows(_ rows: [SavedAlbum], appending: Bool = false) {
        // Only a real append skips the rows already indexed: a resumed read shows albums saved
        // meanwhile at the top, so the old rows are no longer its prefix (second review M1).
        let isAppend = appending && rows.count >= albumRows.count
            && zip(albumRows, rows).allSatisfy { $0.album.uri == $1.album.uri }
        let start = isAppend ? albumRows.count : 0
        if start == 0 {
            let gone = Set(albumRows.map(\.album.uri)).subtracting(rows.map(\.album.uri))
            saved.subtract(gone)
            listed.subtract(gone)
        }
        for s in rows[start...] {
            addedAt[s.album.id] = s.addedAt
            index(s.album)
            saved.insert(s.album.uri); known.insert(s.album.uri); listed.insert(s.album.uri)
        }
        albumRows = rows
        albums = rows.map(\.album)
    }

    /// Replaces Liked Songs. Songs no longer in it lose their hearts.
    private func setTrackRows(_ rows: [SavedTrack]) {
        let uris = rows.map(\.track.uri)
        let gone = Set(trackRows.map(\.track.uri)).subtracting(uris)
        saved.subtract(gone); listed.subtract(gone)
        saved.formUnion(uris); known.formUnion(uris); listed.formUnion(uris)
        trackRows = rows
        tracks = rows.map(\.track)
    }

    /// One page, or nil when the load should stop: signed out meanwhile, cancelled, or failed
    /// (the failure goes to `loadError` with the precise cause, so a 403 or a 429 halfway through a
    /// big library never leaves Favorites quietly short).
    /// `intact`: the list was already loaded, so whatever this read misses leaves it as it was.
    private func fetchPage<P>(_ gen: Int, list: String, intact: Bool,
                              _ fetch: @Sendable () async throws -> P) async -> P? {
        do {
            let p = try await fetch()
            return gen == generation ? p : nil
        } catch {
            guard gen == generation else { return nil }
            report(error, list: list, intact: intact)
            return nil
        }
    }

    /// Every failure is logged (the list, its endpoint and the cause). The first one a refresh
    /// shows replaces whatever error was showing. "Check your connection" is only ever said for a
    /// real connection failure: a cause the person can't act on (Spotify sent something RIPdio
    /// couldn't read, a server error) shows nothing when the list was already intact, since the
    /// library on screen is fine, and precise wording otherwise.
    private func report(_ error: Error, list: String, intact: Bool) {
        guard !Self.isCancellation(error) else { return }
        let message = Self.loadFailureMessage(error, intact: intact)
        libraryLog.error("""
            library refresh: \(list, privacy: .public) (\(Self.endpoint(list), privacy: .public)) failed: \
            \(Self.describe(error), privacy: .public); \(message == nil ? "not shown, the list on screen is intact" : "shown", privacy: .public)
            """)
        guard message != nil, !refreshFailed else { return }
        refreshFailed = true
        loadError = quotaError(error, .library) ?? message
    }

    /// What the library strip says for a failed read, or nil to say nothing.
    nonisolated static func loadFailureMessage(_ error: Error, intact: Bool) -> UserFacingError? {
        if let precise = UserFacingError.precise(error) { return precise }
        if intact { return nil }
        switch error {
        case SpotifyError.decoding:
            return UserFacingError(message: "Spotify sent part of your library in a form RIPdio can\u{2019}t read. RIPdio tries again at the next sync.")
        case SpotifyError.server, SpotifyAuthError.refreshFailed:
            return UserFacingError(message: "Spotify had a problem on its side loading your library. RIPdio tries again at the next sync.")
        default:
            return UserFacingError(message: "Couldn\u{2019}t load your library from Spotify. RIPdio tries again at the next sync.")
        }
    }

    nonisolated static func endpoint(_ list: String) -> String {
        switch list {
        case "albums": "/me/albums"
        case "tracks": "/me/tracks"
        case "artists": "/me/following"
        case "playlists": "/me/playlists"
        default: list
        }
    }

    /// The error's type and status for the log, never a value Spotify sent.
    nonisolated static func describe(_ error: Error) -> String {
        switch error {
        case SpotifyError.decoding: "SpotifyError.decoding (the endpoint's decode line above has the JSON path)"
        case let e as SpotifyError: "SpotifyError.\(e)"
        case let e as SpotifyAuthError: "SpotifyAuthError.\(e)"
        case let e as URLError: "URLError \(e.code.rawValue)"
        case let e as KeychainError: "KeychainError \(e.status)"
        default: "\(type(of: error))"
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled
    }

    /// Looks up hearts for URIs not seen in the library yet (an album page's tracks).
    public func checkSaved(_ uris: [String]) async {
        let gen = generation
        // Songs already being checked (the player bar and the mini player ask about the same
        // song at once) aren't asked about twice.
        // Songs and albums the local library already answers for aren't asked about at all, and
        // the rest go out at most 40 to a request. One answered since its list last synced isn't
        // asked again (the player bar asks at every song change).
        let uris = uris.filter { !checking.contains($0) && !libraryAnswers($0) && !checkedSinceSync.contains($0) }
        guard !uris.isEmpty else { return }
        // Blocked: the heart's tooltip says why, so every song change doesn't raise the error again.
        if refreshBlock() { return }
        checking.formUnion(uris)
        // A check from before a reset doesn't clear the new library's in-flight marks.
        defer { if gen == generation { checking.subtract(uris) } }
        for batch in uris.chunked(Self.checkBatch) {
            let flags: [Bool]
            do { flags = try await api.isSaved(batch) } catch {
                if gen == generation, let e = quotaError(error, .hearts) { lastError = e }
                return
            }
            guard gen == generation else { return }
            for (uri, on) in zip(batch, flags) {
                if on { saved.insert(uri) } else { saved.remove(uri) }
                known.insert(uri); checkedSinceSync.insert(uri)
                editCount += 1; touched[uri] = editCount
            }
        }
    }

    private static let checkBatch = 40

    /// Whether the local library settles this URI: it is in a saved list, or its whole list synced
    /// and it is not there (then it is not saved).
    private func libraryAnswers(_ uri: String) -> Bool {
        if listed.contains(uri) { return true }
        if uri.hasPrefix("spotify:track:") { return tracksComplete }
        if uri.hasPrefix("spotify:album:") { return albumsComplete }
        return false
    }

    // MARK: Hearts

    public func isSaved(_ uri: String) -> Bool { saved.contains(uri) }

    /// True once the heart's state is known: loaded with the library, checked, or toggled; or
    /// answered by a fully synced list (a track not in complete Liked Songs is not liked). An
    /// answer Spotify gave for one URI stays until the next sync. The mini player's heart skips
    /// its Spotify check for these.
    public func isSavedKnown(_ uri: String) -> Bool { known.contains(uri) || libraryAnswers(uri) }

    /// Hearts an album and, once Spotify agrees, adds it to (or drops it from) Favorites;
    /// a newly saved album goes to the top of "Recently added".
    public func toggleSaved(_ album: Album) async {
        guard let nowSaved = await toggle(album.uri) else { return }
        var rows = albumRows.filter { $0.album.uri != album.uri }
        // Kept with today's date until Spotify's own row replaces it at the next sync.
        let row = nowSaved ? SavedAlbum(addedAt: stamp(), album: album) : nil
        if let row { rows.insert(row, at: 0) }
        noteEdit(album: album.uri, row)
        setAlbumRows(rows)
        persist()
    }

    /// The same for a song in Favorites' song list.
    public func toggleSaved(_ track: Track) async {
        guard let nowSaved = await toggle(track.uri) else { return }
        var rows = trackRows.filter { $0.track.uri != track.uri }
        let row = nowSaved ? SavedTrack(addedAt: stamp(), track: track) : nil
        if let row { rows.insert(row, at: 0) }
        noteEdit(track: track.uri, row)
        setTrackRows(rows)
        persist()
    }

    /// Flips the heart at once, then tells Spotify; puts it back and reports if Spotify refuses.
    /// An unsaved album or song also leaves Favorites (and the copy on disk).
    public func toggleSaved(uri: String) async {
        guard await toggle(uri) == false else { return }
        if uri.hasPrefix("spotify:album:") { noteEdit(album: uri, nil) } else { noteEdit(track: uri, nil) }
        if albumRows.contains(where: { $0.album.uri == uri }) {
            setAlbumRows(albumRows.filter { $0.album.uri != uri })
        }
        if trackRows.contains(where: { $0.track.uri == uri }) {
            setTrackRows(trackRows.filter { $0.track.uri != uri })
        }
        persist()
    }

    private func stamp() -> String { ISO8601DateFormatter().string(from: now()) }

    /// The new saved state, or nil when Spotify refused (heart restored, error set).
    private func toggle(_ uri: String) async -> Bool? {
        if refreshBlock(), let until = heartsBlockedUntil {
            lastError = .quotaBlocked(.hearts, until: until)
            return nil
        }
        let wasSaved = saved.contains(uri)
        setSavedLocally(uri, !wasSaved)
        let gen = generation
        do {
            try await api.setSaved([uri], saved: !wasSaved)
            // Signed out while Spotify answered: the heart belonged to the old library.
            return gen == generation ? !wasSaved : nil
        } catch {
            guard gen == generation else { return nil }
            setSavedLocally(uri, wasSaved)
            if let e = quotaError(error, .hearts) { lastError = e; return nil }
            lastError = UserFacingError(message: wasSaved
                ? "Couldn't remove that from your favorites. Try again."
                : "Couldn't add that to your favorites. Try again.")
            return nil
        }
    }

    private func setSavedLocally(_ uri: String, _ on: Bool) {
        if on { saved.insert(uri) } else { saved.remove(uri) }
        known.insert(uri); checkedSinceSync.insert(uri)
        editCount += 1; touched[uri] = editCount
    }

    // MARK: Filter and sort

    public func filter(_ text: String, sort: LibrarySort) -> [Album] {
        let q = Self.fold(text.trimmingCharacters(in: .whitespacesAndNewlines))
        let matches = q.isEmpty ? albums : albums.filter { (searchKey[$0.id] ?? "").contains(q) }
        switch sort {
        case .album:
            return matches.sorted { Self.ordered(nameKey[$0.id] ?? "", nameKey[$1.id] ?? "") }
        case .artist:
            return matches.sorted {
                let a = artistKey[$0.id] ?? "", b = artistKey[$1.id] ?? ""
                return a == b ? Self.ordered(nameKey[$0.id] ?? "", nameKey[$1.id] ?? "") : Self.ordered(a, b)
            }
        case .dateAdded:
            // ISO 8601 strings sort as dates; newest first, ties keep Spotify's order.
            return matches.enumerated().sorted {
                let a = addedAt[$0.element.id] ?? "", b = addedAt[$1.element.id] ?? ""
                return a == b ? $0.offset < $1.offset : a > b
            }.map(\.element)
        }
    }

    private func index(_ album: Album) {
        let artistNames = album.artists.map(\.name).joined(separator: " ")
        searchKey[album.id] = Self.fold(album.name + " " + artistNames)
        artistKey[album.id] = Self.artistSortKey(album.artists.first?.name ?? "")
        nameKey[album.id] = Self.fold(album.name)
    }

    /// Lowercased, accents removed.
    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// "The Beatles" files under B.
    static func artistSortKey(_ name: String) -> String {
        let f = fold(name)
        return f.hasPrefix("the ") ? String(f.dropFirst(4)) : f
    }

    private static func ordered(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.numeric]) == .orderedAscending
    }
}
