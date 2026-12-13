import SwiftUI
import RIPdioKit

/// An album page (spec 5.9): header, buttons, then 68pt track rows.
struct AlbumView: View {
    let model: AppModel
    let id: String
    @State private var album: Album?
    @State private var tracks: [Track] = []
    @State private var complete = false
    @State private var failed = false
    /// The album's record labels (MusicBrainz), linked at the end of the detail line. Empty until
    /// found, and when none is known: the line then reads as before, with no note.
    @State private var labels: [RecordLabel] = []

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
                             showArt: false, showAlbum: false, context: .album(album))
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
        // Its own task: the songs never wait on MusicBrainz.
        .task(id: album.id) { labels = await model.albumLabels?.labels(for: album) ?? [] }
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
            detailLinks: labels.map { l in DetailLink(id: l.id, title: l.name) { model.navigate(.label(l)) } },
            uri: a.uri,
            stats: complete ? "\(Durations.songs(tracks.count)) (\(Durations.long(total)))"
                            : Durations.songs(a.totalTracks),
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

    /// The header first, then each page of songs as Spotify returns it.
    private func load() async {
        failed = false
        complete = false
        do {
            let al = try await model.catalog.album(id: id)
            album = al
            await model.library.checkSaved([al.uri])
            var fresh: [Track] = []
            while true {
                let page = try await model.catalog.albumTracks(id: id, offset: fresh.count)
                fresh += page.items
                tracks = fresh
                await model.library.checkSaved(page.items.map(\.uri))
                if page.next == nil || page.items.isEmpty { break }
            }
            complete = true
        } catch where Task.isCancelled || error is CancellationError
                        || (error as? URLError)?.code == .cancelled {
            // Navigated away or the page restarted its load: not a failure.
            return
        } catch {
            if album == nil { failed = true }
            else { model.actionError = UserFacingError(message: "Couldn't load all of this album's songs.") }
        }
    }
}
