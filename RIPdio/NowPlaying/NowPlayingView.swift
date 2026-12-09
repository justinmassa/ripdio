import SwiftUI
import RIPdioKit

/// Rdio's full-window now playing (spec 5.9, references #21 and #23): the content area under the
/// toolbar, over the blurred art. Large cover left with title, artist, shuffle and repeat; the
/// "UP NEXT" queue right. The toolbar and player bar stay visible. Closes with the "x", Cmd-U
/// or Escape.
struct NowPlayingView: View {
    let model: AppModel

    private var coordinator: PlaybackCoordinator { model.coordinator }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            BlurredArtBackground(source: model.blurSource ?? .mesh([]))
            if coordinator.queue.current != nil {
                GeometryReader { geo in
                    HStack(alignment: .top, spacing: 0) {
                        ArtColumn(model: model, size: geo.size)
                            .frame(width: geo.size.width * 0.5)
                        UpNextList(model: model)
                            .frame(width: geo.size.width * 0.5, height: geo.size.height)
                            .clipped()
                    }
                }
            } else {
                Text("Nothing playing")
                    .font(.system(size: 17, weight: .light))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Button { model.showNowPlaying = false } label: {
                Image(systemName: Icons.close)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 18)
            .padding(.trailing, 22)
            .accessibilityLabel("Close now playing")
            .help("Close (\u{2318}U)")
        }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Now playing")
    }
}

/// Spotify's cover, unaltered and unframed, with the playing song's title and artist below,
/// then the item's shuffle and repeat toggles and Spotify's attribution.
private struct ArtColumn: View {
    let model: AppModel
    let size: CGSize

    private var coordinator: PlaybackCoordinator { model.coordinator }

    /// Between 200 and 575pt (design.md section 4), leaving room below for the captions.
    private var artSide: CGFloat {
        let fit = min(size.width * 0.5 - 100, size.height - 210)
        return min(max(fit, 200), 575)
    }

    private var coverURL: URL? {
        coordinator.nowPlaying?.album.flatMap { QueueItemArt.url($0.images) } ?? coordinator.queue.current?.artURL
    }

    /// The playing song's cover in every size Spotify listed, largest first: tried in turn when
    /// the large one fails to load (F91; the player bar's thumbnail is the smallest).
    private var coverSizes: [URL] {
        (coordinator.nowPlaying?.album?.images ?? []).compactMap { URL(string: $0.url) }
    }

    private var title: String { coordinator.nowPlaying?.name ?? coordinator.queue.current?.title ?? "" }

    /// Linked names while Spotify's track is known; the queue's plain subtitle until then.
    private var artistText: Text {
        if let track = coordinator.nowPlaying, !track.artists.isEmpty { return Text(ArtistLinks.text(track.artists)) }
        return Text(artist)
    }

    private var artist: String {
        if let track = coordinator.nowPlaying { return track.artists.map(\.name).joined(separator: ", ") }
        return coordinator.queue.current?.subtitle ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            ArtImage(url: coverURL, fallbacks: coverSizes)
                .frame(width: artSide, height: artSide)
                .accessibilityLabel("Cover art")
            Text(title)
                .font(.system(size: 17))
                .foregroundStyle(.white)
                .padding(.top, 22)
            artistText
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.6))
                .artistLinkColor(.white.opacity(0.6))
                .artistLinkHandler(model) { model.showNowPlaying = false }
                .padding(.top, 4)
            HStack(spacing: 26) {
                shuffleButton
                repeatButton
            }
            .padding(.top, 14)
            if let track = coordinator.nowPlaying {
                SpotifyAttribution(uri: track.uri, background: .dark)
                    .padding(.top, 6)
            }
        }
        .lineLimit(1)
        .frame(width: artSide + 40)
        .padding(.top, 52)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var shuffleButton: some View {
        let on = coordinator.queue.shuffle
        return toggle(Icons.shuffle, on: on, label: on ? "Shuffle on" : "Shuffle off") {
            coordinator.setShuffle(!on)
        }
    }

    /// Off, then repeat the item, then repeat the song (spec 5.11).
    private var repeatButton: some View {
        let mode = coordinator.queue.repeatMode
        let label = switch mode {
        case .off: "Repeat off"
        case .item: "Repeat this item"
        case .track: "Repeat this song"
        }
        return toggle(mode == .track ? Icons.repeatOne : Icons.repeatAll, on: mode != .off, label: label) {
            switch mode {
            case .off: coordinator.setRepeat(.item)
            case .item: coordinator.setRepeat(.track)
            case .track: coordinator.setRepeat(.off)
            }
        }
    }

    private func toggle(_ symbol: String, on: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(on ? Color(RdioTheme.Color.accent) : .white.opacity(0.5))
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
