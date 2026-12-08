import Foundation
import Observation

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

/// Favorites (saved albums, songs, followed artists) and the user's playlists. Pages are appended
/// as they arrive so a large library shows its first albums at once.
@MainActor @Observable
public final class LibraryStore {
    public private(set) var albums: [Album] = []
    public private(set) var tracks: [Track] = []
    public private(set) var artists: [Artist] = []
    public private(set) var playlists: [Playlist] = []
    public private(set) var isLoading = false
    /// Set when a save or unsave fails (after the heart is put back). The UI clears it.
    public var lastError: UserFacingError?
    /// Set when a library load stops early (whatever loaded stays on screen). Cleared when the
    /// next refresh starts; the UI may also dismiss it.
    public var loadError: UserFacingError?

    /// Every URI known to be in the library (albums, tracks), for hearts.
    private var saved: Set<String> = []
    @ObservationIgnored private var addedAt: [String: String] = [:]
    @ObservationIgnored private var searchKey: [String: String] = [:]
    @ObservationIgnored private var artistKey: [String: String] = [:]
    @ObservationIgnored private var nameKey: [String: String] = [:]
    @ObservationIgnored private let api: any LibraryAPI
    @ObservationIgnored private var lastRefresh: ContinuousClock.Instant?
    /// Bumped by `reset()`; a load started before it stops writing.
    @ObservationIgnored private var generation = 0
    /// Songs whose saved check is out now.
    @ObservationIgnored private var checking: Set<String> = []
    /// URIs whose saved state is known (`saved` holds the ones that are saved).
    @ObservationIgnored private var known: Set<String> = []

    /// When the library group's daily allowance comes back, from the app's quota record.
    @ObservationIgnored private let quotaBlockedUntil: @Sendable () -> Date?
    @ObservationIgnored private var blockedUntilStored: Date?

    /// Set while Spotify's daily limit blocks the library group; the heart reads it. Nil when not
    /// blocked.
    public var heartsBlockedUntil: Date? {
        guard let d = blockedUntilStored, d > Date() else { return nil }
        return d
    }

    /// - Parameter quotaBlockedUntil: when the library group's daily allowance comes back (the app
    ///   passes `SpotifyQuota.persistent.blockedUntil(path: "/me/library")`), nil when it isn't spent.
    public init(api: any LibraryAPI, quotaBlockedUntil: @escaping @Sendable () -> Date? = { nil }) {
        self.api = api
        self.quotaBlockedUntil = quotaBlockedUntil
    }

    /// Re-reads the quota record; true while the library group is blocked.
    @discardableResult
    private func refreshBlock() -> Bool {
        if let d = quotaBlockedUntil(), d > Date() { blockedUntilStored = d }
        else if let d = blockedUntilStored, d <= Date() { blockedUntilStored = nil }
        return heartsBlockedUntil != nil
    }

    /// The plain "limit used up until ..." error when `error` is Spotify's daily limit, and the
    /// library group is remembered as blocked until then.
    private func quotaError(_ error: Error, _ feature: QuotaFeature) -> UserFacingError? {
        guard case SpotifyError.rateLimited(let seconds, quotaExceeded: true) = error else { return nil }
        let until = Date().addingTimeInterval(TimeInterval(seconds))
        if until > (blockedUntilStored ?? .distantPast) { blockedUntilStored = until }
        return .quotaBlocked(feature, until: until)
    }

    // MARK: Loading

