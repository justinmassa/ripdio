import SwiftUI
import RIPdioKit

/// A playlist page (spec 5.8/5.9, reference #20). Owned and collaborative playlists reorder by
/// dragging rows; a followed playlist Spotify won't let RIPdio read is shown greyed with
/// "Open in Spotify".
struct PlaylistView: View {
    let model: AppModel
    let id: String
    /// Every row Spotify returned, nil-track rows included, so positions match Spotify's.
    @State private var items: [PlaylistItem] = []
    @State private var state: LoadState = .loading
    @State private var snapshot: String?

    private enum LoadState { case loading, loaded, forbidden, failed }

    private var playlist: Playlist? { model.library.playlists.first { $0.id == id } }
    private var editable: Bool { playlist.map(model.isEditable) ?? false }
    /// Rows with a song, each with its position in `items`.
    private var rows: [(index: Int, track: Track)] {
        items.enumerated().compactMap { i, item in item.track.map { (i, $0) } }
    }

    var body: some View {
        Group {
            // The List is built once the header can be drawn; growing a first row after the
            // List appears leaves it scrolled past the header.
            if playlist != nil {
                List {
                    Group {
                        header
                        note
                        trackRows
                    }
                    .rdioListRow()
                    .pagePadding()
                }
                .rdioList()
            } else {
                PageNote(text: model.library.isLoading ? "Loading\u{2026}" : "Couldn't find this playlist.")
                    .pagePadding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .task(id: "\(id)#\(model.playlistEdits)") { await load() }
    }

    @ViewBuilder private var note: some View {
        switch state {
        case .loading: PageNote(text: "Loading\u{2026}")
        case .failed: PageNote(text: "Couldn't load this playlist.")
        case .forbidden: forbiddenNote
        case .loaded:
            if rows.isEmpty { PageNote(text: "No songs yet. Drag albums or songs onto this playlist in the sidebar.") }
        }
    }

    private var trackRows: some View {
        let tracks: [Track] = rows.map(\.track)
        let onMove: ((IndexSet, Int) -> Void)? = editable ? { move(from: $0, to: $1) } : nil
        return ForEach(tracks.indices, id: \.self) { n in
            TrackRow(model: model, track: tracks[n], number: n + 1)
        }
        .onMove(perform: onMove)
    }

    @ViewBuilder private var header: some View {
        if let p = playlist {
            let total = rows.reduce(0) { $0 + $1.track.durationMs }
            CatalogHeader(
                title: p.name,
                byline: "by \(p.ownerName)",
                detail: p.collaborative ? "Collaborative playlist" : nil,
                uri: p.uri,
                stats: state == .loaded ? "\(Durations.songs(rows.count)) (\(Durations.long(total)))" : nil,
                dimmed: state == .forbidden,
                art: {
                    if let url = QueueItemArt.url(p.images) { ArtImage(url: url) }
                    else { MosaicArt(covers: MosaicArt.covers(of: items)) }
                },
                buttons: {
                    RdioButton(title: "Play", symbol: "play.fill", enabled: state == .loaded) {
                        model.play(.playlist(p), gesture: PlayGesture.current())
                    }
                    RdioButton(title: "Shuffle", symbol: "shuffle", enabled: state == .loaded) {
                        model.play(.playlist(p), gesture: .plain, shuffle: true)
                    }
                    if state == .loaded { PlusMenuButton(model: model, target: .playlist(p)) }
                })
        } else {
            PageNote(text: "Loading\u{2026}")
        }
    }

    private var forbiddenNote: some View {
        HStack(spacing: 14) {
            Text("Spotify doesn\u{2019}t let other apps open this playlist.")
                .font(.system(size: 13))
                .foregroundStyle(Color(RdioTheme.Color.textSecondary))
            RdioButton(title: "Open in Spotify") { model.openInSpotify("spotify:playlist:\(id)") }
        }
        .padding(.vertical, 24)
    }

    private func load() async {
        do {
            items = try await model.catalog.allPlaylistItems(id: id)
            // The library's snapshot goes stale after songs are added; reorder without one
            // until a reorder hands back a fresh snapshot.
            snapshot = nil
            state = .loaded
            await model.library.checkSaved(rows.map(\.track.uri))
        } catch SpotifyError.forbidden {
            // A followed playlist under current API rules; not the "User Management" setup error.
            items = []
            state = .forbidden
        } catch {
            state = .failed
        }
    }

    /// Drag-reorder: moves locally at once, then tells Spotify; puts it back if Spotify refuses.
    private func move(from source: IndexSet, to destination: Int) {
        guard let from = source.first, source.count == 1 else { return }
        let shown = rows
        let rangeStart = shown[from].index
        let insertBefore = destination < shown.count ? shown[destination].index : items.count
        guard insertBefore != rangeStart, insertBefore != rangeStart + 1 else { return }
        let before = items
        let moved = items.remove(at: rangeStart)
        items.insert(moved, at: insertBefore > rangeStart ? insertBefore - 1 : insertBefore)
        Task {
            do {
                snapshot = try await model.catalog.reorder(playlistID: id, rangeStart: rangeStart,
                                                           insertBefore: insertBefore, snapshotID: snapshot)
            } catch {
                items = before
                model.actionError = UserFacingError(message: "Couldn't reorder the playlist. Try again.")
            }
        }
    }
}
