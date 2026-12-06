import SwiftUI
import RIPdioKit

/// A grid tile (spec 5.10): square art at `gridTile`, title and subtitle under it. On hover a
/// play circle appears at the bottom-left (10pt inset) and a "+" menu at the top-right, instantly.
/// The cover itself is never dimmed, rounded or tinted.
struct AlbumTile<Art: View>: View {
    let model: AppModel
    let target: ActionTarget
    let title: String
    let subtitle: String
    var circular = false
    var dragCount: String?
    var artURL: URL?
    @ViewBuilder let art: () -> Art
    @State private var hover = false

    private let side = RdioTheme.Metric.gridTile

    private var previewHover: Bool {
        #if DEBUG
        PreviewCatalog.forceHover && target == .album(PreviewCatalog.albums[0])
        #else
        false
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                art()
                    .frame(width: side, height: side)
                    .clipShape(circular ? AnyShape(Circle()) : AnyShape(Rectangle()))
                    .contentShape(Rectangle())
                    .onTapGesture { model.open(target) }
                if hover || model.actionMenu?.target == target || previewHover {
                    if target.canQueue {
                        Button {
                            model.play(target, gesture: PlayGesture.current())
                        } label: { PlayCircle() }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Play \(title)")
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .padding(10)
                    }
                    PlusMenuButton(model: model, target: target, overArt: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(10)
                }
            }
            .frame(width: side, height: side)
            .onHover { hover = $0 }
            .draggable(target.uri) {
                DragCard(artURL: artURL, title: title, subtitle: subtitle, count: dragCount)
            }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(RdioTheme.Color.textPrimary))
                .lineLimit(1)
                .padding(.top, 8)
                .onTapGesture { model.open(target) }
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(Color(RdioTheme.Color.textSecondary))
                .lineLimit(1)
                .padding(.top, 2)
        }
        .frame(width: side, alignment: .leading)
    }
}

extension AlbumTile where Art == ArtImage {
    static func album(_ a: Album, model: AppModel) -> AlbumTile {
        let url = QueueItemArt.url(a.images)
        return AlbumTile(model: model, target: .album(a), title: a.name,
                         subtitle: a.artists.map(\.name).joined(separator: ", "),
                         dragCount: Durations.songs(a.totalTracks), artURL: url) { ArtImage(url: url) }
    }

    static func artist(_ a: Artist, model: AppModel) -> AlbumTile {
        let url = QueueItemArt.url(a.images)
        return AlbumTile(model: model, target: .artist(a), title: a.name, subtitle: "Artist",
                         circular: false, artURL: url) { ArtImage(url: url) }
    }
}

enum QueueItemArt {
    static func url(_ images: [SpotifyImage]) -> URL? { images.first.flatMap { URL(string: $0.url) } }
}

/// The standard grid: `gridTile` squares with `gridGutter` between, as many across as fit.
struct TileGrid<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: RdioTheme.Metric.gridTile,
                                               maximum: RdioTheme.Metric.gridTile),
                                     spacing: RdioTheme.Metric.gridGutter, alignment: .topLeading)],
                  alignment: .leading, spacing: RdioTheme.Metric.gridGutter, content: content)
    }
}
