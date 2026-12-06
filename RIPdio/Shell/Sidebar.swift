import SwiftUI
import RIPdioKit

/// Left nav in the final (Sept 2014) order: plain text rows, selected row in Rdio blue.
struct Sidebar: View {
    /// The 2014 Mac app shows text-only rows; spec 5.1 mentions small grey line icons.
    /// Flip this to show the `Icons.sidebar` glyphs beside each row.
    static let showsIcons = false

    let model: AppModel

    @AppStorage("sidebarMineExpanded") private var mineExpanded = true
    @AppStorage("sidebarOthersExpanded") private var othersExpanded = true

    private static let primary: [Route] = [.home, .trending, .newReleases, .recommendations, .browse, .stations]

    /// Collapsible group title with the toolbar's small caret: pointing down when open, right
    /// when closed. Open or closed is remembered between launches.
    private func groupHeader(_ title: String, expanded: Binding<Bool>) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { expanded.wrappedValue.toggle() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: Icons.caret)
                    .font(.system(size: 7, weight: .bold))
                    .rotationEffect(.degrees(expanded.wrappedValue ? 0 : -90))
                    .frame(width: 8)
                Text(title)
                    .font(.system(size: 11))
            }
            .foregroundStyle(Color.rdio(.textSecondary).opacity(0.8))
            .padding(.leading, 4)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) playlists")
        .accessibilityValue(expanded.wrappedValue ? "expanded" : "collapsed")
        .accessibilityAddTraits(.isHeader)
    }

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
                    HStack(spacing: 6) {
                        row(.playlists)
                            .fixedSize(horizontal: true, vertical: false)
                        PlaylistsHelpBubble()
                        Spacer(minLength: 0)
                    }
                    // Grouped (a departure from 2014 Rdio): playlists you made or collaborate on
                    // show their songs; other people's and Spotify's play whole.
                    // Ownership needs the account ID (from Spotify's /me). Until it's known,
                    // e.g. while Spotify's daily limit blocks /me, one plain list beats a wrong split.
                    let known = model.userID != nil
                    let mine = known ? model.playlists.filter(\.editable) : model.playlists
                    let others = known ? model.playlists.filter { !$0.editable } : []
                    if !mine.isEmpty {
                        if !others.isEmpty { groupHeader("Mine", expanded: $mineExpanded) }
                        if mineExpanded || others.isEmpty { ForEach(mine) { playlistRow($0) } }
                    }
                    if !others.isEmpty {
                        groupHeader("Others", expanded: $othersExpanded)
                        if othersExpanded { ForEach(others) { playlistRow($0) } }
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

/// A faint "?" by Playlists that explains, once, which playlists RIPdio can show songs for.
/// Hovering opens the note; once it has been seen the "?" is gone for good on this Mac.
private struct PlaylistsHelpBubble: View {
    @AppStorage("playlistsHelpSeen") private var seen = false
    @State private var showing = false

    var body: some View {
        if !seen {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 11))
                .foregroundStyle(Color.rdio(.textSecondary).opacity(0.6))
                .contentShape(Rectangle())
                .onHover { inside in if inside { showing = true } }
                .popover(isPresented: $showing, arrowEdge: .trailing) {
                    Text("Your own playlists, and ones you collaborate on, work fully here. Playlists made by other people or by Spotify play too, but RIPdio can\u{2019}t show their song list. Hit Play and the songs show up in the player as they play.")
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 260)
                        .padding(12)
                }
                .onChange(of: showing) { _, open in if !open { seen = true } }
                .accessibilityLabel("About playlists")
        }
    }
}

