import Foundation

/// An album named by an outside source (ListenBrainz, Apple), not yet found on Spotify.
public struct ExternalAlbum: Codable, Sendable, Hashable {
    public let artist: String
    public let title: String
    public let releaseDate: Date?
    public let upc: String?

    public init(artist: String, title: String, releaseDate: Date?, upc: String?) {
        self.artist = artist; self.title = title; self.releaseDate = releaseDate; self.upc = upc
    }
}

/// Apple's public marketing-tools RSS feed. Apple has no working `new-releases` feed
/// (404, verified 2026-12-05; see docs/spike-results.md), so "new" is the `most-played`
/// albums chart narrowed to albums released within `maxAgeDays`, newest first.
public actor AppleNewReleases {
    public static let host = "rss.marketingtools.apple.com"

    private let session: URLSession
    private let now: @Sendable () -> Date
    private let maxAgeDays: Int

    public init(session: URLSession = .shared, maxAgeDays: Int = 90,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.session = session; self.maxAgeDays = maxAgeDays; self.now = now
    }

    public func albums(country: String, limit: Int = 100) async throws -> [ExternalAlbum] {
        guard let url = URL(string: "https://\(Self.host)/api/v2/\(country.lowercased())/music/most-played/\(limit)/albums.json")
        else { throw DiscoveryError.network }
        let data: Data
        do {
            let (d, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw DiscoveryError.network
            }
            data = d
        } catch {
            if isCancellation(error) { throw CancellationError() }
            throw DiscoveryError.network
        }

        struct Feed: Decodable {
            struct Result: Decodable { let artistName: String; let name: String; let releaseDate: String? }
            struct Inner: Decodable { let results: [Result] }
            let feed: Inner
        }
        guard let feed = try? JSONDecoder().decode(Feed.self, from: data) else { throw DiscoveryError.network }

        let cutoff = now().addingTimeInterval(-Double(maxAgeDays) * 86_400)
        let parsed: [ExternalAlbum] = feed.feed.results.compactMap { r in
            guard let s = r.releaseDate, let date = Self.parse(s), date >= cutoff else { return nil }
            return ExternalAlbum(artist: r.artistName, title: r.name, releaseDate: date, upc: nil)
        }
        // Stable: albums sharing a release date keep Apple's chart order.
        return parsed.enumerated()
            .sorted { ($0.element.releaseDate!, $1.offset) > ($1.element.releaseDate!, $0.offset) }
            .map(\.element)
    }

    private static func parse(_ s: String) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }
}
