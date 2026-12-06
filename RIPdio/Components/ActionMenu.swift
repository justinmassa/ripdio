import SwiftUI
import RIPdioKit

/// The "+" button on tiles and rows. It doesn't draw the menu itself (a tile or list row would
/// clip it); it hands its frame to `ActionMenuHost`, which draws above everything.
struct PlusMenuButton: View {
    let model: AppModel
    let target: ActionTarget
    /// Rdio's two looks: a white pill over art, a bordered "+ ▾" in rows.
    var overArt = false
    @State private var frame: CGRect = .zero

    var body: some View {
        Button {
            model.actionMenu = model.actionMenu?.target == target ? nil
                : ActionMenuRequest(target: target, anchor: frame)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                Image(systemName: Icons.caret).font(.system(size: 6, weight: .bold))
            }
            .foregroundStyle(overArt ? Color(RdioTheme.Color.textPrimary) : ShellColor.controlIcon)   // white pill over art: fixed
            .frame(width: 34, height: 20)
            .background {
                if overArt {
                    Capsule().fill(Color.white).shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                } else {
                    Capsule().strokeBorder(ShellColor.controlBorder, lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(GeometryReader { g in
            Color.clear
                .onAppear {
                    frame = g.frame(in: .global)
                    #if DEBUG
                    if PreviewCatalog.forceHover, model.actionMenu == nil, PreviewCatalog.opensMenu(target, overArt: overArt) {
                        let f = frame
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            model.actionMenu = ActionMenuRequest(target: target, anchor: f)
                        }
                    }
                    #endif
                }
                .onChange(of: g.frame(in: .global)) { _, f in frame = f }
        })
        .accessibilityLabel("More actions")
    }
}

/// Draws the open "+" menu over the whole window; a click anywhere else closes it.
/// The menu fades in over 0.2s ease-in, Rdio's only CSS transition (spec 5.10).
struct ActionMenuHost: View {
    let model: AppModel

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            let size = geo.size
            ZStack(alignment: .topLeading) {
                if let req = model.actionMenu {
                    // Right edge under the "+", inside the window. The playlist submenu opens to
                    // the right, or to the left when the right has no room.
                    let w = ActionMenu.width
                    let x = min(max(8, req.anchor.maxX - origin.x - w), size.width - w - 8)
                    let flip = x + 2 * w + 8 > size.width
                    let y = req.anchor.maxY - origin.y + 3
                    Color.black.opacity(0.001)
                        .onTapGesture { model.actionMenu = nil }
                    ActionMenu(model: model, target: req.target, submenuLeft: flip)
                        .fixedSize()
                        .offset(x: flip ? x - w + 1 : x, y: y)
                        .transition(.opacity)
                        .id(req.id)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .animation(.easeIn(duration: 0.2), value: model.actionMenu?.id)
        }
        .allowsHitTesting(model.actionMenu != nil)
    }
}

/// Play later, Add to favorites, Add to playlist ▸, Start station, Open in Spotify.
struct ActionMenu: View {
    static let width: CGFloat = 190
    let model: AppModel
    let target: ActionTarget
    var submenuLeft = false
    @State private var showPlaylists = false

    var body: some View {
        // Both columns are always laid out so the main menu never moves when the submenu
        // appears; the submenu column is invisible and click-through until shown.
        HStack(alignment: .top, spacing: -1) {
            if submenuLeft { playlistColumn }
            mainColumn
            if !submenuLeft { playlistColumn }
        }
        .onAppear {
            #if DEBUG
            if PreviewCatalog.forceHover { showPlaylists = true }
            #endif
        }
    }

    private var mainColumn: some View {
            VStack(alignment: .leading, spacing: 0) {
                if target.canQueue {
                    row("Play later") { model.play(target, gesture: .later) }
                }
                if target.canFavorite {
                    let saved = model.library.isSaved(target.uri)
                    row(saved ? "Remove from favorites" : "Add to favorites") { model.toggleFavorite(target) }
                }
                if target.canQueue {
                    MenuRow(title: "Add to playlist", submenu: true, enabled: !model.editablePlaylists.isEmpty,
                            highlighted: showPlaylists) {}
                        .onHover { if $0 { showPlaylists = true } }
                }
                row("Start station", enabled: target.stationArtist != nil) {
                    if let artist = target.stationArtist { model.startStation(.artist(name: artist)) }
                }
                    .onHover { if $0 { showPlaylists = false } }
                row("Open in Spotify") { model.openInSpotify(target.uri) }
                    .onHover { if $0 { showPlaylists = false } }
            }
            .padding(.vertical, 5)
            .frame(width: Self.width)
            .menuCard()
    }

    private var playlistColumn: some View {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(model.editablePlaylists) { p in
                            row(p.name) { model.addToPlaylist(p.id, uris: [target.uri]) }
                        }
                    }
                    .padding(.vertical, 5)
                }
                .frame(width: Self.width)
                .frame(maxHeight: 300)
                .fixedSize(horizontal: false, vertical: true)
                .menuCard()
                .padding(.top, rowOffsetOfPlaylistRow)
                .opacity(showPlaylists ? 1 : 0)
                .allowsHitTesting(showPlaylists)
    }

    private var rowOffsetOfPlaylistRow: CGFloat {
        CGFloat((target.canQueue ? 1 : 0) + (target.canFavorite ? 1 : 0)) * MenuRow.height
    }

    private func row(_ title: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        MenuRow(title: title, submenu: false, enabled: enabled, highlighted: false) {
            model.actionMenu = nil
            action()
        }
    }
}

private struct MenuRow: View {
    static let height: CGFloat = 26
    let title: String
    let submenu: Bool
    let enabled: Bool
    let highlighted: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let lit = enabled && (hover || highlighted)
        Button(action: action) {
            HStack {
                Text(title).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 8)
                if submenu { Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)) }
            }
            .foregroundStyle(lit ? Color.white : Color.rdio(.textPrimary).opacity(enabled ? 1 : 0.4))
            .padding(.horizontal, 14)
            .frame(height: Self.height)
            .background(lit ? Color(RdioTheme.Color.accentFill) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hover = $0 }
    }
}

private extension View {
    func menuCard() -> some View {
        background(ShellColor.popover)
            .overlay(Rectangle().strokeBorder(ShellColor.popoverBorder, lineWidth: 1))
            .compositingGroup()
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
    }
}