    /// Forgets the whole library (sign-out). A load still running when this is called writes
    /// nothing more.
    public func reset() {
        albums = []; tracks = []; artists = []; playlists = []
        saved = []; addedAt = [:]; searchKey = [:]; artistKey = [:]; nameKey = [:]
        checking.removeAll(); known.removeAll()
        lastRefresh = nil
        isLoading = false
        lastError = nil
        loadError = nil
        generation += 1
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

    /// Reloads everything. The first load shows pages as they arrive; later loads keep the
    /// current lists on screen and swap in each one when it is complete.
    public func refresh() async {
        let gen = generation
        lastRefresh = .now
        isLoading = true
        loadError = nil
        defer { if gen == generation { isLoading = false } }
        async let a: Void = loadAlbums(gen)
        async let t: Void = loadTracks(gen)
        async let r: Void = loadArtists(gen)
        async let p: Void = loadPlaylists(gen)
        _ = await (a, t, r, p)
    }

    private func loadAlbums(_ gen: Int) async {
        let progressive = albums.isEmpty
        var fresh: [Album] = []
        var offset = 0
        while let page = await fetchPage(gen, { [api, offset] in try await api.savedAlbums(offset: offset) }) {
            for s in page.items {
                addedAt[s.album.id] = s.addedAt
                index(s.album)
                saved.insert(s.album.uri); known.insert(s.album.uri)
            }
            fresh += page.items.map(\.album)
            if progressive || page.next == nil || page.items.isEmpty { albums = fresh }
            offset += page.items.count
            if page.next == nil || page.items.isEmpty { break }
        }
    }

    private func loadTracks(_ gen: Int) async {
        let progressive = tracks.isEmpty
        var fresh: [Track] = []
        var offset = 0
        while let page = await fetchPage(gen, { [api, offset] in try await api.savedTracks(offset: offset) }) {
            page.items.forEach { saved.insert($0.track.uri); known.insert($0.track.uri) }
            fresh += page.items.map(\.track)
            if progressive || page.next == nil || page.items.isEmpty { tracks = fresh }
            offset += page.items.count
            if page.next == nil || page.items.isEmpty { break }
        }
    }

    private func loadArtists(_ gen: Int) async {
        var fresh: [Artist] = []
        var after: String?
        while let page = await fetchPage(gen, { [api, after] in try await api.followedArtists(after: after) }) {
            fresh += page.items
            artists = fresh
            after = page.cursorAfter
            if after == nil || page.items.isEmpty { break }
        }
    }

    private func loadPlaylists(_ gen: Int) async {
        var fresh: [Playlist] = []
        var offset = 0
        while let page = await fetchPage(gen, { [api, offset] in try await api.myPlaylists(offset: offset) }) {
            fresh += page.items
            playlists = fresh
            offset += page.items.count
            if page.next == nil || page.items.isEmpty { break }
        }
    }

    /// One page, or nil when the load should stop: signed out meanwhile, cancelled, or failed
    /// (the failure goes to `loadError` with the precise cause, so a 403 or a 429 halfway through a
    /// big library never leaves Favorites quietly short).
    private func fetchPage<P>(_ gen: Int, _ fetch: @Sendable () async throws -> P) async -> P? {
        do {
            let p = try await fetch()
            return gen == generation ? p : nil
        } catch {
            guard gen == generation, !Self.isCancellation(error) else { return nil }
            if loadError == nil {
                loadError = quotaError(error, .library) ?? UserFacingError(error, fallback: "Couldn't load your library. Check your connection.")
            }
            return nil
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
        let uris = uris.filter { !checking.contains($0) }
        guard !uris.isEmpty else { return }
        // Blocked: the heart's tooltip says why, so every song change doesn't raise the error again.
        if refreshBlock() { return }
        checking.formUnion(uris)
        // A check from before a reset doesn't clear the new library's in-flight marks.
        defer { if gen == generation { checking.subtract(uris) } }
        let flags: [Bool]
        do { flags = try await api.isSaved(uris) } catch {
            if gen == generation, let e = quotaError(error, .hearts) { lastError = e }
            return
        }
        guard gen == generation else { return }
        for (uri, on) in zip(uris, flags) {
            if on { saved.insert(uri) } else { saved.remove(uri) }
            known.insert(uri)
        }
    }

    // MARK: Hearts

    public func isSaved(_ uri: String) -> Bool { saved.contains(uri) }

    /// True once the heart's state is known: loaded with the library, checked, or toggled. The
    /// mini player's heart skips its Spotify check for these.
    public func isSavedKnown(_ uri: String) -> Bool { known.contains(uri) }

    /// Hearts an album and, once Spotify agrees, adds it to (or drops it from) Favorites;
    /// a newly saved album goes to the top of "Recently added".
    public func toggleSaved(_ album: Album) async {
        guard let nowSaved = await toggle(album.uri) else { return }
        albums.removeAll { $0.id == album.id }
        if nowSaved {
            addedAt[album.id] = ISO8601DateFormatter().string(from: Date())
            index(album)
            albums.insert(album, at: 0)
        }
    }

    /// The same for a song in Favorites' song list.
    public func toggleSaved(_ track: Track) async {
        guard let nowSaved = await toggle(track.uri) else { return }
        tracks.removeAll { $0.uri == track.uri }
        if nowSaved { tracks.insert(track, at: 0) }
    }

    /// Flips the heart at once, then tells Spotify; puts it back and reports if Spotify refuses.
    public func toggleSaved(uri: String) async {
        _ = await toggle(uri)
    }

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
        known.insert(uri)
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
