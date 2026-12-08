import AppKit
import SwiftUI
import RIPdioKit

/// Rdio's mini player: a dark strip with the player bar's controls, shown in place of the big
/// window. Left to right: close and minimize, previous/play/next, the cover, song and artists
/// over a thin scrubber with elapsed and total time, the heart, and "Back to full app". It reads
/// the same `PlaybackCoordinator` as the player bar, so remote and whole-playlist playback behave
/// the same; it never asks Spotify for anything itself (the flip side reads the song names now
/// playing's Up next list already loads, through the shared `QueueDetails`).
///
/// Clicking the cover turns the strip over like a card to the next 5 songs, then the window grows
/// downward to fit them; clicking it again shrinks the window and turns it back. With Reduce Motion
/// the sides cross-fade and the window resizes at once.
struct MiniPlayerView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrubFraction: Double?
    /// The side asked for: true once the cover was clicked to show Up next.
    @State private var flipped = false
    /// The card's turn: 0 shows the strip, 180 the Up next side.
    @State private var angle: Double = 0
    /// True from a cover click until the turn and the resize have both finished.
    @State private var turning = false
    /// The content height the window was last sized to (the window's ideal height).
    @State private var shownHeight = MiniPlayerMetric.height
    /// What runs once the window reaches `shownHeight` (the next step of a flip).
    @State private var afterResize: (@MainActor () -> Void)?

    private var coordinator: PlaybackCoordinator { model.coordinator }

    var body: some View {
        let upNext = MiniUpNext.content(for: model)
        let backHeight = MiniUpNext.height(for: upNext)
        // Only SwiftUI content turns over; the blurred art and the AppKit drag area stay put.
        ZStack(alignment: .top) {
            front
                .modifier(FlipFace(angle: angle, isBack: false, reduceMotion: reduceMotion))
            back(upNext)
                .modifier(FlipFace(angle: angle, isBack: true, reduceMotion: reduceMotion))
        }
        .frame(width: MiniPlayerMetric.width)
        // Exactly the height the window is given: never a range, or the window can open at any
        // height in it with nothing drawn below the content.
        .frame(height: shownHeight, alignment: .top)
        .clipped()
        .background {
            ZStack {
                BlurredArtBackground(source: model.blurSource ?? .mesh([]))
                MiniDragArea()
            }
        }
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea(.container, edges: .top)
        .background(MiniPlayerWindowConfigurator(model: model, contentHeight: shownHeight,
                                                 animated: !reduceMotion) { height in
            guard height == shownHeight else { return }
            let done = afterResize
            afterResize = nil
            done?()
        })
        .environment(\.artDataLoader, model.artLoader)
        // macOS may restore only the strip at launch: the model still needs a way to open the
        // big window, or "Back to full app" would have nothing to show.
        .onAppear { model.openWindowAction = openWindow }
        // Idempotent: the strip doesn't rely on the hidden big window's view tree being updated.
        .task { model.start() }
        .task(id: coordinator.nowPlaying?.album?.id) {
            await model.refreshBlur(for: coordinator.nowPlaying)
        }
        // The current item's song names, only while Up next shows (never cleared from here: now
        // playing reads the same store).
        .task(id: flipped ? coordinator.queue.current?.id : nil) {
            guard flipped, let current = coordinator.queue.current else { return }
            await model.queueDetails.load(for: current)
        }
        // Songs move on and names arrive while Up next shows: keep the window fitting the list.
        .onChange(of: backHeight) { _, height in
            guard flipped, !turning else { return }
            resize(to: height) {}
        }
    }

    // MARK: The two sides

    /// The strip: controls, cover, song and position, heart and "Back to full app".
    private var front: some View {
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
    }

    /// Up next: the same buttons, transport and cover in the same places (so the cover is still
    /// under the pointer to turn back), then the list. One VoiceOver container, "Up next".
    private func back(_ upNext: MiniUpNext.Content) -> some View {
        MiniUpNextList(content: upNext) {
            MiniWindowButtons(model: model)
                .padding(.leading, 12)
                .padding(.trailing, 12)
            transport
            backCover
                .padding(.leading, 12)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Up next")
    }

    // MARK: The flip

    private func toggleFlip() {
        guard !turning else { return }
        turning = true
        if flipped {
            flipped = false
            resize(to: MiniPlayerMetric.height) {
                turn(to: 0) { turning = false }
            }
        } else {
            flipped = true
            turn(to: 180) {
                resize(to: MiniUpNext.height(for: MiniUpNext.content(for: model))) { turning = false }
            }
        }
    }

    /// Turns the card (about 0.35 s), or cross-fades the sides with Reduce Motion.
    private func turn(to target: Double, then done: @escaping () -> Void) {
        let animation: Animation = reduceMotion ? .easeInOut(duration: 0.2) : .easeInOut(duration: 0.35)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            angle = target
        } completion: {
            done()
        }
    }

    /// Sizes the window's content to `height`, top edge fixed; at once with Reduce Motion.
    private func resize(to height: CGFloat, then done: @escaping @MainActor () -> Void) {
        // The configurator resizes the window when `shownHeight` changes and reports back.
        guard height != shownHeight, model.miniWindow != nil else {
            shownHeight = height
            done()
            return
        }
        afterResize = done
        shownHeight = height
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
            coverButton(track, label: "Show up next")
        }
    }

    /// The Up next side's cover: always there (a blank square if the song stops), so the strip
    /// can always be turned back.
    private var backCover: some View {
        coverButton(coordinator.nowPlaying, label: "Hide up next")
    }

    private func coverButton(_ track: Track?, label: String) -> some View {
        Button(action: toggleFlip) {
            Group {
                if let track { coverImage(track) } else { Color.white.opacity(0.1) }
            }
            .frame(width: Self.coverSize, height: Self.coverSize)
            .clipped()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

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

/// One side of the turning card. Past 90 degrees the front is hidden and the back shows; the
/// hidden side takes no clicks and is hidden from VoiceOver. With Reduce Motion the sides only
/// cross-fade.
private struct FlipFace: ViewModifier, Animatable {
    var angle: Double
    let isBack: Bool
    let reduceMotion: Bool

    nonisolated var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        let visible = (angle > 90) == isBack
        let fade = angle / 180
        content
            .rotation3DEffect(.degrees(reduceMotion ? 0 : (isBack ? angle - 180 : angle)),
                              axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            .opacity(reduceMotion ? (isBack ? fade : 1 - fade) : (visible ? 1 : 0))
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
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
