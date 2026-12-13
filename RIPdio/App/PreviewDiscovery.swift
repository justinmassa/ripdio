#if DEBUG
import Foundation
import RIPdioKit

/// Fake discovery data for `-RIPdioPreview` screenshots: every album is a "Preview album N" with
/// generated solid-color art from `PreviewCatalog`. Browse shows the real genre list.
///
/// Launch arguments:
/// - `-RIPdioPreviewNoListenBrainz`: no ListenBrainz username. Only Recommendations changes
///   (Trending Everyone, Browse and stations need no account): with no AI key either, it shows
///   the two ways in.
/// - `-RIPdioPreviewRecommendations ai|taste|listenbrainz|consent|notready|unknown`: which
///   Recommendations state to show. `ai` (the default) is an AI key plus ListenBrainz; `taste` an
///   AI key with typed taste only; `listenbrainz` ListenBrainz without an AI key; `consent` an AI
///   key whose note hasn't been accepted.
/// - `-RIPdioPreviewTrendingScope you|everyone`, `-RIPdioPreviewScrollBottom` (scrolls a discovery
///   page to its end after a second).
actor PreviewDiscovery: DiscoverySource {
    static let noListenBrainz = CommandLine.arguments.contains("-RIPdioPreviewNoListenBrainz")
    static let scrollToBottom = CommandLine.arguments.contains("-RIPdioPreviewScrollBottom")
    static let recommendationsMode: String = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "-RIPdioPreviewRecommendations"), i + 1 < args.count else { return "ai" }
        return args[i + 1]
    }()

    @MainActor static func model(directory: URL, requestGuard: RAIdioRequestGuard) -> DiscoveryModel {
        let consent = PreviewFlag(recommendationsMode != "consent")
        let inputs: @Sendable () -> RecommendationInputs = { recommendationInputs(accepted: consent.value) }
        let feed = RecommendationFeed(
            fileURL: directory.appendingPathComponent("discovery").appendingPathComponent("recommendations-feed.json"),
            taste: PreviewTaste(), agent: { PreviewRecommender() }, cf: PreviewCF(),
            lazy: LazyResolver(resolver: PreviewAlbumResolver(), quotaBlockedUntil: { nil }),
            library: { LibrarySnapshot() }, inputs: inputs, requestGuard: requestGuard)
        let model = DiscoveryModel(source: PreviewDiscovery(), recommendations: feed,
                                   cache: DiscoveryCache(directory: directory.appendingPathComponent("discovery")),
                                   recommendationInputs: inputs,
                                   acceptAIConsent: { consent.value = true })
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "-RIPdioPreviewTrendingScope"), i + 1 < args.count,
           let scope = TrendingScope(rawValue: args[i + 1]) {
            model.trendingScope = scope
        }
        return model
    }

    /// The settings each preview mode stands for. Never reads the real Settings.
    static func recommendationInputs(accepted: Bool) -> RecommendationInputs {
        let mode = recommendationsMode
        let user: String? = noListenBrainz || mode == "taste" ? nil : (mode == "unknown" ? "nobody" : "preview")
        let ai = !(mode == "listenbrainz" || (noListenBrainz && mode == "ai"))
        let taste = mode == "taste" ? "Warm 70s soul, slow trip-hop, nothing too loud" : ""
        return RecommendationInputs(username: user, taste: taste, aiConfigured: ai,
                                    aiIdentity: "preview", disclosureAccepted: accepted)
    }

    private static func albums(_ range: Range<Int>) -> [Album] { range.map { PreviewCatalog.album($0) } }
    fileprivate static func external(_ n: Int) -> ExternalAlbum {
        ExternalAlbum(artist: "Preview artist \(n % 5)", title: "Preview album \(n)", releaseDate: nil, upc: nil)
    }

    func keepListening() async throws -> [QueueItem] {
        let albums = [1, 4, 7, 10, 2].map { PreviewCatalog.album($0) }.map { a in
            QueueItem(kind: .album(id: a.id), title: a.name, subtitle: a.artists.first?.name ?? "",
                      artURL: QueueItemArt.url(a.images), trackURIs: [])
        }
        let playlist = QueueItem(kind: .playlist(id: "preview-1"), title: "Preview playlist 1",
                                 subtitle: "by Preview User", trackURIs: [])
        return Array(albums.prefix(2)) + [playlist] + albums.dropFirst(2)
    }

    func trending(scope: TrendingScope) async throws -> [Album] {
        scope == .you ? Self.albums(14..<22) : try await trendingEveryone().albums
    }

    func trendingEveryone() async throws -> LazyAlbums {
        LazyAlbums(albums: Self.albums(22..<46), pending: (46..<70).map(Self.external))
    }

    func newReleaseSections() async throws -> NewReleaseSections {
        NewReleaseSections(fromYourArtists: Self.albums(30..<34), outThisWeek: Self.albums(34..<38),
                           popular: Self.albums(38..<42))
    }

    nonisolated func browseGenres() -> [String] { BrowseGenres.all }

    func albums(forGenre genre: String) async throws -> LazyAlbums {
        LazyAlbums(albums: Self.albums(54..<74), pending: (74..<100).map(Self.external))
    }

    /// Label pages aren't part of the preview: every label shows "No albums found".
    func albums(forLabel id: String) async throws -> LazyAlbums { LazyAlbums() }

    /// The next 20, as `DiscoveryService.more` does.
    func more(_ list: LazyAlbums) async throws -> LazyAlbums {
        try await Task.sleep(for: .milliseconds(300))
        let next = list.pending.prefix(20)
        return LazyAlbums(albums: list.albums + next.compactMap(PreviewAlbumResolver.album),
                          pending: Array(list.pending.dropFirst(next.count)))
    }
}

