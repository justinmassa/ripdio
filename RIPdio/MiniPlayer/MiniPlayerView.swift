import AppKit
import SwiftUI
import RIPdioKit

/// Rdio's mini player: a dark strip with the player bar's controls, shown in place of the big
/// window. Left to right: close and minimize, previous/play/next, the cover, song and artists
/// over a thin scrubber with elapsed and total time, the heart, and "Back to full app". It reads
/// the same `PlaybackCoordinator` as the player bar, so remote and whole-playlist playback behave
/// the same; it never asks Spotify for anything itself.
struct MiniPlayerView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var scrubFraction: Double?

    private var coordinator: PlaybackCoordinator { model.coordinator }

    var body: some View {
        HStack(spacing: 0) {
            MiniWindowButtons(model: model)
                .padding(.leading, 12)
                .padding(.trailing, 12)
            transport
            cover
                .padding(.leading, 12)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                info(at: context.date)
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
                .padding(.trailing, 10)
        }
        .frame(width: MiniPlayerMetric.width, height: MiniPlayerMetric.height)
        .background {
            ZStack {
                BlurredArtBackground(source: model.blurSource ?? .mesh([]))
                MiniDragArea()
            }
        }
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea(.container, edges: .top)
        .background(MiniPlayerWindowConfigurator(model: model))
        .environment(\.artDataLoader, model.artLoader)
        // macOS may restore only the strip at launch: the model still needs a way to open the
        // big window, or "Back to full app" would have nothing to show.
        .onAppear { model.openWindowAction = openWindow }
        // Idempotent: the strip doesn't rely on the hidden big window's view tree being updated.
        .task { model.start() }
        .task(id: coordinator.nowPlaying?.album?.id) {
            await model.refreshBlur(for: coordinator.nowPlaying)
        }
    }

    // MARK: Transport (the player bar's glyphs and calls, tighter)

    private var transport: some View {
        HStack(spacing: 10) {
            glyphButton(Icons.previous, size: 12, label: "Previous") { coordinator.previous() }
            glyphButton(coordinator.isPlaying ? Icons.pause : Icons.play, size: 17,
                        label: coordinator.isPlaying ? "Pause" : "Play") { coordinator.togglePlay() }
                .frame(width: 22)
            glyphButton(Icons.next, size: 12, label: "Next") { coordinator.next() }
        }
    }

    private func glyphButton(_ symbol: String, size: CGFloat, label: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size))
                .foregroundStyle(.white)
                .frame(minWidth: 20, minHeight: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: Cover

    private static let coverSize: CGFloat = 44

    @ViewBuilder
    private var cover: some View {
        if let track = coordinator.nowPlaying {
            Button(action: onCoverTap) {
                coverImage(track)
                    .frame(width: Self.coverSize, height: Self.coverSize)
                    .clipped()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Album cover")
        }
    }

    /// Clicking the cover. Task 3 replaces this with the flip to Up next; until then it does nothing.
    private func onCoverTap() {}

    @ViewBuilder
    private func coverImage(_ track: Track) -> some View {
        // Spotify's cover, shown unaltered: the smallest image at least twice the cover's size.
        let images = track.album?.images ?? []
        let wanted = Int(Self.coverSize * 2)
        let pick = images.filter { ($0.width ?? 0) >= wanted }.min { ($0.width ?? 0) < ($1.width ?? 0) } ?? images.first
        if let url = pick.flatMap({ URL(string: $0.url) }) {
            AsyncImage(url: url) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                Color.white.opacity(0.1)
            }
        } else {
            Color.white.opacity(0.1)
        }
    }

    // MARK: Song, artists and position

    @ViewBuilder
    private func info(at date: Date) -> some View {
        if let track = coordinator.nowPlaying {
            let duration = max(track.durationMs, 1)
            let shown = scrubFraction.map { Int($0 * Double(duration)) } ?? coordinator.displayProgressMs(at: date)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.name)
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !track.artists.isEmpty {
                    Text(ArtistLinks.text(track.artists))
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.75))
                        .artistLinkColor(.white.opacity(0.75))
                        // The artist page is in the big window: switch back to it.
                        .artistLinkHandler(model) { model.exitMiniPlayer() }
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                HStack(spacing: 6) {
                    Text(PlayerBar.time(shown))
                        .font(.system(size: 9).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                    Scrubber(fraction: Double(shown) / Double(duration)) { f in
                        scrubFraction = f
                    } onEnd: { f in
                        scrubFraction = nil
                        coordinator.seek(ms: Int(f * Double(duration)))
                    }
                    Text(PlayerBar.time(duration))
                        .font(.system(size: 9).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
        } else {
            Text("Nothing playing")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
        }
    }

    // MARK: Heart and back to the full app

    private var trailing: some View {
        HStack(spacing: 6) {
            if let track = coordinator.nowPlaying {
                SaveTrackButton(model: model, track: track, recheck: false)
            }
            Button { model.exitMiniPlayer() } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to full app")
            .help("Back to full app (\u{2325}\u{2318}M)")
        }
    }
}

/// The strip's own close and minimize buttons, small and centred like Rdio's (the standard ones
/// are hidden; see `MiniPlayerWindowConfigurator`). Glyphs show while the pointer is over them.
private struct MiniWindowButtons: View {
    let model: AppModel
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            button("xmark", label: "Close mini player", help: "Close mini player and go back to the full app") {
                model.exitMiniPlayer()
            }
            button("minus", label: "Minimize", help: "Minimize") {
                model.miniWindow?.miniaturize(nil)
            }
        }
        .onHover { hovering = $0 }
    }

    private func button(_ symbol: String, label: String, help: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(.white.opacity(hovering ? 0.45 : 0.28))
                .frame(width: 11, height: 11)
                .overlay {
                    if hovering {
                        Image(systemName: symbol)
                            .font(.system(size: 6, weight: .bold))
                            .foregroundStyle(.black.opacity(0.7))
                    }
                }
                .frame(width: 16, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(help)
    }
}
