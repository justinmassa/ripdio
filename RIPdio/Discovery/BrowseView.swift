import SwiftUI
import RIPdioKit

/// Browse (spec 5.6): genre tiles (a fixed list of MusicBrainz genres; no request, no account).
/// Each opens that genre's best-known albums on Spotify (`TagView`).
struct BrowseView: View {
    let model: AppModel
    private var discovery: DiscoveryModel { model.discovery }

    var body: some View {
        DiscoveryPage(model: model, title: "Browse") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: RdioTheme.Metric.gridTile, maximum: RdioTheme.Metric.gridTile),
                                         spacing: RdioTheme.Metric.gridGutter, alignment: .topLeading)],
                      alignment: .leading, spacing: 16) {
                ForEach(discovery.genres, id: \.self) { genre in
                    TagTile(name: genre) { model.navigate(.tag(genre)) }
                }
            }
        }
    }
}

/// A genre: the name on a bordered tile. No art, so no color of its own.
private struct TagTile: View {
    let name: String
    let open: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: open) {
            Text(name.prefix(1).uppercased() + name.dropFirst())
                .font(.system(size: 15))
                .foregroundStyle(hover ? Color.rdio(.accent) : Color.rdio(.textPrimary))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(width: RdioTheme.Metric.gridTile, height: 56, alignment: .leading)
                .overlay(Rectangle().strokeBorder(Color.rdio(.hairline), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// A genre page: the genre's best-known albums (MusicBrainz, ranked by ListenBrainz plays), looked
/// up on Spotify 20 at a time with "More".
struct TagView: View {
    let model: AppModel
    let tag: String
    private var discovery: DiscoveryModel { model.discovery }

    var body: some View {
        let albums = discovery.genreAlbums(tag)
        let key = DiscoveryModel.genreKey(tag)
        DiscoveryPage(model: model, title: tag.prefix(1).uppercased() + tag.dropFirst()) {
            if albums.isEmpty {
                DiscoveryStatusNote(model: model, state: discovery.state(key),
                                    empty: "No albums found for this genre.")
            } else {
                AlbumGrid(model: model, albums: albums)
                if discovery.canLoadMore(key) {
                    MoreButton(loading: discovery.loadingMore.contains(key)) {
                        Task { await discovery.loadMore(key) }
                    }
                }
            }
        }
        .task(id: tag) { await discovery.loadGenre(tag) }
    }
}
