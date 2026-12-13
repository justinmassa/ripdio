import SwiftUI
import RIPdioKit

/// Picks the screen for the current route; routes later tasks fill in keep the placeholder.
struct RouteView: View {
    let model: AppModel

    var body: some View {
        switch model.route {
        case .favorites: FavoritesView(model: model)
        case .playlists: PlaylistsView(model: model)
        case .playlist(let id): PlaylistView(model: model, id: id).id(id)
        case .album(let id): AlbumView(model: model, id: id).id(id)
        case .artist(let id): ArtistView(model: model, id: id).id(id)
        case .search(let q) where !q.isEmpty: SearchResultsView(model: model, query: q)
        case .home: HomeView(model: model)
        case .trending: TrendingView(model: model)
        case .newReleases: NewReleasesView(model: model)
        case .recommendations: RecommendationsView(model: model)
        case .browse: BrowseView(model: model)
        case .stations: StationsView(model: model)
        case .raidio: RAIdioView(model: model)
        case .tag(let t): TagView(model: model, tag: t).id(t)
        case .label(let l): LabelView(model: model, label: l).id(l.id)
        case .settings: SettingsView(model: model)
        case .howItWorks: HowItWorksView(model: model)
        default: RoutePlaceholder(model: model)
        }
    }
}
