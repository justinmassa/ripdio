import SwiftUI
import RIPdioKit

/// The scrolling page every discovery screen sits in: the 22pt title, then the body. Without a
/// Spotify Client ID it shows the shell's "Set up Spotify" note instead.
struct DiscoveryPage<Content: View>: View {
    let model: AppModel
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        if !model.isSpotifyConfigured {
            RoutePlaceholder(model: model)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        PageTitle(text: title)
                        content()
                        Color.clear.frame(height: 1).id(Self.bottom)
                    }
                    .pagePadding()
                    .padding(.bottom, 40)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .task {
                    #if DEBUG
                    // `-RIPdioPreviewScrollBottom`: show the end of a long page for screenshots.
                    guard PreviewDiscovery.scrollToBottom else { return }
                    try? await Task.sleep(for: .seconds(1))
                    proxy.scrollTo(Self.bottom, anchor: .bottom)
                    #endif
                }
            }
        }
    }

    private static var bottom: String { "discovery-bottom" }
}

/// A section heading in the album-page style (20pt light), with an optional "See all" link.
struct DiscoveryHeading: View {
    let title: String
    /// 8 for a page's first section, which sits right under the page title.
    var top: CGFloat = 28
    var seeAll: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(Color.rdio(.textPrimary))
            Spacer(minLength: 12)
            if let seeAll {
                Button("See all", action: seeAll)
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.rdio(.accent))
            }
        }
        .padding(.top, top)
        .padding(.bottom, 16)
    }
}

/// One row of tiles: as many as fit across, the rest left for "See all".
struct TileRow<Item, Tile: View>: View {
    let items: [Item]
    @ViewBuilder let tile: (Item) -> Tile
    @State private var width: CGFloat = 0

    private var fits: Int {
        let t = RdioTheme.Metric.gridTile, g = RdioTheme.Metric.gridGutter
        return max(1, Int((width + g) / (t + g)))
    }

    var body: some View {
        HStack(alignment: .top, spacing: RdioTheme.Metric.gridGutter) {
            ForEach(Array(items.prefix(fits).enumerated()), id: \.offset) { tile($0.element) }
        }
        // `minWidth: 0`: the row is as wide as the page offers, never as wide as its tiles. Without
        // it the frame grew to fit the tiles, so a count picked at a wider size (a first layout
        // at the 1140pt default size, before the window takes its restored 940pt frame) measured
        // itself, kept four tiles in room for three, and pushed the whole window 97pt left.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(GeometryReader { p in
            Color.clear
                .onAppear { width = p.size.width }
                .onChange(of: p.size.width) { _, w in width = w }
        })
    }
}

/// A grid of albums in the standard tile metrics. `help` gives a tile hover text (the AI's
/// reason on Recommendations).
struct AlbumGrid: View {
    let model: AppModel
    let albums: [Album]
    var help: ((Album) -> String?)?

    var body: some View {
        TileGrid {
            ForEach(albums, id: \.id) { album in
                if let text = help?(album) {
                    AlbumTile.album(album, model: model).help(text)
                } else {
                    AlbumTile.album(album, model: model)
                }
            }
        }
    }
}

/// "More" under a list that is looked up on Spotify a page at a time. Shows "Loading…" while a
/// page is being found; hidden when nothing more is waiting.
struct MoreButton: View {
    var title = "More"
    let loading: Bool
    let action: () -> Void

    var body: some View {
        Group {
            if loading {
                PageNote(text: "Loading\u{2026}")
            } else {
                RdioButton(title: title, action: action)
                    .padding(.vertical, 24)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Shown in place of a section's tiles while it has none: loading, empty, failed (the error strip
/// has the retry), or waiting on setup. Every state is handled here so no screen can be left on
/// "Loading…".
struct DiscoveryStatusNote: View {
    let model: AppModel
    let state: LoadState
    var empty = "Nothing here yet."

    var body: some View {
        switch state {
        case .needsListenBrainz(let reason): NeedsListenBrainzState(model: model, reason: reason)
        case .needsAIConsent: PageNote(text: "Open Recommendations to choose whether your AI picks albums for you.")
        case .failed: PageNote(text: "Couldn't load this. Try again from the bar above.")
        case .loaded: PageNote(text: empty)
        case .idle, .loading: PageNote(text: "Loading\u{2026}")
        }
    }
}

/// A "Keep listening" item: an album, or one of the user's playlists (with its mosaic art).
struct RecentTile: View {
    let model: AppModel
    let item: QueueItem

    /// Only albums and playlists still in the library can be shown.
    static func shows(_ item: QueueItem, model: AppModel) -> Bool {
        switch item.kind {
        case .album: true
        case .playlist(let id): model.library.playlists.contains { $0.id == id }
        case .track, .station: false
        }
    }

    var body: some View {
        switch item.kind {
        case .album(let id):
            let images = item.artURL.map { [SpotifyImage(url: $0.absoluteString)] } ?? []
            let album = Album(id: id, name: item.title, uri: "spotify:album:\(id)", artists: [], images: images)
            AlbumTile(model: model, target: .album(album), title: item.title, subtitle: item.subtitle,
                      artURL: item.artURL) { ArtImage(url: item.artURL) }
        case .playlist(let id):
            if let p = model.library.playlists.first(where: { $0.id == id }) {
                AlbumTile(model: model, target: .playlist(p), title: p.name, subtitle: item.subtitle,
                          dragCount: Durations.songs(p.trackCount), artURL: QueueItemArt.url(p.images)) {
                    PlaylistArt(playlist: p, catalog: model.catalog, disk: model.libraryDisk)
                }
            }
        case .track, .station:
            EmptyView()
        }
    }
}

extension Route {
    /// The screens whose loads report into `DiscoveryModel.error`.
    var isDiscovery: Bool {
        switch self {
        case .home, .trending, .newReleases, .recommendations, .browse, .tag, .label: true
        default: false
        }
    }
}
