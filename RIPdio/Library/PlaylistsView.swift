import SwiftUI
import RIPdioKit

/// The Playlists screen: every playlist as a tile; art is Spotify's image or a 2x2 mosaic.
struct PlaylistsView: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageTitle(text: "Playlists")
                PlaylistGrid(model: model, playlists: model.library.playlists)
            }
            .pagePadding()
            .padding(.bottom, 40)
        }
        .task { await model.refreshLibraryIfStale() }
    }
}

struct PlaylistGrid: View {
    let model: AppModel
    let playlists: [Playlist]

    var body: some View {
        if playlists.isEmpty {
            PageNote(text: model.library.isLoading ? "Loading\u{2026}" : "No playlists yet.")
        } else {
            TileGrid {
                ForEach(playlists, id: \.id) { p in
                    AlbumTile(model: model, target: .playlist(p), title: p.name,
                              subtitle: model.isEditable(p) ? Durations.songs(p.trackCount) : "by \(p.ownerName)",
                              dragCount: Durations.songs(p.trackCount), artURL: QueueItemArt.url(p.images)) {
                        PlaylistArt(playlist: p, catalog: model.catalog, disk: model.libraryDisk)
                    }
                }
            }
        }
    }
}

/// "Favorites", "Playlists": the 22pt light page title.
struct PageTitle: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 22, weight: .light))
            .foregroundStyle(Color.rdio(.textPrimary))
            .padding(.top, 22)
            .padding(.bottom, 18)
    }
}
