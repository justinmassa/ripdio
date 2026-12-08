import SwiftUI
import RIPdioKit

/// A playlist page (spec 5.8/5.9, reference #20). Rows appear page by page as Spotify returns
/// them. Owned and collaborative playlists reorder by dragging rows once every row has loaded;
/// a followed playlist Spotify won't let RIPdio read is shown greyed with "Open in Spotify".
struct PlaylistView: View {
    let model: AppModel
    let id: String
    /// Every row Spotify returned, nil-track rows included, so positions match Spotify's.
    @State private var items: [PlaylistItem] = []
    @State private var state: LoadState = .loading
    /// All pages are in; reorder waits for this so positions are complete.
    @State private var complete = false
    /// A reorder is on its way to Spotify; further drags wait until it answers.
    @State private var reordering = false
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
            if complete && rows.isEmpty {
                PageNote(text: "No songs yet. Drag albums or songs onto this playlist in the sidebar.")
            }
        }
    }

    private var trackRows: some View {
        let tracks: [Track] = rows.map(\.track)
        let context: ActionTarget? = playlist.map { .playlist($0) }
        let canMove = editable && complete && !reordering
        let onMove: ((IndexSet, Int) -> Void)? = canMove ? { move(from: $0, to: $1) } : nil
        return ForEach(tracks.indices, id: \.self) { n in
            TrackRow(model: model, track: tracks[n], number: n + 1, context: context)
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
                stats: state != .loaded ? nil : complete ? "\(Durations.songs(rows.count)) (\(Durations.long(total)))"
                                                         : Durations.songs(p.trackCount),
                dimmed: false,
                art: {
                    if let url = QueueItemArt.url(p.images) { ArtImage(url: url) }
                    else { MosaicArt(covers: MosaicArt.covers(of: items)) }
                },
                buttons: {
                    // A playlist Spotify won't list for RIPdio still plays whole, Spotify
                    // picking the songs.
                    RdioButton(title: "Play", symbol: "play.fill", enabled: state == .loaded || state == .forbidden) {
                        if state == .forbidden { model.coordinator.playContext(uri: p.uri, shuffle: false) }
                        else { model.play(.playlist(p), gesture: PlayGesture.current()) }
                    }
                    RdioButton(title: "Shuffle", symbol: "shuffle", enabled: state == .loaded || state == .forbidden) {
                        if state == .forbidden { model.coordinator.playContext(uri: p.uri, shuffle: true) }
                        else { model.play(.playlist(p), gesture: .plain, shuffle: true) }
                    }
                    if state == .loaded { PlusMenuButton(model: model, target: .playlist(p)) }
                })
        }
    }

    /// Since February 2026 Spotify shows hobby apps the songs of only the playlists you own or
    /// collaborate on. This one still plays; a copy you own works everywhere.
    private var forbiddenNote: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Spotify doesn\u{2019}t show RIPdio the songs in playlists other people made. Play and Shuffle still work: Spotify picks each song, and you\u{2019}ll see it in the player.")
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
            Text("To see and edit the songs here, make your own copy in Spotify: open the playlist, click a song, press \u{2318}A, then right-click and choose Add to playlist \u{203A} New playlist.")
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
            RdioButton(title: "Open in Spotify") { model.openInSpotify("spotify:playlist:\(id)") }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(.vertical, 24)
    }

    /// Shows the rows kept on disk when the playlist hasn't changed since (no request); otherwise
    /// fetches each page as it arrives and keeps the whole list for next time.
    private func load() async {
        complete = false
        // The library's snapshot goes stale after songs are added; reorder without one
        // until a reorder hands back a fresh snapshot.
        snapshot = nil
        let version = playlist?.snapshotID ?? ""
        if let cached = model.libraryDisk?.playlistItems(id: id, snapshotID: version) {
            items = cached
            state = .loaded
            complete = true
            return
        }
        var fresh: [PlaylistItem] = []
        do {
            while true {
                let page = try await model.catalog.playlistItems(id: id, offset: fresh.count)
                fresh += page.items
                items = fresh
                state = .loaded
                await model.library.checkSaved(page.items.compactMap(\.track?.uri))
                if page.next == nil || page.items.isEmpty { break }
            }
            complete = true
            model.libraryDisk?.storePlaylistItems(fresh, id: id, snapshotID: version)
        } catch SpotifyError.forbidden {
            // A followed playlist under current API rules; not the "User Management" setup error.
            items = []
            state = .forbidden
        } catch where Task.isCancelled || error is CancellationError
                        || (error as? URLError)?.code == .cancelled {
            // Navigated away or the page restarted its load: not a failure.
            return
        } catch {
            if fresh.isEmpty { state = .failed }
            else { model.actionError = UserFacingError(message: "Couldn't load the rest of this playlist.") }
        }
    }

    /// Drag-reorder, one at a time: moves locally, then tells Spotify. If Spotify refuses, the
    /// playlist is reloaded from Spotify rather than guessed back.
    private func move(from source: IndexSet, to destination: Int) {
        guard !reordering, complete, let from = source.first, source.count == 1 else { return }
        let shown = rows
        let rangeStart = shown[from].index
        let insertBefore = destination < shown.count ? shown[destination].index : items.count
        guard insertBefore != rangeStart, insertBefore != rangeStart + 1 else { return }
        let moved = items.remove(at: rangeStart)
        items.insert(moved, at: insertBefore > rangeStart ? insertBefore - 1 : insertBefore)
        reordering = true
        Task {
            defer { reordering = false }
            do {
                let version = try await model.catalog.reorder(playlistID: id, rangeStart: rangeStart,
                                                              insertBefore: insertBefore, snapshotID: snapshot)
                snapshot = version
                // The rows on screen are Spotify's new order: kept under the new version.
                model.libraryDisk?.storePlaylistItems(items, id: id, snapshotID: version)
                model.library.noteSnapshot(version, playlistID: id)
            } catch {
                model.actionError = UserFacingError(message: "Couldn't reorder the playlist. Showing it as Spotify has it.")
                await load()
            }
        }
    }
}
