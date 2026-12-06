import SwiftUI
import RIPdioKit

/// An artist page (spec 5.9): header with "Play station", then the discography grid grouped
/// Albums / Singles & EPs / Appears on.
struct ArtistView: View {
    let model: AppModel
    let id: String
    @State private var artist: Artist?
    @State private var sections: [(title: String, albums: [Album])] = []
    @State private var failed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let a = artist {
                    CatalogHeader(
                        title: a.name, byline: "Artist",
                        detail: a.genres.prefix(3).joined(separator: ", ").capitalizedFirst,
                        uri: a.uri,
                        art: { ArtImage(url: QueueItemArt.url(a.images)) },
                        buttons: {
                            RdioButton(title: "Play station", symbol: "dot.radiowaves.left.and.right",
                                       enabled: !model.isBuildingStation) {
                                model.startStation(.artist(name: a.name))
                            }
                            PlusMenuButton(model: model, target: .artist(a))
                        })
                } else {
                    PageNote(text: failed ? "Couldn't load this artist." : "Loading\u{2026}")
                }
                ForEach(sections, id: \.title) { section in
                    Text(section.title)
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(Color.rdio(.textPrimary))
                        .padding(.top, 28)
                        .padding(.bottom, 16)
                    TileGrid {
                        ForEach(section.albums, id: \.id) { AlbumTile.album($0, model: model) }
                    }
                }
            }
            .pagePadding()
            .padding(.bottom, 40)
        }
        .task(id: id) { await load() }
    }

    private func load() async {
        failed = false
        sections = []
        do {
            artist = try await model.catalog.artist(id: id)
        } catch {
            failed = true
            return
        }
        let groups: [(String, AlbumGroup)] = [("Albums", .album), ("Singles & EPs", .single), ("Appears on", .appearsOn)]
        for (title, group) in groups {
            guard let albums = try? await model.catalog.allArtistAlbums(id: id, groups: [group]),
                  !albums.isEmpty else { continue }
            sections.append((title, albums))
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
