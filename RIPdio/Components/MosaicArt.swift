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

/// A playlist's own image when it has one, else the mosaic: the covers kept on disk for this
/// version of the playlist, or the first page of rows, fetched only when the tile is on screen.
/// The covers are held with the playlist's ID and version (`HeldArt`, F88): a tile reused at
/// the same position for another playlist never shows, or keeps, the old playlist's mosaic.
struct PlaylistArt: View {
    let playlist: Playlist
    let catalog: any CatalogAPI
    var disk: LibraryDiskStore?
    @State private var held = HeldArt<String, [URL]>()

    private var key: String { "\(playlist.id)|\(playlist.snapshotID)" }

    var body: some View {
        if let url = playlist.images.first.flatMap({ URL(string: $0.url) }) {
            ArtImage(url: url)
        } else {
            MosaicArt(covers: held.art(for: key) ?? [])
                .task(id: key) {
                    let key = key, id = playlist.id, version = playlist.snapshotID
                    guard held.art(for: key) == nil else { return }
                    if let kept = disk?.mosaicCovers(id: id, snapshotID: version) {
                        held.store(kept, for: key)
                        return
                    }
                    guard let page = try? await catalog.playlistItems(id: id, offset: 0) else { return }
                    let covers = MosaicArt.covers(of: page.items)
                    // Kept on disk even if the tile moved on: the request is spent either way.
                    disk?.storeMosaicCovers(covers, id: id, snapshotID: version)
                    guard !Task.isCancelled else { return }
                    held.store(covers, for: key)
                }
        }
    }
}
