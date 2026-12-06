import SwiftUI
import RIPdioKit

/// Trending (spec 5.3): "You" (your heavy rotation over about four weeks) or "Everyone"
/// (Last.fm's charts). Rdio's 2014 labels were "People You Follow" / "Everyone"; RIPdio has no
/// social graph, so the first is "You".
struct TrendingView: View {
    let model: AppModel
    private var discovery: DiscoveryModel { model.discovery }

    var body: some View {
        let scope = discovery.trendingScope
        DiscoveryPage(model: model, title: "Trending") {
            Segmented(options: [("You", nil), ("Everyone", nil)], selected: scope == .you ? 0 : 1) {
                discovery.trendingScope = $0 == 0 ? .you : .everyone
            }
            .accessibilityLabel("Whose trending albums")
            .padding(.bottom, 26)
            let albums = discovery.trending[scope] ?? []
            if albums.isEmpty {
                DiscoveryStatusNote(model: model, state: discovery.state(DiscoveryModel.trendingKey(scope)),
                                    empty: scope == .you
                                        ? "Play some music and your heavy rotation shows up here."
                                        : "Nothing is charting right now.")
            } else {
                AlbumGrid(model: model, albums: albums)
            }
        }
        .task(id: scope) {
            discovery.refreshKeyPresence()
            await discovery.loadTrending(discovery.trendingScope)
        }
    }
}
