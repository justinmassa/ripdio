import SwiftUI
import RIPdioKit

/// Home (spec 5.2): "Keep listening", "New from your artists", then a row each from Trending and
/// Recommendations. Rows that come back empty are left out.
struct HomeView: View {
    let model: AppModel
    private var discovery: DiscoveryModel { model.discovery }

    var body: some View {
        DiscoveryPage(model: model, title: "Home") {
            let recent = discovery.keepListening.filter { RecentTile.shows($0, model: model) }
            if !recent.isEmpty {
                DiscoveryHeading(title: "Keep listening", top: 8)
                TileRow(items: recent) { RecentTile(model: model, item: $0) }
            }
            if !discovery.newReleases.fromYourArtists.isEmpty {
                DiscoveryHeading(title: "New from your artists", top: recent.isEmpty ? 8 : 28) {
                    model.navigate(.newReleases)
                }
                TileRow(items: discovery.newReleases.fromYourArtists) { AlbumTile.album($0, model: model) }
            }
            trendingRow
            recommendationsRow
        }
        .task {
            // Before reading the scope, so a key added or removed elsewhere picks the right row.
            discovery.refreshKeyPresence()
            await load()
        }
        // The row follows the scope: a key change mid-load, or the Trending toggle.
        .task(id: discovery.trendingScope) { await discovery.loadTrending(discovery.trendingScope) }
    }

    @ViewBuilder private var trendingRow: some View {
        let scope = discovery.trendingScope
        let albums = discovery.trending[scope] ?? []
        DiscoveryHeading(title: "Trending") { model.navigate(.trending) }
        if albums.isEmpty {
            DiscoveryStatusNote(model: model, state: discovery.state(DiscoveryModel.trendingKey(scope)),
                                empty: "Play some music and your heavy rotation shows up here.")
        } else {
            TileRow(items: albums) { AlbumTile.album($0, model: model) }
        }
    }

    @ViewBuilder private var recommendationsRow: some View {
        DiscoveryHeading(title: "Recommendations",
                         seeAll: discovery.recommendations.isEmpty ? nil : { model.navigate(.recommendations) })
        if discovery.recommendations.isEmpty {
            DiscoveryStatusNote(model: model, state: discovery.state(DiscoveryCache.Key.recommendations))
        } else {
            TileRow(items: discovery.recommendations) { AlbumTile.album($0, model: model) }
        }
    }

    /// Each section paints from its cache at once; only the network fetches that need the
    /// library wait for it.
    private func load() async {
        let library: @MainActor @Sendable () async -> Void = { [model] in await model.awaitLibrary() }
        async let a: Void = discovery.loadKeepListening(prepare: library)
        async let b: Void = discovery.loadNewReleases(prepare: library)
        async let d: Void = discovery.loadRecommendations(prepare: library)
        _ = await (a, b, d)
    }
}
