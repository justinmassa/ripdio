import Foundation

/// ListenBrainz's JSON API plus its "labs" similar-artists service. Public reads need no token;
/// a few endpoints (an artist's top recordings) refuse anonymous calls, so the user's token is sent
/// in the `Authorization` header (never the URL) to `api.listenbrainz.org` only.
public actor ListenBrainz {
    public static let apiBase = URL(string: "https://api.listenbrainz.org")!
    public static let labsBase = URL(string: "https://labs.api.listenbrainz.org")!
    /// The only similar-artists model labs accepts without a long filter tail; confirmed 2026-12-06.
    public static let similarArtistsAlgorithm =
        "session_based_days_9000_session_300_contribution_5_threshold_15_limit_50_skip_30"

    /// No disk cache: an account's listening history shouldn't land in the app's Cache.db.
    public static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCredentialStorage = nil
        return URLSession(configuration: config)
    }()

    private static let allowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    private let token: String?
    /// Whether a token is set. Endpoints that refuse anonymous calls aren't worth trying without one.
    public nonisolated let hasToken: Bool
    private let session: URLSession
    private let throttle: PoliteThrottle
    private let sleep: @Sendable (Double) async -> Void

    /// - Parameter sleep: waits out a 429's `X-RateLimit-Reset-In`; injected so tests don't pause.
    public init(token: String? = nil,
                session: URLSession = ListenBrainz.defaultSession,
                throttle: PoliteThrottle = .listenBrainz,
                sleep: @escaping @Sendable (Double) async -> Void = { s in try? await Task.sleep(for: .seconds(s)) }) {
        self.token = (token?.isEmpty ?? true) ? nil : token
        self.hasToken = !(token?.isEmpty ?? true)
        self.session = session
        self.throttle = throttle
        self.sleep = sleep
    }

    // MARK: Endpoints

    public func listenCount(user: String) async throws -> Int {
        struct R: Decodable { struct P: Decodable { let count: Int }; let payload: P }
        let r: R = try await get(path: "/1/user/\(Self.esc(user))/listen-count", userScoped: true)
        return r.payload.count
    }

    /// The username a token belongs to, or nil when ListenBrainz says the token is not valid.
    public func validateToken(_ token: String) async throws -> String? {
        struct R: Decodable { let valid: Bool; let user_name: String? }
        let r: R = try await get(path: "/1/validate-token", tokenOverride: token)
        return r.valid ? r.user_name : nil
    }

    public func recentListens(user: String, count: Int) async throws -> [LBListen] {
        struct R: Decodable {
            struct P: Decodable {
                struct L: Decodable {
                    struct M: Decodable { let artist_name: String; let track_name: String; let release_name: String? }
                    let listened_at: Double; let track_metadata: M
                }
                let listens: [L]
            }
            let payload: P
        }
        let r: R = try await get(path: "/1/user/\(Self.esc(user))/listens",
                                 query: [("count", "\(count)")], userScoped: true)
        return r.payload.listens.map {
            LBListen(artist: $0.track_metadata.artist_name, track: $0.track_metadata.track_name,
                     release: $0.track_metadata.release_name, listenedAt: Date(timeIntervalSince1970: $0.listened_at))
        }
    }

    public func userTopArtists(user: String, range: LBRange, count: Int) async throws -> [LBArtist] {
        try await artistStats(path: "/1/stats/user/\(Self.esc(user))/artists",
                              query: [("range", range.rawValue), ("count", "\(count)")], userScoped: true)
    }

    public func userTopReleaseGroups(user: String, range: LBRange, count: Int) async throws -> [LBReleaseGroup] {
        try await releaseGroupStats(path: "/1/stats/user/\(Self.esc(user))/release-groups",
                                    query: [("range", range.rawValue), ("count", "\(count)")], userScoped: true)
    }

    public func sitewideTopArtists(range: LBRange, count: Int) async throws -> [LBArtist] {
        try await artistStats(path: "/1/stats/sitewide/artists",
                              query: [("range", range.rawValue), ("count", "\(count)")], userScoped: false)
    }

    public func sitewideTopReleaseGroups(range: LBRange, count: Int, offset: Int) async throws -> [LBReleaseGroup] {
        try await releaseGroupStats(path: "/1/stats/sitewide/release-groups",
                                    query: [("range", range.rawValue), ("count", "\(count)"), ("offset", "\(offset)")],
                                    userScoped: false)
    }

    public func cfRecommendations(user: String, count: Int, offset: Int) async throws -> LBRecommendationPage {
        struct R: Decodable {
            struct P: Decodable {
                struct M: Decodable { let recording_mbid: String }
                let mbids: [M]; let total_mbid_count: Int?
            }
            let payload: P
        }
        let r: R = try await get(path: "/1/cf/recommendation/user/\(Self.esc(user))/recording",
                                 query: [("count", "\(count)"), ("offset", "\(offset)")], userScoped: true)
        let ids = r.payload.mbids.map(\.recording_mbid)
        return LBRecommendationPage(mbids: ids, total: r.payload.total_mbid_count ?? ids.count)
    }

    /// The album each recording is on. Recordings with no release are left out. Callers batch
    /// (the service caps a request at a few dozen MBIDs).
    public func recordingAlbums(_ mbids: [String]) async throws -> [String: LBAlbumRef] {
        guard !mbids.isEmpty else { return [:] }
        struct Entry: Decodable {
            struct A: Decodable { let name: String }
            struct R: Decodable { let name: String; let release_group_mbid: String? }
            let artist: A?; let release: R?
        }
        let body: [String: Any] = ["recording_mbids": mbids, "inc": "artist release"]
        // An MBID the service doesn't know comes back as null; it must not sink the whole batch.
        let r: [String: Entry?] = try await send(path: "/1/metadata/recording/", body: body)
        var out: [String: LBAlbumRef] = [:]
        for (id, e) in r {
            guard let artist = e?.artist?.name, let rel = e?.release else { continue }
            out[id] = LBAlbumRef(artist: artist, title: rel.name, releaseGroupMBID: Self.blank(rel.release_group_mbid))
        }
        return out
    }

    /// An artist's most-listened recordings. ListenBrainz refuses this one without a token.
    public func topRecordings(artistMBID: String) async throws -> [LBRecording] {
        struct R: Decodable {
            let recording_name: String; let artist_name: String; let release_name: String?
            let recording_mbid: String?; let total_listen_count: Int?
        }
        let r: [R] = try await get(path: "/1/popularity/top-recordings-for-artist/\(Self.esc(artistMBID))")
        return r.map {
            LBRecording(artist: $0.artist_name, title: $0.recording_name, release: $0.release_name,
                        mbid: Self.blank($0.recording_mbid), listenCount: $0.total_listen_count)
        }
    }

    /// Artists listeners of `artistMBID` also play, most similar first (labs service).
    public func similarArtists(artistMBID: String, limit: Int) async throws -> [LBArtist] {
        struct R: Decodable { let artist_mbid: String?; let name: String; let score: Int? }
        let r: [R] = try await get(base: Self.labsBase, path: "/similar-artists/json",
                                   query: [("artist_mbids", artistMBID), ("algorithm", Self.similarArtistsAlgorithm)])
        return r.prefix(max(limit, 0)).map {
            LBArtist(name: $0.name, mbid: Self.blank($0.artist_mbid), listenCount: $0.score)
        }
    }

    /// Total listens per release group. Groups ListenBrainz has no count for (it sends null) are left out.
    public func releaseGroupPopularity(_ mbids: [String]) async throws -> [String: Int] {
        guard !mbids.isEmpty else { return [:] }
        struct R: Decodable { let release_group_mbid: String; let total_listen_count: Int? }
        let r: [R] = try await send(path: "/1/popularity/release-group", body: ["release_group_mbids": mbids])
        var out: [String: Int] = [:]
        for x in r { if let n = x.total_listen_count { out[x.release_group_mbid] = n } }
        return out
    }

    // MARK: Shapes

    private func artistStats(path: String, query: [(String, String)], userScoped: Bool) async throws -> [LBArtist] {
        struct R: Decodable {
            struct P: Decodable {
                struct A: Decodable { let artist_name: String; let artist_mbid: String?; let listen_count: Int? }
                let artists: [A]?
            }
            let payload: P
        }
        let r: R = try await get(path: path, query: query, userScoped: userScoped)
        return (r.payload.artists ?? []).map {
            LBArtist(name: $0.artist_name, mbid: Self.blank($0.artist_mbid), listenCount: $0.listen_count)
        }
    }

    private func releaseGroupStats(path: String, query: [(String, String)], userScoped: Bool) async throws -> [LBReleaseGroup] {
        struct R: Decodable {
            struct P: Decodable {
                struct G: Decodable {
                    let artist_name: String; let release_group_name: String
                    let release_group_mbid: String?; let listen_count: Int?
                }
                let release_groups: [G]?
            }
            let payload: P
        }
        let r: R = try await get(path: path, query: query, userScoped: userScoped)
        return (r.payload.release_groups ?? []).map {
            LBReleaseGroup(artist: $0.artist_name, title: $0.release_group_name,
                           mbid: Self.blank($0.release_group_mbid), listenCount: $0.listen_count)
        }
    }

    // MARK: Transport

    private static func esc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private static func blank(_ s: String?) -> String? { (s?.isEmpty ?? true) ? nil : s }

    private func get<T: Decodable>(base: URL = ListenBrainz.apiBase, path: String, query: [(String, String)] = [],
                                   userScoped: Bool = false, tokenOverride: String? = nil) async throws -> T {
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        c.percentEncodedPath = path
        if !query.isEmpty {
            c.percentEncodedQueryItems = query.map {
                URLQueryItem(name: $0.0, value: Self.esc($0.1))
            }
        }
        var req = URLRequest(url: c.url!)
        req.httpMethod = "GET"
        return try await perform(req, userScoped: userScoped, tokenOverride: tokenOverride)
    }

    private func send<T: Decodable>(path: String, body: [String: Any]) async throws -> T {
        var c = URLComponents(url: Self.apiBase, resolvingAgainstBaseURL: false)!
        c.percentEncodedPath = path
        var req = URLRequest(url: c.url!)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await perform(req, userScoped: false, tokenOverride: nil)
    }

    private func perform<T: Decodable>(_ base: URLRequest, userScoped: Bool, tokenOverride: String?) async throws -> T {
        var req = base
        req.setValue(RIPdioKit.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        // The token only ever goes to the ListenBrainz API host, never to labs.
        if req.url?.host == Self.apiBase.host, let t = tokenOverride ?? token {
            req.setValue("Token \(t)", forHTTPHeaderField: "Authorization")
        }
        for attempt in 0..<2 {
            await throttle.wait()
            let data: Data, http: HTTPURLResponse
            do {
                let (d, r) = try await session.data(for: req)
                guard let h = r as? HTTPURLResponse else { throw DiscoveryError.network }
                (data, http) = (d, h)
            } catch {
                if isCancellation(error) { throw CancellationError() }
                throw DiscoveryError.network
            }
            switch http.statusCode {
            case 200..<300 where http.statusCode != 204:
                do { return try JSONDecoder().decode(T.self, from: data) } catch { throw DiscoveryError.network }
            case 204: throw DiscoveryError.listenBrainzNotReady
            case 404 where userScoped: throw DiscoveryError.listenBrainzUnknownUser
            case 401 where token == nil && tokenOverride == nil: throw DiscoveryError.listenBrainzMissing
            case 429 where attempt == 0:
                let wait = Double(http.value(forHTTPHeaderField: "X-RateLimit-Reset-In") ?? "") ?? 1
                await sleep(min(max(wait, 0), 10))
            case 429, 500..<600: throw DiscoveryError.serviceBusy(.listenBrainz)
            default: throw DiscoveryError.network
            }
        }
        throw DiscoveryError.serviceBusy(.listenBrainz)
    }
}
