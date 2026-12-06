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
    private var cache: [String: Entry]

    public init(session: URLSession = .shared, throttle: PoliteThrottle = .musicBrainz,
                cacheDirectory: URL = SpotifyResolver.defaultCacheDirectory,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.session = session
        self.throttle = throttle
        self.fileURL = cacheDirectory.appendingPathComponent("mb-artists.json")
        self.now = now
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

    // MARK: - Private

    private func get(_ entity: String, query: String, limit: Int) async throws -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
        guard let url = URL(string: "https://musicbrainz.org/ws/2/\(entity)?query=\(encoded)&limit=\(limit)&fmt=json") else {
            throw DiscoveryError.network
        }
        var req = URLRequest(url: url)
        req.setValue(RIPdioKit.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        await throttle.wait()
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw DiscoveryError.network
            }
            return data
        } catch let e as DiscoveryError {
            throw e
        } catch {
            throw DiscoveryError.network
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw DiscoveryError.network }
    }

    /// Lucene phrase escaping: backslash and double quote.
    private static func escape(_ s: String) -> String {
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
