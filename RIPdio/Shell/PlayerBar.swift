import SwiftUI
import RIPdioKit

/// The full-width dark bar at the bottom (spec 5.1): transport left, title and scrubber centered,
/// volume and the queue thumbnail right, all over the blurred art.
struct PlayerBar: View {
    let model: AppModel
    @AppStorage("showRemainingTime") private var showRemaining = false
    @State private var scrubFraction: Double?
    @State private var showVolume = false

    private var coordinator: PlaybackCoordinator { model.coordinator }

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                transport
                Spacer(minLength: 24)
                trailing
            }
            .padding(.horizontal, 34)
            center
                .padding(.horizontal, 250)
        }
        .frame(height: RdioTheme.Metric.playerBarHeight)
        .frame(maxWidth: .infinity)
        .background(BlurredArtBackground(source: model.blurSource ?? .mesh([])))
        .environment(\.colorScheme, .dark)
    }

    // MARK: Transport

    private var transport: some View {
        HStack(spacing: 38) {
            glyphButton(Icons.previous, size: 15, label: "Previous") { coordinator.previous() }
            glyphButton(coordinator.isPlaying ? Icons.pause : Icons.play, size: 22,
                        label: coordinator.isPlaying ? "Pause" : "Play") { coordinator.togglePlay() }
                .frame(width: 26)
            glyphButton(Icons.next, size: 15, label: "Next") { coordinator.next() }
        }
    }

    private func glyphButton(_ symbol: String, size: CGFloat, label: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size))
                .foregroundStyle(.white)
                .frame(minWidth: 24, minHeight: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: Center

    @ViewBuilder
    private var center: some View {
        // Spotify is polled seconds apart, so the position counts on locally between polls.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            centerContent(at: context.date)
        }
    }

    @ViewBuilder
    private func centerContent(at date: Date) -> some View {
        if let track = coordinator.nowPlaying {
            let duration = max(track.durationMs, 1)
            let shown = scrubFraction.map { Int($0 * Double(duration)) } ?? coordinator.displayProgressMs(at: date)
            VStack(spacing: 13) {
                Text(titleLine(track))
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .artistLinkColor(.white)
                    .artistLinkHandler(model) { model.showNowPlaying = false }
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 12) {
                    shuffleButton
                    Text(showRemaining ? "-" + Self.time(duration - shown) : Self.time(shown))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(minWidth: 34, alignment: .trailing)
                        .contentShape(Rectangle())
                        .onTapGesture { showRemaining.toggle() }
                        .help("Click to show time remaining")
                    Scrubber(fraction: Double(shown) / Double(duration)) { f in
                        scrubFraction = f
                    } onEnd: { f in
                        scrubFraction = nil
                        coordinator.seek(ms: Int(f * Double(duration)))
                    }
                    Text(Self.time(duration))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(minWidth: 34, alignment: .leading)
                    repeatButton
                }
            }
            .frame(maxWidth: 620)
        }
    }

    /// "Song — Artist", each artist name opening that artist's page.
    private func titleLine(_ track: Track) -> AttributedString {
        guard !track.artists.isEmpty else { return AttributedString(track.name) }
        return AttributedString("\(track.name) \u{2014} ") + ArtistLinks.text(track.artists)
    }

    private var shuffleButton: some View {
        let on = coordinator.queue.shuffle
        return smallToggle(Icons.shuffle, on: on, label: on ? "Shuffle on" : "Shuffle off") {
            coordinator.setShuffle(!on)
        }
    }

    /// Off, then repeat the item, then repeat the song (spec 5.11).
    private var repeatButton: some View {
        let mode = coordinator.queue.repeatMode
        return smallToggle(mode == .track ? Icons.repeatOne : Icons.repeatAll, on: mode != .off,
                           label: "Repeat \(mode.rawValue)") {
            switch mode {
            case .off: coordinator.setRepeat(.item)
            case .item: coordinator.setRepeat(.track)
            case .track: coordinator.setRepeat(.off)
            }
        }
    }

    private func smallToggle(_ symbol: String, on: Bool, label: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(on ? Color(RdioTheme.Color.accent) : .white.opacity(0.5))
                .frame(width: 18, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    static func time(_ ms: Int) -> String {
        let s = max(0, ms) / 1000
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: Trailing

    private var trailing: some View {
        HStack(spacing: 34) {
            Button { model.enterMiniPlayer() } label: {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Mini player")
            .help("Mini player (\u{2325}\u{2318}M)")
            .disabled(model.showOnboarding)
            if let track = coordinator.nowPlaying {
                SaveTrackButton(model: model, track: track)
            }
            Button { showVolume.toggle() } label: {
                Image(systemName: Icons.volume)
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Volume")
            .popover(isPresented: $showVolume, arrowEdge: .top) {
                VolumePopover(value: model.volume) { model.setVolume($0) }
            }
            QueueThumbnail(model: model)
        }
    }
}

/// Thin white progress line; drag or click to seek (applied when the drag ends).
struct Scrubber: View {
    let fraction: Double
    let onChange: (Double) -> Void
    let onEnd: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let f = min(max(fraction, 0), 1)
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.3)).frame(height: 2)
                Rectangle().fill(.white).frame(width: w * f, height: 2)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { onChange(min(max($0.location.x / w, 0), 1)) }
                .onEnded { onEnd(min(max($0.location.x / w, 0), 1)) })
        }
        .frame(height: 14)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(Int(fraction * 100)) percent")
    }
}

