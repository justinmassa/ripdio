import SwiftUI
import RIPdioKit

/// A 68pt song row (spec 5.9, reference #20): number (a play circle on hover or while playing),
/// optional 36pt art, title over "Artist – Album", duration, heart, "+" menu, 1pt hairline below.
struct TrackRow: View {
    let model: AppModel
    let track: Track
    let number: Int
    var showArt = true
    var showAlbum = true
    var dimmed = false
    /// The album or playlist page this row sits on: playing the row plays that, from this song.
    /// Nil (search, Favorites' song list) plays the song alone.
    var context: ActionTarget?
    @State private var hover = false

    private var isPlaying: Bool { model.coordinator.nowPlaying?.uri == track.uri }

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                if hover || isPlaying {
                    Button { play() } label: {
                        PlayCircle(size: 26, outlined: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Play \(track.name)")
                } else {
                    Text("\(number)")
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(Color.rdio(.textSecondary))
                }
            }
            .frame(width: 44)
            if showArt {
                ArtImage(url: QueueItemArt.url(track.album?.images ?? []))
                    .frame(width: RdioTheme.Metric.rowArt, height: RdioTheme.Metric.rowArt)
                    .padding(.trailing, 14)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.name)
                    .font(.system(size: 15))
                    .foregroundStyle(isPlaying ? Color.rdio(.accent) : Color.rdio(.textPrimary))
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.rdio(.textSecondary))
                    .artistLinkColor(Color.rdio(.textSecondary))
                    .artistLinkHandler(model)
            }
            .lineLimit(1)
            Spacer(minLength: 16)
            if track.explicit {
                Text("EXPLICIT")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(RdioTheme.Color.explicit))
                    .padding(.trailing, 14)
            }
            Text(Durations.short(track.durationMs))
                .font(.system(size: 13).monospacedDigit())
                .foregroundStyle(Color.rdio(.textSecondary))
                .frame(width: 44, alignment: .trailing)
            // Rdio showed row actions on hover only; a liked song keeps its red heart so the
            // list still shows what's saved. Hidden controls keep their space so rows don't shift.
            let saved = model.library.isSaved(track.uri)
            HeartButton(saved: saved) { model.toggleFavorite(.track(track)) }
                .padding(.leading, 14)
                .opacity(hover || saved ? 1 : 0)
                .allowsHitTesting(hover || saved)
            PlusMenuButton(model: model, target: .track(track))
                .padding(.leading, 8)
                .padding(.trailing, 4)
                .opacity(hover ? 1 : 0)
                .allowsHitTesting(hover)
        }
        .frame(height: RdioTheme.Metric.trackRowHeight)
        .overlay(alignment: .bottom) { Color.rdio(.hairline).frame(height: 1) }
        .contentShape(Rectangle())
        .opacity(dimmed ? 0.45 : 1)
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { play() }
    }

    private func play() {
        let gesture = PlayGesture.current()
        if let context {
            model.play(context, gesture: gesture, startingAt: track.uri)
        } else {
            model.play(.track(track), gesture: gesture)
        }
    }

    /// "Artist – Album" with Rdio's en dash; just the artist on an album's own page. Each artist
    /// name opens that artist's page.
    private var subtitle: AttributedString {
        guard showAlbum, let album = track.album else { return ArtistLinks.text(track.artists) }
        return ArtistLinks.text(track.artists, suffix: "  \u{2013}  \(album.name)")
    }
}

/// Track rows in a List: no insets, no separators (the row draws its own hairline), page color.
extension View {
    func rdioListRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.rdio(.page))
    }

    func rdioList() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 1)
    }
}
