import Foundation

public enum DiscoveryError: Error, Equatable, Sendable {
    case lastfmMissing
    case lastfmKeyInvalid
    case network
    /// Some items couldn't be checked on Spotify (rate limit, network); these are the ones that
    /// could. Show them, but don't cache them.
    case partial([Album])
}

public struct LFArtist: Sendable, Hashable { public let name: String; public let mbid: String? }
public struct LFTrack: Sendable, Hashable { public let artist: String; public let name: String }
public struct LFAlbum: Sendable, Hashable { public let artist: String; public let name: String }

/// Last.fm's read-only JSON API. Discovery data that Spotify no longer serves.
public actor LastFM {
    public static let baseURL = URL(string: "https://ws.audioscrobbler.com/2.0/")!

    private static let queryAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    private let apiKey: String
    private let session: URLSession

    /// Last.fm puts the API key in the URL, so its requests never use a disk cache (the shared
    /// session would write those URLs to the app's Cache.db).
    public static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCredentialStorage = nil
        return URLSession(configuration: config)
    }()

    public init(apiKey: String, session: URLSession = LastFM.defaultSession) {
        self.apiKey = apiKey
        self.session = session
    }

    public func similarArtists(_ name: String, limit: Int) async throws -> [LFArtist] {
        try await artists("artist.getsimilar", ["artist": name, "limit": "\(limit)"], list: "similarartists")
    }

    public func similarTracks(artist: String, track: String, limit: Int) async throws -> [LFTrack] {
        try await tracks("track.getsimilar", ["artist": artist, "track": track, "limit": "\(limit)"],
                         list: "similartracks")
    }

    public func topAlbums(tag: String, limit: Int) async throws -> [LFAlbum] {
        try await albums("tag.gettopalbums", ["tag": tag, "limit": "\(limit)"], list: "albums")
    }

    public func tagTopTracks(_ tag: String, limit: Int) async throws -> [LFTrack] {
        try await tracks("tag.gettoptracks", ["tag": tag, "limit": "\(limit)"], list: "tracks")
    }

    public func chartTopArtists(limit: Int) async throws -> [LFArtist] {
        try await artists("chart.gettopartists", ["limit": "\(limit)"], list: "artists")
    }

    public func geoTopArtists(country: String, limit: Int) async throws -> [LFArtist] {
        try await artists("geo.gettopartists", ["country": country, "limit": "\(limit)"], list: "topartists")
    }

    public func userTopArtists(user: String, period: String, limit: Int) async throws -> [LFArtist] {
        try await artists("user.gettopartists", ["user": user, "period": period, "limit": "\(limit)"],
                          list: "topartists")
    }

    public func userRecentTracks(user: String, limit: Int) async throws -> [LFTrack] {
        try await tracks("user.getrecenttracks", ["user": user, "limit": "\(limit)"], list: "recenttracks")
    }

    public func userLovedTracks(user: String, limit: Int) async throws -> [LFTrack] {
        try await tracks("user.getlovedtracks", ["user": user, "limit": "\(limit)"], list: "lovedtracks")
    }

    public func topTags(limit: Int) async throws -> [String] {
        struct Tag: Decodable { let name: String }
        let root = try await call("chart.gettoptags", ["limit": "\(limit)"])
        let list: [Tag] = try Self.items(root, list: "tags", key: "tag")
        return list.map(\.name)
    }

    public func artistTopAlbums(_ name: String, limit: Int) async throws -> [LFAlbum] {
        try await albums("artist.gettopalbums", ["artist": name, "limit": "\(limit)"], list: "topalbums")
    }

    public func artistTopTracks(_ name: String, limit: Int) async throws -> [LFTrack] {
        try await tracks("artist.gettoptracks", ["artist": name, "limit": "\(limit)"], list: "toptracks")
    }

    /// Last.fm's listener count for an artist (`artist.getInfo`), or nil when it has none.
    public func artistListeners(_ name: String) async throws -> Int? {
        let root = try await call("artist.getinfo", ["artist": name, "autocorrect": "1"])
        let stats = (root["artist"] as? [String: Any])?["stats"] as? [String: Any]
        // Last.fm sends counts as strings; accept numbers too.
        switch stats?["listeners"] {
        case let s as String: return Int(s)
        case let n as NSNumber: return n.intValue
        default: return nil
        }
    }

    /// The cheapest call that needs a valid key: throws `lastfmKeyInvalid` when Last.fm refuses it.
    public func verifyKey() async throws {
        _ = try await call("chart.gettopartists", ["limit": "1"])
    }

    /// False when Last.fm has no such user (its error 6); throws for a bad key or a network failure.
    public func userExists(_ name: String) async throws -> Bool {
        let root = try await fetch("user.getinfo", ["user": name])
        guard let code = root["error"] as? Int else { return true }
        if code == 6 { return false }
        throw Self.mapError(code)
    }

    // MARK: Shapes

    private struct ArtistName: Decodable {
        let name: String
        init(from d: Decoder) throws {
            // Either a bare string, `{"name": ...}`, or recent-tracks' `{"#text": ...}`.
            if let s = try? d.singleValueContainer().decode(String.self) { name = s; return }
            let c = try d.container(keyedBy: Key.self)
            if let n = try c.decodeIfPresent(String.self, forKey: .name) { name = n; return }
            name = try c.decode(String.self, forKey: .text)
        }
        enum Key: String, CodingKey { case name, text = "#text" }
    }
    private struct RawArtist: Decodable { let name: String; let mbid: String? }
    private struct RawTrack: Decodable { let name: String; let artist: ArtistName }

    private func artists(_ method: String, _ q: [String: String], list: String) async throws -> [LFArtist] {
        let root = try await call(method, q)
        let raw: [RawArtist] = try Self.items(root, list: list, key: "artist")
        return raw.map { LFArtist(name: $0.name, mbid: ($0.mbid?.isEmpty ?? true) ? nil : $0.mbid) }
    }

    private func tracks(_ method: String, _ q: [String: String], list: String) async throws -> [LFTrack] {
        let root = try await call(method, q)
        let raw: [RawTrack] = try Self.items(root, list: list, key: "track")
        return raw.map { LFTrack(artist: $0.artist.name, name: $0.name) }
    }

    private func albums(_ method: String, _ q: [String: String], list: String) async throws -> [LFAlbum] {
        let root = try await call(method, q)
        let raw: [RawTrack] = try Self.items(root, list: list, key: "album")
        return raw.map { LFAlbum(artist: $0.artist.name, name: $0.name) }
    }

    // MARK: Transport

    /// Decodes `root[list][key]`, tolerating Last.fm's habit of sending a lone object instead of
    /// a one-element array, and of omitting the list entirely when it is empty.
    private static func items<T: Decodable>(_ root: [String: Any], list: String, key: String) throws -> [T] {
        guard let container = root[list] as? [String: Any], let value = container[key] else { return [] }
        let array: [Any] = (value as? [Any]) ?? [value]
        do {
            let data = try JSONSerialization.data(withJSONObject: array)
            return try JSONDecoder().decode([T].self, from: data)
        } catch {
            throw DiscoveryError.network
        }
    }

    private func call(_ method: String, _ params: [String: String]) async throws -> [String: Any] {
        let root = try await fetch(method, params)
        if let code = root["error"] as? Int { throw Self.mapError(code) }
        return root
    }

    /// 10 = invalid key, 26 = key suspended: either way the key needs replacing.
    private static func mapError(_ code: Int) -> DiscoveryError {
        (code == 10 || code == 26) ? .lastfmKeyInvalid : .network
    }

    /// The raw JSON reply, Last.fm's own `error` code left in place for the caller.
    private func fetch(_ method: String, _ params: [String: String]) async throws -> [String: Any] {
        guard !apiKey.isEmpty else { throw DiscoveryError.lastfmMissing }
        var c = URLComponents(url: Self.baseURL, resolvingAgainstBaseURL: false)!
        var q = params
        q["method"] = method; q["api_key"] = apiKey; q["format"] = "json"
        // Strict set: URLComponents leaves `+` and `&` literal, and Last.fm reads `+` as a space.
        c.percentEncodedQueryItems = q.sorted { $0.key < $1.key }.map {
            URLQueryItem(name: $0.key, value: $0.value.addingPercentEncoding(withAllowedCharacters: Self.queryAllowed))
        }
        let data: Data
        do {
            (data, _) = try await session.data(from: c.url!)
        } catch {
            if isCancellation(error) { throw CancellationError() }
            throw DiscoveryError.network
        }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DiscoveryError.network
        }
        return root
    }
}
