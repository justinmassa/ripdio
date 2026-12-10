import SwiftUI
import RIPdioKit

/// Home (spec 5.2): "Keep listening", "New from your artists", then a row each from Trending and
/// Recommendations. Rows that come back empty are left out. Home never asks an AI or looks
/// anything up for Recommendations: it shows the last batch, or a link to the page.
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
            } else if let note = discovery.newReleases.fromYourArtistsWait?.note() {
                // Waiting (the limit, the library): said, not silently missing (second review M2).
                DiscoveryHeading(title: "New from your artists", top: recent.isEmpty ? 8 : 28) {
                    model.navigate(.newReleases)
                }
                PageNote(text: note)
            }
            trendingRow
            recommendationsRow
        }
        .task { await load() }
        // The row follows the Trending toggle.
        .task(id: discovery.trendingScope) { await discovery.loadTrending(discovery.trendingScope) }
    }

    @ViewBuilder private var trendingRow: some View {
        let scope = discovery.trendingScope
        let albums = discovery.trendingAlbums(scope)
        DiscoveryHeading(title: "Trending") { model.navigate(.trending) }
        if albums.isEmpty {
            DiscoveryStatusNote(model: model, state: discovery.state(DiscoveryModel.trendingKey(scope)),
                                empty: scope == .you ? "Play some music and your heavy rotation shows up here."
                                                     : "Nothing is charting right now.")
        } else {
            TileRow(items: albums) { AlbumTile.album($0, model: model) }
        }
    }

    @ViewBuilder private var recommendationsRow: some View {
        let albums = discovery.recommendations?.list.albums ?? []
        DiscoveryHeading(title: "Recommendations",
                         seeAll: albums.isEmpty ? nil : { model.navigate(.recommendations) })
        if albums.isEmpty {
            Button("See recommendations") { model.navigate(.recommendations) }
                .buttonStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.accent))
                .padding(.vertical, 24)
        } else {
            TileRow(items: albums) { album in
                let tile = AlbumTile.album(album, model: model)
                if let reason = discovery.recommendations?.reason(for: album) { tile.help(reason) } else { tile }
            }
        }
    }

    /// Each section paints from its cache at once; only the network fetches that need the
    /// library wait for it.
    private func load() async {
        let library: @MainActor @Sendable () async -> Void = { [model] in await model.awaitLibrary() }
        async let a: Void = discovery.loadKeepListening(prepare: library)
        async let b: Void = discovery.loadNewReleases(prepare: library)
        async let d: Void = discovery.loadRecommendations(generate: false)
        _ = await (a, b, d)
    }
}
