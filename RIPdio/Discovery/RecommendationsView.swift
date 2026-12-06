import SwiftUI
import RIPdioKit

/// Recommendations (spec 5.5): albums by Last.fm artists similar to your Spotify top artists,
/// minus what you already saved or follow. Needs a Last.fm key.
struct RecommendationsView: View {
    let model: AppModel
    private var discovery: DiscoveryModel { model.discovery }

    var body: some View {
        let albums = discovery.recommendations
        DiscoveryPage(model: model, title: "Recommendations") {
            if albums.isEmpty {
                DiscoveryStatusNote(model: model, state: discovery.state(DiscoveryCache.Key.recommendations),
                                    empty: "Play some music and recommendations show up here.")
            } else {
                AlbumGrid(model: model, albums: albums)
            }
        }
        .task { await discovery.loadRecommendations(prepare: { [model] in await model.awaitLibrary() }) }
    }
}
