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
            switch discovery.state("recommendations") {
            case .needsLastFM(let invalid) where albums.isEmpty:
                NeedsLastFMState(model: model, invalidKey: invalid)
            case let state where albums.isEmpty:
                DiscoveryStatusNote(state: state, empty: "Play some music and recommendations show up here.")
            default:
                AlbumGrid(model: model, albums: albums)
            }
        }
        .task {
            await model.awaitLibrary()
            await discovery.loadRecommendations()
        }
    }
}
