#if DEBUG
import Foundation
import RIPdioKit

/// Fake discovery data for `-RIPdioPreview` screenshots: every album is a "Preview album N" with
/// generated solid-color art from `PreviewCatalog`, every tag a "Preview genre N".
///
/// Launch arguments: `-RIPdioPreviewNoLastFM` (no Last.fm key: Last.fm sections show their
/// needs-key state), `-RIPdioPreviewTrendingScope you|everyone`, `-RIPdioPreviewScrollBottom`
/// (scrolls a discovery page to its end after a second).
actor PreviewDiscovery: DiscoverySource {
    static let noLastFM = CommandLine.arguments.contains("-RIPdioPreviewNoLastFM")
    static let scrollToBottom = CommandLine.arguments.contains("-RIPdioPreviewScrollBottom")

    @MainActor static func model(directory: URL) -> DiscoveryModel {
        let model = DiscoveryModel(source: PreviewDiscovery(),
                                   cache: DiscoveryCache(directory: directory.appendingPathComponent("discovery")),
                                   lastFMKeyExists: { !noLastFM })
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "-RIPdioPreviewTrendingScope"), i + 1 < args.count,
           let scope = TrendingScope(rawValue: args[i + 1]) {
            model.trendingScope = scope
        }
        return model
    }

    private static func albums(_ range: Range<Int>) -> [Album] { range.map { PreviewCatalog.album($0) } }

    private func needsKey() throws {
        if Self.noLastFM { throw DiscoveryError.lastfmMissing }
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
        switch scope {
        case .you: return Self.albums(14..<22)
        case .everyone:
            try needsKey()
            return Self.albums(22..<30)
        }
    }

    func newReleaseSections() async throws -> NewReleaseSections {
        NewReleaseSections(fromYourArtists: Self.albums(30..<34), outThisWeek: Self.albums(34..<38),
                           popular: Self.albums(38..<42))
    }

    func recommendations() async throws -> [Album] {
        try needsKey()
        return Self.albums(42..<54)
    }

    func browseTags() async throws -> [String] {
        try needsKey()
        return (1...16).map { "Preview genre \($0)" }
    }

    func albums(forTag tag: String) async throws -> [Album] {
        try needsKey()
        return Self.albums(54..<62)
    }
}
#endif