/// Follows Spotify's volume (`external`, which a change in the Spotify app moves) except while
/// the person drags; only their own release is sent, never a value that came in from Spotify.
private struct VolumePopover: View {
    let external: Double
    let onCommit: (Double) -> Void
    @State private var value: Double
    @State private var editing = false

    init(value: Double, onCommit: @escaping (Double) -> Void) {
        external = value
        self.onCommit = onCommit
        _value = State(initialValue: value)
    }

    var body: some View {
        Slider(value: $value, in: 0...1) { isEditing in
            editing = isEditing
            if !isEditing { onCommit(value) }
        }
        .frame(width: 140)
        .padding(12)
        .onChange(of: external) { _, new in
            if !editing { value = new }
        }
    }
}

/// The 2014 queue button: a thumbnail of the current art. Opens now playing.
private struct QueueThumbnail: View {
    let model: AppModel

    private var coverURL: URL? {
        model.coordinator.nowPlaying?.album?.images.last.flatMap { URL(string: $0.url) }
    }

    var body: some View {
        Button { model.toggleNowPlaying() } label: {
            thumbnail
                .frame(width: 30, height: 30)
                .clipped()
                .overlay(Rectangle().strokeBorder(.white.opacity(0.6), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Now playing and queue")
        .help("Now playing (\u{2318}U)")
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let coverURL {
            // Spotify's cover, shown unaltered.
            AsyncImage(url: coverURL) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                Color.white.opacity(0.1)
            }
        } else if model.coordinator.nowPlaying != nil, case .mesh(let colors) = model.blurSource, !colors.isEmpty {
            LinearGradient(colors: colors.map { Color($0) }, startPoint: .topLeading, endPoint: .bottomTrailing)
        } else {
            Image(systemName: Icons.queue)
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Rdio's heart for the playing song, at the volume icon's size: saves it to Spotify's Liked
/// Songs (white outline, red when saved). Right-click adds it to one of your Spotify playlists.
struct SaveTrackButton: View {
    let model: AppModel
    let track: Track
    /// False for the mini player: it skips the check when the heart's state is already known, so
    /// opening the strip doesn't ask Spotify again about the song the player bar just checked.
    var recheck = true

    private var saved: Bool { model.library.isSaved(track.uri) }
    private var myPlaylists: [SidebarPlaylist] { model.playlists.filter(\.editable) }
    /// When Spotify's daily limit blocks Liked Songs: the plain message, for the tooltip and the click.
    private var blockedMessage: String? {
        model.library.heartsBlockedUntil.map { UserFacingError.quotaBlocked(.hearts, until: $0).message }
    }

    var body: some View {
        Button {
            if let until = model.library.heartsBlockedUntil {
                model.library.lastError = .quotaBlocked(.hearts, until: until)
            } else {
                model.toggleFavorite(.track(track))
            }
        } label: {
            Image(systemName: saved ? "heart.fill" : "heart")
                .font(.system(size: 14))
                .foregroundStyle(saved ? Color(RdioTheme.Color.explicit) : .white)
                .opacity(blockedMessage == nil ? 1 : 0.5)
                .frame(width: 24, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(saved ? "Remove from Liked Songs" : "Add to Liked Songs")
        .accessibilityHint(blockedMessage ?? "")
        .help(blockedMessage ?? (saved ? "In your Liked Songs. Right-click to add to a playlist" : "Add to Liked Songs. Right-click to add to a playlist"))
        .contextMenu {
            if !myPlaylists.isEmpty {
                Menu("Add to playlist") {
                    ForEach(myPlaylists) { p in
                        Button(p.name) { model.addToPlaylist(p.id, uris: [track.uri]) }
                    }
                }
            }
        }
        // Spotify doesn't say whether a song is saved until asked: one check per song played.
        .task(id: track.uri) {
            guard recheck || !model.library.isSavedKnown(track.uri) else { return }
            await model.library.checkSaved([track.uri])
        }
    }
}
