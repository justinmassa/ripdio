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
                    NameTile(name: genre.prefix(1).uppercased() + genre.dropFirst()) { model.navigate(.tag(genre)) }
                }
            }
        }
    }
}

/// A genre or a record label: the name on a bordered tile, shown as given. No art, so no color
/// of its own.
struct NameTile: View {
    let name: String
    let open: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: open) {
            Text(name)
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

/// A record label's page (MusicBrainz): what kind of label it is, where and when, its station,
/// then its albums, newest first, looked up on Spotify 20 at a time with "More", walking back
/// through the years until the catalog runs out.
struct LabelView: View {
    let model: AppModel
    let label: RecordLabel
    /// The label as MusicBrainz describes it, looked up when the route's copy has no kind or place
    /// (a link from an album page carries only the name).
    @State private var details: RecordLabel?
    private var discovery: DiscoveryModel { model.discovery }

    var body: some View {
        let albums = discovery.labelAlbums(label.id)
        let key = DiscoveryModel.labelKey(label.id)
        let line = (details ?? label).detailLine
        DiscoveryPage(model: model, title: label.name) {
            if !line.isEmpty {
                Text(line)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.rdio(.textSecondary))
                    .padding(.top, -10)
                    .padding(.bottom, 16)
            }
            RdioButton(title: "Play station", symbol: "dot.radiowaves.left.and.right",
                       enabled: !model.isBuildingStation) {
                model.startStation(.label(id: label.id, name: label.name))
            }
            .padding(.bottom, 24)
            if !albums.isEmpty {
                AlbumGrid(model: model, albums: albums)
            }
            // Shown even with no albums yet: the first 20 can all be missing on Spotify while older
            // years are still to come.
            if discovery.canLoadMore(key) {
                MoreButton(loading: discovery.loadingMore.contains(key)) {
                    Task { await discovery.loadMore(key) }
                }
            } else if albums.isEmpty {
                DiscoveryStatusNote(model: model, state: discovery.state(key),
                                    empty: "No albums found for this label.")
            }
        }
        .task(id: label.id) {
            await discovery.loadLabel(label)
            // After the albums, not alongside: a fresh fetch has just looked the label up, so the
            // answer is in the lookup's memory and the same request isn't sent twice.
            guard label.type == nil, label.area == nil, details == nil, let source = model.labelSource else { return }
            details = try? await source.label(id: label.id)
        }
    }
}
