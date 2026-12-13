import SwiftUI
import RIPdioKit

/// A link at the end of a header's detail line (an album's record label).
struct DetailLink: Identifiable {
    let id: String
    let title: String
    let action: () -> Void
}

/// Album, playlist and artist page header (spec 5.9, reference #20): 80pt art, a big light title,
/// a grey 20pt byline, a detail line, Spotify attribution at the right; then a row of bordered
/// buttons with the song count and length at the far right.
struct CatalogHeader<Art: View, Buttons: View>: View {
    let title: String
    let byline: String
    var onByline: (() -> Void)?
    var detail: String?
    /// Drawn after the detail text, each after a " · ".
    var detailLinks: [DetailLink] = []
    let uri: String
    var stats: String?
    /// Greys everything except the Spotify logo, which must never be altered.
    var dimmed = false
    @ViewBuilder let art: () -> Art
    @ViewBuilder let buttons: () -> Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 18) {
                art()
                    .frame(width: RdioTheme.Metric.albumHeaderArt, height: RdioTheme.Metric.albumHeaderArt)
                    .opacity(dimmed ? 0.45 : 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(Color.rdio(.textPrimary))
                        .lineLimit(2)
                    Text(byline)
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(Color.rdio(.textSecondary))
                        .lineLimit(1)
                        .onTapGesture { onByline?() }
                        .onHover { inside in
                            guard onByline != nil else { return }
                            if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                        }
                    if detail != nil || !detailLinks.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            if let detail { Text(detail) }
                            ForEach(Array(detailLinks.enumerated()), id: \.element.id) { i, link in
                                if i > 0 || !(detail ?? "").isEmpty { Text(" \u{00B7} ") }
                                DetailLinkText(link: link)
                            }
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(Color.rdio(.textSecondary))
                        // One line once links share it (each piece would wrap on its own).
                        .lineLimit(detailLinks.isEmpty ? nil : 1)
                        .padding(.top, 2)
                    }
                }
                .opacity(dimmed ? 0.45 : 1)
                Spacer(minLength: 16)
                SpotifyAttribution(uri: uri)
                    .padding(.top, -10)
            }
            HStack(spacing: 8) {
                buttons()
                    .opacity(dimmed ? 0.45 : 1)
                Spacer(minLength: 12)
                if let stats {
                    Text(stats)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.rdio(.textSecondary))
                }
            }
            .padding(.bottom, 14)
        }
        .padding(.top, 24)
        .overlay(alignment: .bottom) { Color.rdio(.hairline).frame(height: 1) }
    }
}

/// One link on a header's detail line: grey like the line, the accent color and a hand cursor
/// while the pointer is over it.
private struct DetailLinkText: View {
    let link: DetailLink
    @State private var hover = false

    var body: some View {
        Button(action: link.action) {
            Text(link.title)
                .foregroundStyle(hover ? Color.rdio(.accent) : Color.rdio(.textSecondary))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            guard inside != hover else { return }
            hover = inside
            if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        // A click navigates away while the pointer is still over the link: give the cursor back.
        .onDisappear { if hover { hover = false; NSCursor.pop() } }
    }
}

/// "Add to playlist ▾": lists the playlists the user can change.
struct AddToPlaylistButton: View {
    let model: AppModel
    let uris: [String]

    var body: some View {
        Menu {
            ForEach(model.editablePlaylists) { p in
                Button(p.name) { model.addToPlaylist(p.id, uris: uris) }
            }
        } label: {
            RdioButtonLabel(title: "Add to playlist", symbol: "plus", caret: true)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.editablePlaylists.isEmpty || uris.isEmpty)
    }
}

/// The page body padding every library screen shares.
extension View {
    func pagePadding() -> some View {
        padding(.horizontal, 40)
    }
}

/// Grey one-line note for empty, loading and failed states.
struct PageNote: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Color.rdio(.textSecondary))
            .padding(.vertical, 24)
    }
}
