import Foundation
import os

/// Request log for debugging: `log stream --predicate 'subsystem == "app.ripdio"'`. Paths are
/// public; query strings (search terms, IDs) are private. Never logs tokens or bodies.
let apiLog = Logger(subsystem: "app.ripdio", category: "spotify")

public actor SpotifyAPI {
    public static let defaultBaseURL = URL(string: "https://api.spotify.com/v1")!
    /// Longest `Retry-After` the client will sleep through before its one automatic retry.
    static let maxAutoRetryWait = 30
    /// When true for the current task, a 429 throws `rateLimited` at once instead of sleeping
    /// `Retry-After`. The playback coordinator sets it for its serial chain, so a rate-limited call
    /// never holds Pause or Next behind a sleep; library loads and discovery keep the one wait.
    @TaskLocal public static var failFastOnRateLimit = false
    static let libraryBatch = 40

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    private let tokens: SpotifyTokenProviding
    private let session: URLSession
    private let baseURL: URL
    private let sleep: @Sendable (Int) async throws -> Void
    /// Collects every name Spotify sends, for rAIdio's request guard.
    private let nameCorpus: SpotifyNameCorpus?
    /// The daily allowance: no request leaves while it is spent; every request is counted.
    public nonisolated let quota: SpotifyQuota

    public init(tokens: SpotifyTokenProviding,
                session: URLSession = .shared,
                baseURL: URL = URL(string: "https://api.spotify.com/v1")!,
                nameCorpus: SpotifyNameCorpus? = nil,
                quota: SpotifyQuota = SpotifyQuota(),
                sleep: @escaping @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.quota = quota
        self.nameCorpus = nameCorpus
        self.tokens = tokens
        self.session = session
        self.baseURL = baseURL
        self.sleep = sleep
    }

    // MARK: - Library

    public func savedAlbums(offset: Int) async throws -> Page<SavedAlbum> {
        try await get("/me/albums", ["limit": "50", "offset": "\(offset)"])
    }

    public func savedTracks(offset: Int) async throws -> Page<SavedTrack> {
        try await get("/me/tracks", ["limit": "50", "offset": "\(offset)"])
    }

    /// Cursor-paged: pass the previous page's `cursorAfter`.
    public func followedArtists(after: String?) async throws -> Page<Artist> {
        struct Envelope: Decodable { let artists: Page<Artist> }
        var q = ["type": "artist", "limit": "50"]
        if let after { q["after"] = after }
        let e: Envelope = try await get("/me/following", q)
        return e.artists
    }

    public func setSaved(_ uris: [String], saved: Bool) async throws {
        for chunk in uris.chunked(Self.libraryBatch) {
            try await sendVoid(Request(method: saved ? "PUT" : "DELETE", path: "/me/library",
                                       query: ["uris": chunk.joined(separator: ",")]))
        }
    }

    public func isSaved(_ uris: [String]) async throws -> [Bool] {
        var out: [Bool] = []
        for chunk in uris.chunked(Self.libraryBatch) {
            out += try await get("/me/library/contains", ["uris": chunk.joined(separator: ",")]) as [Bool]
        }
        return out
    }

    // MARK: - Catalog

    public func album(id: String) async throws -> Album { try await get("/albums/\(id)") }

    public func albumTracks(id: String, offset: Int) async throws -> Page<Track> {
        try await get("/albums/\(id)/tracks", ["limit": "50", "offset": "\(offset)"])
    }

    public func artist(id: String) async throws -> Artist { try await get("/artists/\(id)") }

    /// Development Mode caps this endpoint at 10 a page (Spotify's reference: "Maximum: 10"); a
    /// larger limit is refused outright, which left every artist page empty (F73).
    public static let artistAlbumsPageSize = 10

    public func artistAlbums(id: String, groups: [AlbumGroup], offset: Int) async throws -> Page<Album> {
        try await get("/artists/\(id)/albums", [
            "include_groups": groups.map(\.rawValue).joined(separator: ","),
            "limit": "\(Self.artistAlbumsPageSize)", "offset": "\(offset)",
        ])
    }

    /// Dev Mode caps search at 10 results per page.
    public func search(_ q: String, types: [SearchType], offset: Int) async throws -> SearchResults {
        try await get("/search", [
            "q": q, "type": types.map(\.rawValue).joined(separator: ","),
            "limit": "10", "offset": "\(offset)",
        ])
    }

    // MARK: - User

    public func me() async throws -> SpotifyUser { try await get("/me") }

    public func myPlaylists(offset: Int) async throws -> Page<Playlist> {
        try await get("/me/playlists", ["limit": "50", "offset": "\(offset)"])
    }

    public func playlistItems(id: String, offset: Int) async throws -> Page<PlaylistItem> {
        try await get("/playlists/\(id)/items", ["limit": "50", "offset": "\(offset)"])
    }

    public func createPlaylist(name: String, description: String?, isPublic: Bool) async throws -> Playlist {
        var body: [String: Any] = ["name": name, "public": isPublic]
        if let description { body["description"] = description }
        return try await send(Request(method: "POST", path: "/me/playlists", body: body))
    }

    @discardableResult
    public func addItems(playlistID: String, uris: [String], position: Int?) async throws -> String {
        var body: [String: Any] = ["uris": uris]
        if let position { body["position"] = position }
        return try await snapshot(Request(method: "POST", path: "/playlists/\(playlistID)/items", body: body))
    }

    @discardableResult
    public func removeItems(playlistID: String, uris: [String], snapshotID: String?) async throws -> String {
        var body: [String: Any] = ["items": uris.map { ["uri": $0] }]
        if let snapshotID { body["snapshot_id"] = snapshotID }
        return try await snapshot(Request(method: "DELETE", path: "/playlists/\(playlistID)/items", body: body))
    }

    @discardableResult
    public func reorder(playlistID: String, rangeStart: Int, insertBefore: Int, snapshotID: String?) async throws -> String {
        var body: [String: Any] = ["range_start": rangeStart, "insert_before": insertBefore]
        if let snapshotID { body["snapshot_id"] = snapshotID }
        return try await snapshot(Request(method: "PUT", path: "/playlists/\(playlistID)/items", body: body))
    }

    public func topArtists(range: TimeRange) async throws -> [Artist] {
        let p: Page<Artist> = try await get("/me/top/artists", ["time_range": range.rawValue, "limit": "50"])
        return p.items
    }

    public func topTracks(range: TimeRange) async throws -> [Track] {
        let p: Page<Track> = try await get("/me/top/tracks", ["time_range": range.rawValue, "limit": "50"])
        return p.items
    }

    public func recentlyPlayed(limit: Int = 50) async throws -> [PlayHistory] {
        let p: Page<PlayHistory> = try await get("/me/player/recently-played", ["limit": "\(limit)"])
        return p.items
    }

    // MARK: - Player

    public func devices() async throws -> [Device] {
        struct Envelope: Decodable { let devices: [Device] }
        let e: Envelope = try await get("/me/player/devices")
        return e.devices
    }

    /// Nil when nothing is playing (Spotify answers 204).
    public func playbackState() async throws -> PlaybackState? {
        let (data, status) = try await perform(Request(method: "GET", path: "/me/player"))
        if status == 204 || data.isEmpty { return nil }
        return try decode(data, path: "/me/player")
    }

    public func transfer(to deviceID: String, play: Bool) async throws {
        try await sendVoid(Request(method: "PUT", path: "/me/player",
                                   body: ["device_ids": [deviceID], "play": play]))
    }

    public func play(deviceID: String?, contextURI: String?, offsetURI: String?,
                     uris: [String]?, positionMs: Int?) async throws {
        var body: [String: Any] = [:]
        if let contextURI { body["context_uri"] = contextURI }
        if let uris { body["uris"] = uris }
        if let offsetURI { body["offset"] = ["uri": offsetURI] }
        if let positionMs { body["position_ms"] = positionMs }
        try await sendVoid(Request(method: "PUT", path: "/me/player/play",
                                   query: deviceID.map { ["device_id": $0] } ?? [:],
                                   body: body.isEmpty ? nil : body))
    }

    /// The player calls take the device to act on; nil acts on whichever device is active.
    public func pause(deviceID: String? = nil) async throws {
        try await sendVoid(Request(method: "PUT", path: "/me/player/pause", query: Self.device(deviceID)))
    }
    public func resume(deviceID: String? = nil) async throws {
        try await sendVoid(Request(method: "PUT", path: "/me/player/play", query: Self.device(deviceID)))
    }
    public func next() async throws { try await sendVoid(Request(method: "POST", path: "/me/player/next")) }
    public func previous() async throws { try await sendVoid(Request(method: "POST", path: "/me/player/previous")) }

    public func seek(ms: Int, deviceID: String? = nil) async throws {
        try await sendVoid(Request(method: "PUT", path: "/me/player/seek",
                                   query: Self.device(deviceID).merging(["position_ms": "\(ms)"]) { a, _ in a }))
    }

    public func volume(percent: Int, deviceID: String? = nil) async throws {
        try await sendVoid(Request(method: "PUT", path: "/me/player/volume",
                                   query: Self.device(deviceID).merging(
                                       ["volume_percent": "\(min(max(percent, 0), 100))"]) { a, _ in a }))
    }

    private static func device(_ id: String?) -> [String: String] { id.map { ["device_id": $0] } ?? [:] }

    public func setShuffle(_ on: Bool) async throws {
        try await sendVoid(Request(method: "PUT", path: "/me/player/shuffle", query: ["state": on ? "true" : "false"]))
    }

    public func setRepeat(_ mode: RepeatMode) async throws {
        try await sendVoid(Request(method: "PUT", path: "/me/player/repeat", query: ["state": mode.rawValue]))
    }

    // MARK: - Transport

    struct Request: @unchecked Sendable {
        var method: String
        var path: String
        var query: [String: String] = [:]
        var body: [String: Any]? = nil
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String] = [:]) async throws -> T {
        try await send(Request(method: "GET", path: path, query: query))
    }

    private func send<T: Decodable>(_ req: Request) async throws -> T {
        let (data, _) = try await perform(req)
        return try decode(data, path: req.path)
    }

    private func sendVoid(_ req: Request) async throws {
        _ = try await perform(req)
    }

    private func snapshot(_ req: Request) async throws -> String {
        struct S: Decodable { let snapshotId: String }
        let s: S = try await send(req)
        return s.snapshotId
    }

    /// A body that doesn't decode is logged with the endpoint and where in the JSON it broke
    /// (field names and indexes, never values), so a 200 that fails a screen is never silent.
    private func decode<T: Decodable>(_ data: Data, path: String) throws -> T {
        nameCorpus?.record(data)
        do { return try Self.decoder.decode(T.self, from: data) }
        catch {
            let endpoint = SpotifyQuota.endpoint(path)
            apiLog.error("Couldn't decode \(endpoint, privacy: .public): \(Self.decodingSummary(error), privacy: .public)")
            throw SpotifyError.decoding(String(describing: error))
        }
    }

    /// "valueNotFound String at items[9].owner.id": the kind, the type and the JSON path, without
    /// Spotify's values (names could be the person's).
    static func decodingSummary(_ error: Error) -> String {
        func path(_ c: DecodingError.Context) -> String {
            c.codingPath.reduce("") { s, k in
                if let i = k.intValue { return s + "[\(i)]" }
                return s.isEmpty ? k.stringValue : s + "." + k.stringValue
            }
        }
        guard let e = error as? DecodingError else { return "\(type(of: error))" }
        switch e {
        case .valueNotFound(let t, let c): return "valueNotFound \(t) at \(path(c))"
        case .typeMismatch(let t, let c): return "typeMismatch \(t) at \(path(c))"
        case .keyNotFound(let k, let c): return "keyNotFound \(k.stringValue) at \(path(c))"
        case .dataCorrupted(let c): return "dataCorrupted at \(path(c))"
        @unknown default: return "DecodingError"
        }
    }

    private func urlRequest(_ req: Request, token: String) throws -> URLRequest {
        var comps = URLComponents(url: baseURL.appendingPathComponent(req.path), resolvingAgainstBaseURL: false)!
        if !req.query.isEmpty {
            // Sorted for stable URLs; encoded with a strict set so `,` `:` and `&` in values survive.
            comps.percentEncodedQueryItems = req.query.sorted { $0.key < $1.key }.map {
                URLQueryItem(name: $0.key, value: $0.value.addingPercentEncoding(withAllowedCharacters: Self.queryAllowed))
            }
        }
        var r = URLRequest(url: comps.url!)
        r.httpMethod = req.method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body = req.body {
            r.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    private static let queryAllowed = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// One request with the retry policy: a 401 invalidates the token and retries once; a 429
    /// sleeps `Retry-After` and retries once (never under `failFastOnRateLimit`). Everything else
    /// maps to `SpotifyError`.
    private func perform(_ req: Request) async throws -> (Data, Int) {
        var refreshed = false
        var waited = false
        while true {
            try quota.checkAvailable(path: req.path)
            let token = try await tokens.accessToken()
            let request = try urlRequest(req, token: token)
            quota.recordRequest(path: req.path)
            let started = Date()
            let (data, resp) = try await session.data(for: request)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            apiLog.debug("\(request.httpMethod ?? "GET", privacy: .public) \(request.url?.path ?? "", privacy: .public)?\(request.url?.query ?? "", privacy: .private) -> \(status, privacy: .public) in \(Int(Date().timeIntervalSince(started) * 1000), privacy: .public)ms")
            if (200..<300).contains(status) { return (data, status) }
            let info = ErrorInfo(data)
            switch status {
            case 401:
                if refreshed { throw SpotifyError.unauthorized }
                refreshed = true
                await tokens.invalidateAccessToken()
            case 429:
                let header = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")
                let given = Self.retryAfterSeconds(header, now: Date())
                let retryAfter = given ?? 1
                apiLog.notice("429 on \(request.url?.path ?? "", privacy: .public): Retry-After \(header ?? "missing", privacy: .public), reason \(info.reason ?? "none", privacy: .public)")
                // The daily allowance is spent: retrying only spends more. Nothing goes out until
                // Spotify's reset time (a missing or short Retry-After means the next daily reset).
                if info.reason == "QUOTA_EXCEEDED" {
                    let until = quota.recordExhausted(path: req.path, retryAfter: given)
                    let left = max(1, Int(until.timeIntervalSinceNow.rounded(.up)))
                    throw SpotifyError.rateLimited(retryAfter: left, quotaExceeded: true)
                }
                if waited || retryAfter > Self.maxAutoRetryWait || Self.failFastOnRateLimit {
                    throw SpotifyError.rateLimited(retryAfter: retryAfter, quotaExceeded: info.reason == "QUOTA_EXCEEDED")
                }
                waited = true
                try await sleep(retryAfter)
            case 403:
                // Any mention of Premium is a Premium problem. Spotify's wording for an app owner
                // without Premium ("... premium subscription required for the owner of the app")
                // never says "premium required", and points at the owner's account.
                let message = info.message
                // Spotify's exact wording for an app owner without Premium is unconfirmed: keep
                // the message in the log so the next report shows it (second review M6).
                apiLog.notice("403 on \(request.url?.path ?? "", privacy: .public): reason \(info.reason ?? "none", privacy: .public), message \(message, privacy: .public)")
                if message.localizedCaseInsensitiveContains("premium"),
                   message.localizedCaseInsensitiveContains("owner") {
                    throw SpotifyError.appOwnerPremiumRequired
                }
                if info.reason == "PREMIUM_REQUIRED" || message.localizedCaseInsensitiveContains("premium") {
                    throw SpotifyError.premiumRequired
                }
                throw SpotifyError.forbidden(reason: info.reason ?? (info.message.isEmpty ? nil : info.message))
            case 404:
                if info.reason == "NO_ACTIVE_DEVICE" { throw SpotifyError.noActiveDevice }
                apiLog.notice("404 on \(request.url?.path ?? "", privacy: .public): reason \(info.reason ?? "none", privacy: .public)")
                throw SpotifyError.notFound
            default:
                apiLog.notice("\(status, privacy: .public) on \(request.url?.path ?? "", privacy: .public)")
                throw SpotifyError.server(status)
            }
        }
    }

    /// Retry-After in seconds: a number of seconds, or an HTTP date (seconds from `now`). Nil
    /// when missing or unreadable.
    static func retryAfterSeconds(_ header: String?, now: Date) -> Int? {
        guard let header = header?.trimmingCharacters(in: .whitespaces), !header.isEmpty else { return nil }
        if let s = Int(header) { return max(0, s) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = f.date(from: header) else { return nil }
        return max(0, Int(date.timeIntervalSince(now).rounded(.up)))
    }

    private struct ErrorInfo {
        let reason: String?
        let message: String
        init(_ data: Data) {
            struct Body: Decodable { struct E: Decodable { let reason: String?; let message: String? }; let error: E? }
            let b = try? JSONDecoder().decode(Body.self, from: data)
            reason = b?.error?.reason
            message = b?.error?.message ?? ""
        }
    }
}

extension Array {
    func chunked(_ size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return isEmpty ? [] : [self] }
        return stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
