import SwiftUI
import RIPdioKit

/// Browse (spec 5.6): genre and mood tiles from Last.fm's top tags. Each opens that tag's top
/// albums on Spotify (`TagView`). Needs a Last.fm key.
struct BrowseView: View {
    let model: AppModel
    private var discovery: DiscoveryModel { model.discovery }

    var body: some View {
        DiscoveryPage(model: model, title: "Browse") {
            switch discovery.state("tags") {
            case .needsLastFM(let invalid) where discovery.tags.isEmpty:
                NeedsLastFMState(model: model, invalidKey: invalid)
            case let state where discovery.tags.isEmpty:
                DiscoveryStatusNote(state: state)
            default:
                LazyVGrid(columns: [GridItem(.adaptive(minimum: RdioTheme.Metric.gridTile, maximum: RdioTheme.Metric.gridTile),
                                             spacing: RdioTheme.Metric.gridGutter, alignment: .topLeading)],
                          alignment: .leading, spacing: 16) {
                    ForEach(discovery.tags, id: \.self) { tag in
                        TagTile(name: tag) { model.navigate(.tag(tag)) }
                    }
                }
            }
        }
        .task { await discovery.loadTags() }
    }
}

/// A genre or mood: the name on a bordered tile. No art, so no color of its own.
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

/// One tag's top albums, resolved to Spotify.
struct TagView: View {
    let model: AppModel
    let tag: String
    private var discovery: DiscoveryModel { model.discovery }

    var body: some View {
        let albums = discovery.tagAlbums[tag] ?? []
        DiscoveryPage(model: model, title: tag.prefix(1).uppercased() + tag.dropFirst()) {
            switch discovery.state(DiscoveryModel.tagKey(tag)) {
            case .needsLastFM(let invalid) where albums.isEmpty:
                NeedsLastFMState(model: model, invalidKey: invalid)
            case let state where albums.isEmpty:
                DiscoveryStatusNote(state: state, empty: "No albums found for this tag.")
            default:
                AlbumGrid(model: model, albums: albums)
            }
        }
        .task(id: tag) { await discovery.loadAlbums(forTag: tag) }
    }
}
