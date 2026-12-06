import SwiftUI
import RIPdioKit

/// An album page (spec 5.9): header, buttons, then 68pt track rows.
struct AlbumView: View {
    let model: AppModel
    let id: String
    @State private var album: Album?
    @State private var tracks: [Track] = []
    @State private var failed = false

    var body: some View {
        Group {
            if let album {
                list(album)
            } else {
                PageNote(text: failed ? "Couldn't load this album." : "Loading\u{2026}")
                    .pagePadding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .task(id: id) { await load() }
    }

    /// Built only once the album has loaded, so the List never starts scrolled past its header.
    private func list(_ album: Album) -> some View {
        List {
            Group {
                header(album)
                ForEach(Array(tracks.enumerated()), id: \.offset) { i, track in
                    TrackRow(model: model, track: track, number: track.trackNumber > 0 ? track.trackNumber : i + 1,
                             showArt: false, showAlbum: false)
                        .draggable(track.uri) {
                            DragCard(artURL: QueueItemArt.url(album.images), title: track.name,
                                     subtitle: track.artists.first?.name ?? "", count: nil)
                        }
                }
            }
            .rdioListRow()
            .pagePadding()
        }
        .rdioList()
    }

    private func header(_ a: Album) -> some View {
        let total = tracks.reduce(0) { $0 + $1.durationMs }
        let year = String(a.releaseDate.prefix(4))
        let kind = a.albumType == "single" ? "Single" : a.albumType == "compilation" ? "Compilation" : "Album"
        return CatalogHeader(
            title: a.name,
            byline: a.artists.map(\.name).joined(separator: ", "),
            onByline: a.artists.first.map { artist in { model.navigate(.artist(id: artist.id)) } },
            detail: [kind, year].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "),
            uri: a.uri,
            stats: tracks.isEmpty ? nil : "\(Durations.songs(tracks.count)) (\(Durations.long(total)))",
            art: { ArtImage(url: QueueItemArt.url(a.images)) },
            buttons: {
                RdioButton(title: "Play", symbol: "play.fill") {
                    model.play(.album(a), gesture: PlayGesture.current())
                }
                RdioButton(title: "Shuffle", symbol: "shuffle") {
                    model.play(.album(a), gesture: .plain, shuffle: true)
                }
                AddToPlaylistButton(model: model, uris: [a.uri])
                HeartButton(saved: model.library.isSaved(a.uri)) { model.toggleFavorite(.album(a)) }
                    .padding(.horizontal, 2)
                PlusMenuButton(model: model, target: .album(a))
            })
    }

    private func load() async {
        failed = false
        do {
            async let a = model.catalog.album(id: id)
            async let t = model.catalog.allAlbumTracks(id: id)
            let (al, tr) = try await (a, t)
            album = al
            tracks = tr
            await model.library.checkSaved([al.uri] + tr.map(\.uri))
        } catch {
            failed = true
        }
    }
}
