import SwiftUI
import RIPdioKit

/// New Releases (spec 5.4): "New from your artists" (Spotify, last 28 days), "Out this week"
/// (Spotify's `tag:new` search, ranked by how much each artist is played on ListenBrainz) and
/// "Popular new albums" (Apple's most-played chart, last 90 days). Empty sections are hidden.
struct NewReleasesView: View {
    let model: AppModel
    private var discovery: DiscoveryModel { model.discovery }

    var body: some View {
        let sections = discovery.newReleases
        DiscoveryPage(model: model, title: "New Releases") {
            if sections.isEmpty {
                DiscoveryStatusNote(model: model, state: discovery.state(DiscoveryCache.Key.newReleases),
                                    empty: "No new releases found this week.")
            }
            section("New from your artists", sections.fromYourArtists, first: true)
            section("Out this week", sections.outThisWeek, first: sections.fromYourArtists.isEmpty)
            section("Popular new albums", sections.popular,
                    first: sections.fromYourArtists.isEmpty && sections.outThisWeek.isEmpty)
        }
        .task { await discovery.loadNewReleases(prepare: { [model] in await model.awaitLibrary() }) }
    }

    @ViewBuilder private func section(_ title: String, _ albums: [Album], first: Bool) -> some View {
        if !albums.isEmpty {
            DiscoveryHeading(title: title, top: first ? 8 : 28)
            AlbumGrid(model: model, albums: albums)
        }
    }
}
