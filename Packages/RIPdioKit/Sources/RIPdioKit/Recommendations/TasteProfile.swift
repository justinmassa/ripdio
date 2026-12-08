import Foundation

/// What the AI hears about the listener: a few cuts of their ListenBrainz history plus what they
/// typed. Nothing in here comes from Spotify (Policy III.14).
public struct TasteProfile: Codable, Sendable, Equatable {
    public var recent: [String]
    public var topArtistsMonth: [String]
    public var topArtistsAllTime: [String]
    public var topAlbumsYear: [String]
    public var topAlbumsAllTime: [String]
    public var typed: String

    public init(recent: [String] = [], topArtistsMonth: [String] = [], topArtistsAllTime: [String] = [],
                topAlbumsYear: [String] = [], topAlbumsAllTime: [String] = [], typed: String = "") {
        self.recent = recent; self.topArtistsMonth = topArtistsMonth; self.topArtistsAllTime = topArtistsAllTime
        self.topAlbumsYear = topAlbumsYear; self.topAlbumsAllTime = topAlbumsAllTime; self.typed = typed
    }

    /// Little to go on: no typed taste and no ListenBrainz top artists or albums yet.
    public var isThin: Bool {
        typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && topArtistsMonth.isEmpty
            && topArtistsAllTime.isEmpty && topAlbumsYear.isEmpty && topAlbumsAllTime.isEmpty
    }

    /// The fixed headings. RIPdio's own text: the request guard allows it.
    public enum Heading {
        public static let recent = "Albums I played recently:"
        public static let artistsMonth = "My top artists this month:"
        public static let artistsAllTime = "My top artists of all time:"
        public static let albumsYear = "My top albums this year:"
        public static let albumsAllTime = "My top albums of all time:"
        public static let typed = "In my own words:"
        public static let all = [recent, artistsMonth, artistsAllTime, albumsYear, albumsAllTime, typed]
    }

    /// The headings and their lines, empty sections left out. Nothing else.
    public var promptText: String {
        var parts: [String] = []
        func section(_ heading: String, _ lines: [String]) {
            guard !lines.isEmpty else { return }
            parts.append(([heading] + lines.map { "- \($0)" }).joined(separator: "\n"))
        }
        section(Heading.recent, recent)
        section(Heading.artistsMonth, topArtistsMonth)
        section(Heading.artistsAllTime, topArtistsAllTime)
        section(Heading.albumsYear, topAlbumsYear)
        section(Heading.albumsAllTime, topAlbumsAllTime)
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { parts.append(Heading.typed + "\n" + t) }
        return parts.joined(separator: "\n\n")
    }