/// A flag the preview's consent closure can flip from the main actor and the feed can read.
final class PreviewFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Bool
    init(_ value: Bool) { _value = value }
    var value: Bool {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

/// "Preview album N" back to `PreviewCatalog.album(N)`; anything else is a miss.
private struct PreviewAlbumResolver: AlbumResolving {
    static func album(_ e: ExternalAlbum) -> Album? {
        guard e.title.hasPrefix("Preview album "), let n = Int(e.title.dropFirst("Preview album ".count)) else { return nil }
        return PreviewCatalog.album(n)
    }
    func resolve(_ list: [ExternalAlbum], missTTL: TimeInterval?) async -> [AlbumResolution] {
        list.map { Self.album($0).map(AlbumResolution.found) ?? .miss }
    }
}

private struct PreviewTaste: TasteProviding {
    func profile(username: String?, typed: String) async throws -> TasteProfile {
        switch PreviewDiscovery.recommendationsMode {
        case "notready": throw DiscoveryError.listenBrainzNotReady
        case "unknown": throw DiscoveryError.listenBrainzUnknownUser
        default: return TasteProfile(recent: ["Preview artist 1 – Preview album 1"], typed: typed)
        }
    }
}

/// The "AI": albums 100 onward, each with a short reason.
private actor PreviewRecommender: AlbumRecommending {
    func recommend(profile: TasteProfile, exclude: [RecommendationPick], count: Int) async throws -> [RecommendationPick] {
        try await Task.sleep(for: .milliseconds(500))
        let start = 100 + exclude.count
        return (start..<(start + count)).map {
            RecommendationPick(artist: "Preview artist \($0 % 5)", album: "Preview album \($0)",
                               reason: "Slow-burning grooves like the records you play most")
        }
    }
}

private struct PreviewCF: CFRecommending {
    func albums(user: String, offset: Int, count: Int) async throws -> (picks: [RecommendationPick], total: Int) {
        switch PreviewDiscovery.recommendationsMode {
        case "notready": throw DiscoveryError.listenBrainzNotReady
        case "unknown": throw DiscoveryError.listenBrainzUnknownUser
        default:
            let picks = (200 + offset..<200 + offset + 40).map {
                RecommendationPick(artist: "Preview artist \($0 % 5)", album: "Preview album \($0)", reason: nil)
            }
            return (picks, 200)
        }
    }
}
#endif
