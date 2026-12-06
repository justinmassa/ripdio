import SwiftUI
import RIPdioKit

/// Favorites (spec 5.8; Rdio's 2014 tabs): "Albums & Songs", "Artists", "Playlists", with a filter
/// field, grid/list toggle and sort menu (Recently added, Name, Artist).
struct FavoritesView: View {
    let model: AppModel

    enum Tab: String, CaseIterable { case albumsAndSongs = "Albums & Songs", artists = "Artists", playlists = "Playlists" }

    @State private var tab: Tab = .albumsAndSongs
    @State private var filter = ""
    @AppStorage("favoritesGrid") private var grid = true
    @AppStorage("favoritesSort") private var sort: LibrarySort = .dateAdded

    private var library: LibraryStore { model.library }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                PageTitle(text: "Favorites")
                // Rdio's name; everything here is the user's Spotify library, nothing RIPdio-only.
                Text("Your Spotify Liked Songs, saved albums and followed artists.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.rdio(.textSecondary))
                    .padding(.top, -10)
                    .padding(.bottom, 14)
                FavoritesToolbar(tab: $tab, filter: $filter, grid: $grid, sort: $sort)
                    .padding(.bottom, 26)
                switch tab {
                case .albumsAndSongs: albumsAndSongs
                case .artists: artists
                case .playlists:
                    PlaylistGrid(model: model, playlists: library.playlists.filter { matches($0.name) })
                }
            }
            .pagePadding()
            .padding(.bottom, 40)
        }
        .task { await model.refreshLibraryIfStale() }
    }

    @ViewBuilder private var albumsAndSongs: some View {
        let albums = library.filter(filter, sort: sort)
        let songs = library.tracks.filter { matches($0.name + " " + $0.artists.map(\.name).joined(separator: " ")) }
        if albums.isEmpty && songs.isEmpty {
            PageNote(text: library.isLoading ? "Loading\u{2026}"
                     : filter.isEmpty ? "Heart an album or song and it shows up here." : "Nothing matches \u{201C}\(filter)\u{201D}.")
        }
        if grid {
            TileGrid { ForEach(albums, id: \.id) { AlbumTile.album($0, model: model) } }
        } else {
            ForEach(albums, id: \.id) { AlbumListRow(model: model, album: $0) }
        }
        if !songs.isEmpty {
            SectionLabel(text: "Songs")
                .padding(.top, 34)
                .padding(.bottom, 4)
            ForEach(Array(songs.enumerated()), id: \.offset) { i, t in
                TrackRow(model: model, track: t, number: i + 1)
                    .draggable(t.uri) {
                        DragCard(artURL: QueueItemArt.url(t.album?.images ?? []), title: t.name,
                                 subtitle: t.artists.first?.name ?? "", count: nil)
                    }
            }
        }
    }

    @ViewBuilder private var artists: some View {
        let shown = library.artists.filter { matches($0.name) }
        if shown.isEmpty {
            PageNote(text: library.isLoading ? "Loading\u{2026}" : "Follow an artist on Spotify and they show up here.")
        } else {
            TileGrid { ForEach(shown, id: \.id) { AlbumTile.artist($0, model: model) } }
        }
    }

    private func matches(_ text: String) -> Bool {
        let q = filter.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        return text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

/// Tabs on the left; filter field, grid/list toggle and sort on the right (reference: Rdio 2012
/// collection toolbar).
private struct FavoritesToolbar: View {
    @Binding var tab: FavoritesView.Tab
    @Binding var filter: String
    @Binding var grid: Bool
    @Binding var sort: LibrarySort

    var body: some View {
        HStack(spacing: 10) {
            Segmented(options: FavoritesView.Tab.allCases.map { ($0.rawValue, nil) },
                      selected: FavoritesView.Tab.allCases.firstIndex(of: tab) ?? 0) {
                tab = FavoritesView.Tab.allCases[$0]
            }
            Spacer(minLength: 12)
            HStack(spacing: 5) {
                Image(systemName: Icons.search).font(.system(size: 11)).foregroundStyle(ShellColor.controlIcon)
                TextField("Filter", text: $filter)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
            }
            .padding(.horizontal, 9)
            .frame(width: 190, height: 26)
            .background(Capsule().fill(ShellColor.field))
            .overlay(Capsule().strokeBorder(ShellColor.controlBorder, lineWidth: 1))
            if tab == .albumsAndSongs {
                Segmented(options: [("", "square.grid.2x2.fill"), ("", "list.bullet")], selected: grid ? 0 : 1) {
                    grid = $0 == 0
                }
                .accessibilityLabel("Grid or list")
                Menu {
                    ForEach(LibrarySort.allCases, id: \.self) { s in
                        Button(s.title) { sort = s }
                    }
                } label: {
                    RdioButtonLabel(title: sort.title, caret: true)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }
}

/// Rdio's joined bordered buttons; the selected segment is pressed in (grey) with blue text.
struct Segmented: View {
    let options: [(title: String, symbol: String?)]
    let selected: Int
    let pick: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                if i > 0 { ShellColor.controlBorder.frame(width: 1, height: 28) }
                Button { pick(i) } label: {
                    Group {
                        if let s = o.symbol { Image(systemName: s).font(.system(size: 11)) }
                        else { Text(o.title).font(.system(size: 13)) }
                    }
                    .foregroundStyle(i == selected ? Color.rdio(.accent) : Color.rdio(.textPrimary))
                    .padding(.horizontal, o.symbol == nil ? 12 : 10)
                    .frame(height: 28)
                    .background {
                        if i == selected { ShellColor.pressed } else { BorderedFill() }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(ShellColor.controlBorder, lineWidth: 1))
        .fixedSize()
    }
}

/// List mode: one album per 68pt row.
private struct AlbumListRow: View {
    let model: AppModel
    let album: Album
    @State private var hover = false

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                ArtImage(url: QueueItemArt.url(album.images))
                if hover {
                    Button { model.play(.album(album), gesture: PlayGesture.current()) } label: { PlayCircle(size: 26) }
                        .buttonStyle(.plain)
                }
            }
            .frame(width: 50, height: 50)
            VStack(alignment: .leading, spacing: 2) {
                Text(album.name).font(.system(size: 15)).foregroundStyle(Color.rdio(.textPrimary))
                Text(album.artists.map(\.name).joined(separator: ", "))
                    .font(.system(size: 12)).foregroundStyle(Color.rdio(.textSecondary))
            }
            .lineLimit(1)
            Spacer()
            Text(Durations.songs(album.totalTracks))
                .font(.system(size: 13)).foregroundStyle(Color.rdio(.textSecondary))
            HeartButton(saved: model.library.isSaved(album.uri)) { model.toggleFavorite(.album(album)) }
            PlusMenuButton(model: model, target: .album(album))
        }
        .frame(height: RdioTheme.Metric.trackRowHeight)
        .overlay(alignment: .bottom) { Color.rdio(.hairline).frame(height: 1) }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { model.open(.album(album)) }
        .draggable(album.uri) {
            DragCard(artURL: QueueItemArt.url(album.images), title: album.name,
                     subtitle: album.artists.first?.name ?? "", count: Durations.songs(album.totalTracks))
        }
    }
}
