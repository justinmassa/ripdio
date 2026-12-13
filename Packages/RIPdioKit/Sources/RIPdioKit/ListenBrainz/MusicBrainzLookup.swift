import Foundation

/// MusicBrainz lookups ListenBrainz needs: an artist's MBID from a name, and the best-known
/// albums for a genre. Artist answers are cached on disk (hits 30 days, misses 7); failures
/// are never cached.
public actor MusicBrainzLookup {
    static let hitTTL: TimeInterval = 30 * 86400
    static let missTTL: TimeInterval = 7 * 86400

    private struct Entry: Codable { var mbid: String?; var storedAt: Date }

    private let session: URLSession
    private let throttle: PoliteThrottle
    private let fileURL: URL
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Double) async -> Void
    private var cache: [String: Entry]
    /// Labels looked up this run (nil = MusicBrainz has no such label); not saved to disk.
    var labelInfo: [String: RecordLabel?] = [:]

    /// The longest and default waits before retrying a "server busy" 503, in seconds.
    static let busyWaitCap: Double = 5, busyWaitDefault: Double = 2

    /// - Parameter sleep: waits out a 503's `Retry-After`; injected so tests don't pause.
    public init(session: URLSession = .shared, throttle: PoliteThrottle = .musicBrainz,
                cacheDirectory: URL = SpotifyResolver.defaultCacheDirectory,
                now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (Double) async -> Void = { s in try? await Task.sleep(for: .seconds(s)) }) {
        self.session = session
        self.throttle = throttle
        self.fileURL = cacheDirectory.appendingPathComponent("mb-artists.json")
        self.now = now
        self.sleep = sleep
        if let data = try? Data(contentsOf: fileURL),
           let loaded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            cache = loaded
        } else {
            cache = [:]
        }
    }

    /// The MBID of the artist whose name matches exactly (after normalizing), or nil. No near misses.
    public func artistMBID(_ name: String) async throws -> String? {
        let key = TitleNormalizer.normalize(name)
        guard !key.isEmpty else { return nil }
        if let e = cache[key], now().timeIntervalSince(e.storedAt) <= (e.mbid == nil ? Self.missTTL : Self.hitTTL) {
            return e.mbid
        }
        let data = try await get("artist", query: "artist:\"\(Self.escape(name))\"", limit: 5)
        let found = try Self.decode(ArtistSearch.self, data).artists
            .first { TitleNormalizer.normalize($0.name) == key }?.id
        cache[key] = Entry(mbid: found, storedAt: now())
        persist()
        return found
    }

    /// Records MBIDs learned elsewhere (ListenBrainz's similar-artists answer carries them), so those
    /// names need no search. Blank names or MBIDs are ignored.
    public func remember(_ pairs: [(name: String, mbid: String)]) {
        var changed = false
        for (name, mbid) in pairs {
            let key = TitleNormalizer.normalize(name)
            guard !key.isEmpty, !mbid.isEmpty else { continue }
            if let e = cache[key], e.mbid == mbid, now().timeIntervalSince(e.storedAt) <= Self.hitTTL { continue }
            cache[key] = Entry(mbid: mbid, storedAt: now())
            changed = true
        }
        if changed { persist() }
    }

    /// Official albums tagged with a genre, most relevant first.
    public func releaseGroups(tag: String, limit: Int) async throws -> [LBReleaseGroup] {
        let q = "tag:\"\(Self.escape(tag))\" AND primarytype:album AND status:official"
        let data = try await get("release-group", query: q, limit: limit)
        return try Self.decode(ReleaseGroupSearch.self, data).releaseGroups.compactMap { rg in
            guard let artist = rg.artistCredit?.first?.name, !artist.isEmpty else { return nil }
            return LBReleaseGroup(artist: artist, title: rg.title, mbid: rg.id)
        }
    }

    /// An artist's links (official homepage, Wikipedia, Wikidata, streaming pages), from the
    /// artist lookup with `inc=url-rels`. Not cached here: `ArtistAboutSource` keeps what it makes
    /// of them. An ID that isn't an MBID is never sent.
    public func artistURLRelations(mbid: String) async throws -> [MBURLRelation] {
        let id = mbid.lowercased()
        guard id.count == 36, id.allSatisfy({ $0.isHexDigit || $0 == "-" }),
              let url = URL(string: "https://musicbrainz.org/ws/2/artist/\(id)?inc=url-rels&fmt=json") else { return [] }
        let data = try await get(url)
        return try Self.decode(ArtistLookup.self, data).relations?.compactMap { r in
            guard let resource = r.url?.resource, let link = URL(string: resource) else { return nil }
            return MBURLRelation(type: r.type, url: link, ended: r.ended ?? false)
        } ?? []
    }

    // MARK: - Private

    func get(_ entity: String, query: String, limit: Int, offset: Int = 0) async throws -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
        guard let url = URL(string: "https://musicbrainz.org/ws/2/\(entity)?query=\(encoded)&limit=\(limit)\(offset > 0 ? "&offset=\(offset)" : "")&fmt=json") else {
            throw DiscoveryError.network
        }
        return try await get(url)
    }

    /// One MusicBrainz GET: the shared 1-a-second throttle, the User-Agent, and one retry on 503.
    func get(_ url: URL) async throws -> Data {
        guard let data = try await get(url, acceptingNotFound: false) else { throw DiscoveryError.network }
        return data
    }

    /// As `get(_:)`, but a 404 can come back as nil (a lookup of something that does not exist).
    func get(_ url: URL, acceptingNotFound: Bool) async throws -> Data? {
        var req = URLRequest(url: url)
        req.setValue(RIPdioKit.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        // MusicBrainz often answers 503 "server busy" under load: wait (Retry-After, at most 5s)
        // and try once more before failing.
        for attempt in 0..<2 {
            await throttle.wait()
            let data: Data, http: HTTPURLResponse
            do {
                let (d, r) = try await session.data(for: req)
                guard let h = r as? HTTPURLResponse else { throw DiscoveryError.network }
                (data, http) = (d, h)
            } catch {
                throw DiscoveryError.network
            }
            if (200..<300).contains(http.statusCode) { return data }
            if acceptingNotFound, http.statusCode == 404 { return nil }
            guard http.statusCode == 503, attempt == 0 else {
                throw Self.isBusy(http.statusCode) ? DiscoveryError.serviceBusy(.musicBrainz) : DiscoveryError.network
            }
            let wait = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? Self.busyWaitDefault
            await sleep(min(max(wait, 0), Self.busyWaitCap))
        }
        throw DiscoveryError.serviceBusy(.musicBrainz)
    }

    private static func isBusy(_ status: Int) -> Bool { status == 429 || (500..<600).contains(status) }

    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw DiscoveryError.network }
    }

    /// Lucene phrase escaping: backslash and double quote.
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    private func persist() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(cache) { try? data.write(to: fileURL, options: .atomic) }
    }

    private struct ArtistSearch: Decodable {
        struct Artist: Decodable { let id: String; let name: String }
        let artists: [Artist]
    }

    private struct ArtistLookup: Decodable {
        struct Relation: Decodable {
            struct Target: Decodable { let resource: String }
            let type: String
            let ended: Bool?
            let url: Target?
        }
        let relations: [Relation]?
    }

    private struct ReleaseGroupSearch: Decodable {
        struct Credit: Decodable { let name: String }
        struct RG: Decodable {
            let id: String
            let title: String
            let artistCredit: [Credit]?
            enum CodingKeys: String, CodingKey { case id, title, artistCredit = "artist-credit" }
        }
        let releaseGroups: [RG]
        enum CodingKeys: String, CodingKey { case releaseGroups = "release-groups" }
    }
}

/// One of an artist's links on MusicBrainz ("official homepage", "wikipedia", "wikidata",
/// "free streaming", ...). `ended` marks a link MusicBrainz records as no longer current.
public struct MBURLRelation: Equatable, Sendable {
    public let type: String
    public let url: URL
    public let ended: Bool

    public init(type: String, url: URL, ended: Bool = false) {
        self.type = type
        self.url = url
        self.ended = ended
    }
}
