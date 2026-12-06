import SwiftUI
import RIPdioKit

/// Trending (spec 5.3): "Everyone" (what everyone on ListenBrainz played this week, no account
/// needed, 24 at a time with "More") or "You" (your heavy rotation over about four weeks, from
/// Spotify). Rdio's 2014 labels were "People You Follow" / "Everyone"; RIPdio has no social graph,
/// so the first is "You". It opens on Everyone.
struct TrendingView: View {
    let model: AppModel
    private var discovery: DiscoveryModel { model.discovery }

    var body: some View {
        let scope = discovery.trendingScope
        let key = DiscoveryModel.trendingKey(scope)
        DiscoveryPage(model: model, title: "Trending") {
            Segmented(options: [("You", nil), ("Everyone", nil)], selected: scope == .you ? 0 : 1) {
                discovery.trendingScope = $0 == 0 ? .you : .everyone
            }
            .accessibilityLabel("Whose trending albums")
            .padding(.bottom, 26)
            let albums = discovery.trendingAlbums(scope)
            if albums.isEmpty {
                DiscoveryStatusNote(model: model, state: discovery.state(key),
                                    empty: scope == .you
                                        ? "Play some music and your heavy rotation shows up here."
                                        : "Nothing is charting right now.")
            } else {
                AlbumGrid(model: model, albums: albums)
                if discovery.canLoadMore(key) {
                    MoreButton(loading: discovery.loadingMore.contains(key)) {
                        Task { await discovery.loadMore(key) }
                    }
                }
            }
        }
        .task(id: scope) { await discovery.loadTrending(scope) }
    }
}