    public var isEmpty: Bool {
        recent.isEmpty && topArtistsMonth.isEmpty && topArtistsAllTime.isEmpty && topAlbumsYear.isEmpty
            && topAlbumsAllTime.isEmpty && typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// "Artist – Album", the one way RIPdio writes an album in AI text.
    static func line(artist: String, album: String) -> String { "\(artist) – \(album)" }
}

public protocol TasteProviding: Sendable {
    func profile(username: String?, typed: String) async throws -> TasteProfile
}

/// Builds the taste profile from five ListenBrainz reads, cached on disk for 24 hours per username.
/// Typed text is never cached: it is applied fresh on every call.
public actor TasteProfileBuilder: TasteProviding {
    static let ttl: TimeInterval = 86_400
    /// The profile's file in the cache directory. It holds ListenBrainz listening data, so
    /// sign-out deletes it.
    public static let fileName = "taste-profile.json"
    static let recentFetch = 100
    static let recentKeep = 40
    static let topCount = 25

    private struct Cached: Codable {
        var username: String
        var storedAt: Date
        var profile: TasteProfile
    }

    private let listenBrainz: any RAIdioListenBrainz
    private let fileURL: URL
    private let now: @Sendable () -> Date

    public init(listenBrainz: any RAIdioListenBrainz,
                cacheDirectory: URL = SpotifyResolver.defaultCacheDirectory,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.listenBrainz = listenBrainz
        self.fileURL = cacheDirectory.appendingPathComponent(Self.fileName)
        self.now = now
    }

    /// - Throws: `.listenBrainzMissing` with neither a username nor typed text;
    ///   `.listenBrainzNotReady` when ListenBrainz has nothing yet (every read a 204) and nothing
    ///   was typed. Other ListenBrainz errors (unknown user, network) pass through.
    public func profile(username: String?, typed: String) async throws -> TasteProfile {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !user.isEmpty else {
            if typed.isEmpty { throw DiscoveryError.listenBrainzMissing }
            return TasteProfile(typed: typed)
        }
        var profile: TasteProfile
        if let cached = readCache(user) {
            profile = cached
        } else {
            profile = try await fetch(user)
        }
        profile.typed = typed
        if profile.isEmpty { throw DiscoveryError.listenBrainzNotReady }
        return profile
    }

    // MARK: ListenBrainz

    private func fetch(_ user: String) async throws -> TasteProfile {
        let lb = listenBrainz
        let listens = try await Self.read { try await lb.recentListens(user: user, count: Self.recentFetch) }
        let month = try await Self.read { try await lb.userTopArtists(user: user, range: .thisMonth, count: Self.topCount) }
        let allArtists = try await Self.read { try await lb.userTopArtists(user: user, range: .allTime, count: Self.topCount) }
        let year = try await Self.read { try await lb.userTopReleaseGroups(user: user, range: .thisYear, count: Self.topCount) }
        let allAlbums = try await Self.read { try await lb.userTopReleaseGroups(user: user, range: .allTime, count: Self.topCount) }
        let notReady = [listens == nil, month == nil, allArtists == nil, year == nil, allAlbums == nil].filter { $0 }.count

        let profile = TasteProfile(
            recent: Self.recentAlbums(listens ?? []),
            topArtistsMonth: Self.distinct((month ?? []).map(\.name)),
            topArtistsAllTime: Self.distinct((allArtists ?? []).map(\.name)),
            topAlbumsYear: Self.distinct((year ?? []).map { TasteProfile.line(artist: $0.artist, album: $0.title) }),
            topAlbumsAllTime: Self.distinct((allAlbums ?? []).map { TasteProfile.line(artist: $0.artist, album: $0.title) }))
        // A 204 is never cached: a profile with any section not calculated yet is asked for again.
        if notReady == 0 { writeCache(user, profile) }
        return profile
    }

    /// One read; nil when ListenBrainz answered 204 ("not calculated yet"), which leaves that
    /// section empty. Anything else fails the profile.
    private static func read<T: Sendable>(_ op: () async throws -> [T]) async throws -> [T]? {
        do { return try await op() } catch DiscoveryError.listenBrainzNotReady { return nil }
    }

    /// Up to 40 distinct "artist – release", most recent first. Listens with no release are skipped.
    static func recentAlbums(_ listens: [LBListen]) -> [String] {
        let lines = listens.compactMap { l -> String? in
            guard let r = l.release?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty,
                  !l.artist.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return TasteProfile.line(artist: l.artist, album: r)
        }
        return Array(distinct(lines).prefix(recentKeep))
    }

    private static func distinct(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.filter { s in
            let t = s.trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && seen.insert(Fold.fold(t)).inserted
        }
    }

    // MARK: Disk

    private func readCache(_ user: String) -> TasteProfile? {
        guard let data = try? Data(contentsOf: fileURL),
              let c = try? JSONDecoder().decode(Cached.self, from: data),
              c.username == user.lowercased() else { return nil }
        let age = now().timeIntervalSince(c.storedAt)
        guard age >= 0, age < Self.ttl else { return nil }
        return c.profile
    }

    private func writeCache(_ user: String, _ profile: TasteProfile) {
        var p = profile
        p.typed = ""
        guard let data = try? JSONEncoder().encode(Cached(username: user.lowercased(), storedAt: now(), profile: p)) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
