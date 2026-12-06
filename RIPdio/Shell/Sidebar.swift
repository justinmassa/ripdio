import SwiftUI
import RIPdioKit

/// Left nav in the final (Sept 2014) order: plain text rows, selected row in Rdio blue.
struct Sidebar: View {
    /// The 2014 Mac app shows text-only rows; spec 5.1 mentions small grey line icons.
    /// Flip this to show the `Icons.sidebar` glyphs beside each row.
    static let showsIcons = false

    let model: AppModel

    private static let primary: [Route] = [.home, .trending, .newReleases, .recommendations, .browse, .stations]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Self.primary, id: \.self) { row($0) }
                    Text("COLLECTION")
                        .font(.system(size: RdioTheme.Metric.sectionHeaderSize))
                        .foregroundStyle(Color.rdio(.textSecondary))
                        .padding(.top, 22)
                        .padding(.bottom, 6)
                    row(.favorites)
                    row(.playlists)
                    ForEach(model.playlists) { playlist in
                        playlistRow(playlist)
                    }
                }
                .padding(.leading, 30)
                .padding(.trailing, 12)
                .padding(.top, 24)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
            raidioRow
        }
        .frame(width: RdioTheme.Metric.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(Color.rdio(.sidebar))
    }

    private func row(_ route: Route) -> some View {
        SidebarRow(title: route.title, symbol: Self.showsIcons ? Icons.sidebar(route) : nil,
                   selected: isSelected(route)) {
            model.navigate(route)
        }
    }

    private func playlistRow(_ p: SidebarPlaylist) -> some View {
        PlaylistDropRow(model: model, playlist: p)
    }

    private var raidioRow: some View {
        SidebarRow(title: Route.raidio.title, symbol: Icons.sparkle, selected: isSelected(.raidio)) {
            model.navigate(.raidio)
        }
        .padding(.leading, 30)
        .padding(.vertical, 14)
    }

    private func isSelected(_ route: Route) -> Bool {
        guard !model.showNowPlaying else { return false }
        if case .tag = model.route { return route == .browse }
        return model.route == route
    }
}

private struct SidebarRow: View {
    let title: String
    let symbol: String?
    let selected: Bool
    var size: CGFloat = 14
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11))
                        .frame(width: 15)
                        .foregroundStyle(selected ? Color.rdio(.accent)
                                                  : Color.rdio(.textSecondary))
                }
                Text(title)
                    .font(.system(size: size))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(selected ? Color.rdio(.accent)
                                              : Color.rdio(.textPrimary))
                Spacer(minLength: 0)
            }
            .frame(height: size >= 14 ? 25 : 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A playlist in the nav. Albums, songs and playlists dragged from anywhere drop here to be added
/// (owned and collaborative playlists only); the row highlights while a drag is over it.
private struct PlaylistDropRow: View {
    let model: AppModel
    let playlist: SidebarPlaylist
    @State private var targeted = false

    var body: some View {
        SidebarRow(title: playlist.name, symbol: nil, selected: model.route == .playlist(id: playlist.id), size: 13) {
            model.navigate(.playlist(id: playlist.id))
        }
        .padding(.leading, 12)
        .background(targeted ? Color.rdio(.hairline) : .clear)
        .dropDestination(for: String.self) { items, _ in
            let uris = items.filter { $0.hasPrefix("spotify:") }
            guard playlist.editable, !uris.isEmpty else { return false }
            model.addToPlaylist(playlist.id, uris: uris)
            return true
        } isTargeted: { targeted = $0 && playlist.editable }
    }
}
