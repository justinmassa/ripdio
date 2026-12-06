import SwiftUI
import RIPdioKit

/// Playlist art with no custom image: a 2x2 of the first four distinct album covers (spec 5.8).
/// With fewer than four albums the first cover fills the square.
struct MosaicArt: View {
    let covers: [URL]

    init(covers: [URL]) {
        var seen = Set<URL>()
        self.covers = covers.filter { seen.insert($0).inserted }
    }

    var body: some View {
        if covers.count >= 4 {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow { ArtImage(url: covers[0]); ArtImage(url: covers[1]) }
                GridRow { ArtImage(url: covers[2]); ArtImage(url: covers[3]) }
            }
        } else {
            ArtImage(url: covers.first)
        }
    }

    /// Album covers of a playlist's rows, in order.
    static func covers(of items: [PlaylistItem]) -> [URL] {
        items.compactMap { $0.track?.album?.images.first.flatMap { URL(string: $0.url) } }
    }
}

/// A playlist's own image when it has one, else the mosaic, loading the first page of rows only
/// when the tile is on screen.
struct PlaylistArt: View {
    let playlist: Playlist
    let catalog: any CatalogAPI
    @State private var covers: [URL] = []

    var body: some View {
        if let url = playlist.images.first.flatMap({ URL(string: $0.url) }) {
            ArtImage(url: url)
        } else {
            MosaicArt(covers: covers)
                .task(id: playlist.id) {
                    guard covers.isEmpty,
                          let page = try? await catalog.playlistItems(id: playlist.id, offset: 0) else { return }
                    covers = MosaicArt.covers(of: page.items)
                }
        }
    }
}
