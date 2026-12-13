import SwiftUI
import RIPdioKit

/// Search-as-you-type results for the toolbar field, fetched 250ms after typing stops.
@MainActor @Observable
final class SearchSuggestions {
    private(set) var query = ""
    private(set) var artists: [Artist] = []
    private(set) var albums: [Album] = []
    private(set) var tracks: [Track] = []

    static let debounce: Duration = .milliseconds(250)

    /// Call from `.task(id: text)`: a newer keystroke cancels the wait.
    func update(_ text: String, catalog: any CatalogAPI) async {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { clear(); return }
        do { try await Task.sleep(for: Self.debounce) } catch { return }
        guard let r = try? await catalog.search(q, types: [.artist, .album, .track], offset: 0),
              !Task.isCancelled else { return }
        query = q
        artists = Array((r.artists?.items ?? []).prefix(3))
        albums = Array((r.albums?.items ?? []).prefix(3))
        tracks = Array((r.tracks?.items ?? []).prefix(4))
    }

    func clear() { query = ""; artists = []; albums = []; tracks = [] }
}

/// The dropdown under the search field (spec 5.10, reference 2012 search): a blue
/// "Search for ‘…’" row, then up to 3 artists, 3 albums and 4 songs.
struct SearchDropdown: View {
    let model: AppModel
    let suggestions: SearchSuggestions
    static let width: CGFloat = 380

    var body: some View {
        let q = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(spacing: 0) {
            Button { model.submitSearch(); model.dismissSearch() } label: {
                HStack {
                    Text("Search for \u{2018}\(q)\u{2019}").font(.system(size: 13, weight: .medium))
                    Spacer()
                    Image(systemName: Icons.search).font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Color(RdioTheme.Color.accentFill))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ForEach(suggestions.artists, id: \.id) { a in
                row(art: QueueItemArt.url(a.images), title: a.name, subtitle: "Artist") {
                    model.navigate(.artist(id: a.id))
                }
            }
            ForEach(suggestions.albums, id: \.id) { a in
                row(art: QueueItemArt.url(a.images), title: a.name,
                    subtitle: a.artists.map(\.name).joined(separator: ", ")) { model.navigate(.album(id: a.id)) }
            }
            ForEach(suggestions.tracks, id: \.id) { t in
                let sub = t.artists.map(\.name).joined(separator: ", ") + (t.album.map { " \u{2013} \($0.name)" } ?? "")
                row(art: QueueItemArt.url(t.album?.images ?? []), title: t.name, subtitle: sub,
                    trailing: Durations.short(t.durationMs)) {
                    model.play(.track(t), gesture: PlayGesture.current())
                }
            }
        }
        .frame(width: Self.width)
        .background(ShellColor.popover)
        .overlay(Rectangle().strokeBorder(ShellColor.popoverBorder, lineWidth: 1))
        .compositingGroup()
        .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
    }

    private func row(art: URL?, title: String, subtitle: String, trailing: String? = nil,
                     action: @escaping () -> Void) -> some View {
        SuggestionRow(art: art, title: title, subtitle: subtitle, trailing: trailing) {
            model.dismissSearch()
            action()
        }
    }
}

private struct SuggestionRow: View {
    let art: URL?
    let title: String
    let subtitle: String
    let trailing: String?
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ArtImage(url: art).frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.rdio(.textPrimary))
                    Text(subtitle).font(.system(size: 12))
                        .foregroundStyle(Color.rdio(.textSecondary))
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                if let trailing {
                    Text(trailing).font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Color.rdio(.textSecondary))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 52)
            .background(hover ? ShellColor.popoverHover : ShellColor.popover)
            .overlay(alignment: .top) { Color.rdio(.hairline).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// The full results page for a submitted search: artists, albums, record labels, then songs.
struct SearchResultsView: View {
    let model: AppModel
    let query: String
    @State private var results: SearchResults?
    @State private var failed = false
    /// Record labels from MusicBrainz, searched alongside Spotify; never holds up its results.
    /// (The dropdown has none: MusicBrainz allows one request a second.)
    @State private var labels: [RecordLabel] = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                PageTitle(text: "Search for \u{2018}\(query)\u{2019}")
                if let r = results {
                    section("Artists", r.artists?.items ?? []) { AlbumTile.artist($0, model: model) }
                    section("Albums", r.albums?.items ?? []) { AlbumTile.album($0, model: model) }
                    section("Labels", labels) { l in
                        // Hover text tells apart labels that share a name (kind, country, years).
                        NameTile(name: l.name) { model.navigate(.label(l)) }
                            .help(l.detailLine.isEmpty ? l.name : l.detailLine)
                    }
                    let songs = r.tracks?.items ?? []
                    if !songs.isEmpty {
                        SectionLabel(text: "Songs").padding(.top, 30).padding(.bottom, 4)
                        ForEach(Array(songs.enumerated()), id: \.offset) { i, t in
                            TrackRow(model: model, track: t, number: i + 1)
                        }
                    }
                } else {
                    PageNote(text: failed ? "Search didn\u{2019}t work. Try again." : "Searching\u{2026}")
                }
            }
            .pagePadding()
            .padding(.bottom, 40)
        }
        .task(id: query) {
            failed = false
            results = nil
            do { results = try await model.catalog.search(query, types: [.artist, .album, .track], offset: 0) }
            catch { failed = true }
        }
        .task(id: query) {
            labels = []
            let found = (try? await model.labelSource?.searchLabels(query, limit: 6)) ?? []
            // A newer query took over meanwhile: its own search fills the section.
            guard !Task.isCancelled else { return }
            labels = found
        }
    }

    @ViewBuilder
    private func section<T: Hashable, V: View>(_ title: String, _ items: [T],
                                               tile: @escaping (T) -> V) -> some View {
        if !items.isEmpty {
            SectionLabel(text: title).padding(.top, 10).padding(.bottom, 12)
            TileGrid { ForEach(items, id: \.self) { tile($0) } }
                .padding(.bottom, 20)
        }
    }
}
