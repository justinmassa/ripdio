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
        .task { await load() }
    }

    @ViewBuilder private var trendingRow: some View {
        let scope = discovery.trendingScope
        let albums = discovery.trending[scope] ?? []
        DiscoveryHeading(title: "Trending") { model.navigate(.trending) }
        if albums.isEmpty {
            DiscoveryStatusNote(state: discovery.state(DiscoveryModel.trendingKey(scope)),
                                empty: "Play some music and your heavy rotation shows up here.")
        } else {
            TileRow(items: albums) { AlbumTile.album($0, model: model) }
        }
    }

    @ViewBuilder private var recommendationsRow: some View {
        DiscoveryHeading(title: "Recommendations",
                         seeAll: discovery.recommendations.isEmpty ? nil : { model.navigate(.recommendations) })
        switch discovery.state("recommendations") {
        case .needsLastFM(let invalid) where discovery.recommendations.isEmpty:
            NeedsLastFMState(model: model, invalidKey: invalid)
        case let state where discovery.recommendations.isEmpty:
            DiscoveryStatusNote(state: state)
        default:
            TileRow(items: discovery.recommendations) { AlbumTile.album($0, model: model) }
        }
    }

    private func load() async {
        await model.awaitLibrary()
        async let a: Void = discovery.loadKeepListening()
        async let b: Void = discovery.loadNewReleases()
        async let c: Void = discovery.loadTrending(discovery.trendingScope)
        async let d: Void = discovery.loadRecommendations()
        _ = await (a, b, c, d)
    }
}
