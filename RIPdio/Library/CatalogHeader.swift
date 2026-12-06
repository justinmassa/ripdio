import SwiftUI
import RIPdioKit

/// Album, playlist and artist page header (spec 5.9, reference #20): 80pt art, a big light title,
/// a grey 20pt byline, a detail line, Spotify attribution at the right; then a row of bordered
/// buttons with the song count and length at the far right.
struct CatalogHeader<Art: View, Buttons: View>: View {
    let title: String
    let byline: String
    var onByline: (() -> Void)?
    var detail: String?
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
                        .foregroundStyle(Color(RdioTheme.Color.textPrimary))
                        .lineLimit(2)
                    Text(byline)
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(Color(RdioTheme.Color.textSecondary))
                        .lineLimit(1)
                        .onTapGesture { onByline?() }
                        .onHover { inside in
                            guard onByline != nil else { return }
                            if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                        }
                    if let detail {
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundStyle(Color(RdioTheme.Color.textSecondary))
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
                        .foregroundStyle(Color(RdioTheme.Color.textSecondary))
                }
            }
            .padding(.bottom, 14)
        }
        .padding(.top, 24)
        .overlay(alignment: .bottom) { Color(RdioTheme.Color.hairline).frame(height: 1) }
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
            .foregroundStyle(Color(RdioTheme.Color.textSecondary))
            .padding(.vertical, 24)
    }
}
