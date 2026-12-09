import SwiftUI
import RIPdioKit

/// Right half of now playing: the playing song with a speaker glyph, the "UP NEXT" header and
/// hairline, the current item with its songs numbered (click one to jump to it), then the
/// rest of the queue. Up next items drag to reorder, "x" removes and the up arrow moves to top;
/// the current item can't be moved. Every edit goes through the coordinator, which saves it.
struct UpNextList: View {
    let model: AppModel

    private var coordinator: PlaybackCoordinator { model.coordinator }
    private var queue: QueueModel { coordinator.queue }

    var body: some View {
        // The playing line and header sit above the List: a first row added after a List appears
        // leaves it scrolled past that row.
        VStack(alignment: .leading, spacing: 0) {
            playingLine
            header
            list
                // The List takes exactly the height left under the playing line and header, so
                // its last rows scroll into view above the player bar (F20).
                .frame(maxHeight: .infinity)
                .layoutPriority(1)
        }
        .padding(.top, 50)
        .padding(.trailing, 70)
        .frame(maxWidth: 640, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: queue.current?.id) { await model.queueDetails.load(for: queue.current) }
    }

    /// Changes once per item: when its songs arrive the List is rebuilt, since a macOS List can
    /// mis-size its content when rows of another height are inserted after it appeared (F20).
    /// Never per song, which would scroll the list back to the top at every track.
    private var listIdentity: String {
        guard let current = queue.current else { return "none" }
        let details = model.queueDetails
        return "\(current.id)-\(details.isSettled(for: current))-\(details.hasSongs(for: current))"
    }

    private var list: some View {
        List {
            if let current = queue.current {
                ItemRow(item: current)
                    .nowPlayingRow()
                ForEach(songs(of: current), id: \.index) { song in
                    SongRow(model: model, number: song.index + 1, track: song.track,
                            playing: song.index == queue.currentIndex) {
                        coordinator.jump(toTrack: song.index)
                    }
                    .nowPlayingRow()
                }
                if isLoadingSongs(of: current) {
                    note("Loading songs\u{2026}")
                }
            }
            if !queue.upNext.isEmpty {
                ForEach(queue.upNext) { item in
                    ItemRow(item: item,
                            moveToTop: { coordinator.moveToTop(id: item.id) },
                            remove: { coordinator.remove(id: item.id) })
                    .nowPlayingRow()
                }
                .onMove { coordinator.move(fromOffsets: $0, toOffset: $1) }
            } else if queue.isNothingUpNext {
                // Only when neither the current item nor the queue has anything left (F17).
                note("Nothing up next")
            }
            // Room under the last row, so it never sits flush on the player bar.
            Color.clear.frame(height: 24).nowPlayingRow()
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 1)
        .id(listIdentity)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.white.opacity(0.6))
            .padding(.top, 18)
            .padding(.leading, 14)
            .nowPlayingRow()
    }

    /// An album or playlist whose song names haven't arrived yet (only the playing song shows).
    private func isLoadingSongs(of item: QueueItem) -> Bool {
        switch item.kind {
        case .album, .playlist: !model.queueDetails.isSettled(for: item) && item.trackURIs.count > 1
        case .track, .station: false
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("UP NEXT")
                .font(.system(size: RdioTheme.Metric.sectionHeaderSize))
                .foregroundStyle(.white.opacity(0.8))
                .accessibilityAddTraits(.isHeader)
            Rectangle().fill(.white.opacity(0.25)).frame(height: 1)
        }
        .padding(.top, 26)
        .padding(.bottom, 6)
    }

    /// Keeps its height while Spotify hasn't reported the song yet, so nothing jumps.
    @ViewBuilder private var playingLine: some View {
        if let track = coordinator.nowPlaying {
            playingLine(track)
        } else {
            Color.clear.frame(height: 40)
        }
    }

    private func playingLine(_ track: Track) -> some View {
        HStack(spacing: 0) {
            Image(systemName: Icons.nowPlayingSpeaker)
                .font(.system(size: 15))
                .foregroundStyle(.white)
                .frame(width: 44, alignment: .center)
            Text(track.name)
                .font(.system(size: 17))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer(minLength: 16)
            Text(Durations.short(track.durationMs))
                .font(.system(size: 13).monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
            NowPlayingHeart(model: model, track: track)
                .padding(.leading, 10)
                .padding(.trailing, 8)
        }
        .frame(height: 40)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Playing \(track.name), \(Durations.short(track.durationMs))")
    }

    /// The current item's songs that have details, in queue order. Indexes, not URIs, mark the
    /// playing row and the jump target: a playlist can hold the same song twice.
    private func songs(of item: QueueItem) -> [(index: Int, track: Track)] {
        item.trackURIs.enumerated().compactMap { n, uri in
            let known = model.queueDetails.track(for: uri, in: item)
            let playing = coordinator.nowPlaying.flatMap { $0.uri == uri ? $0 : nil }
            return (known ?? playing).map { (n, $0) }
        }
    }
}

/// A queue item: thumbnail, name over its subtitle, and a pill with its song count. Up next
/// items also get the up arrow (move to top) and "x" (remove).
private struct ItemRow: View {
    let item: QueueItem
    var moveToTop: (() -> Void)?
    var remove: (() -> Void)?
    @State private var hover = false

    var body: some View {
        HStack(spacing: 0) {
            ArtImage(url: item.artURL)
                .frame(width: 40, height: 40)
                .padding(.leading, 44)
                .padding(.trailing, 14)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .lineLimit(1)
            Spacer(minLength: 12)
            Text(countLabel)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 8)
                .frame(height: 18)
                .overlay(Capsule().strokeBorder(.white.opacity(0.6), lineWidth: 1))
                .padding(.trailing, moveToTop == nil ? 14 : 10)
            if let moveToTop {
                glyph(Icons.moveToTop, label: "Move \(item.title) to the top", action: moveToTop)
            }
            if let remove {
                glyph(Icons.close, label: "Remove \(item.title) from up next", action: remove)
                    .padding(.trailing, 6)
            }
        }
        .frame(height: 58)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.title), \(countLabel)")
    }

    private var countLabel: String {
        if case .station = item.kind { return "Station" }
        return Durations.songs(item.trackURIs.count)
    }

    private func glyph(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(hover ? 0.9 : 0.45))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// A numbered song of the current item: white title, grey length. The playing one shows the
/// speaker glyph in place of its number. Click to play it.
private struct SongRow: View {
    let model: AppModel
    let number: Int
    let track: Track
    let playing: Bool
    let jump: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: jump) {
                HStack(spacing: 0) {
                    Group {
                        if playing {
                            Image(systemName: Icons.nowPlayingSpeaker).font(.system(size: 12))
                        } else {
                            Text("\(number)").font(.system(size: 13).monospacedDigit())
                        }
                    }
                    .foregroundStyle(.white.opacity(playing ? 1 : 0.6))
                    .frame(width: 44)
                    Text(track.name)
                        .font(.system(size: 14))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer(minLength: 16)
                    Text(Durations.short(track.durationMs))
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }
                .frame(height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playing ? "Playing \(track.name)" : "Play \(track.name), song \(number)")
            NowPlayingHeart(model: model, track: track, rowHovered: hover)
                .padding(.leading, 10)
                .padding(.trailing, 8)
        }
        .onHover { hover = $0 }
    }
}

/// The song rows' heart on the blur: white outline on hover, Rdio red once in Liked Songs (shown
/// without hovering so saved songs stand out). Same action as the album page's heart.
struct NowPlayingHeart: View {
    let model: AppModel
    let track: Track
    var rowHovered = true

    var body: some View {
        let saved = model.library.isSaved(track.uri)
        Button { model.toggleFavorite(.track(track)) } label: {
            Image(systemName: saved ? "heart.fill" : "heart")
                .font(.system(size: 13))
                .foregroundStyle(saved ? Color(RdioTheme.Color.explicit) : .white.opacity(0.8))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(rowHovered || saved ? 1 : 0)
        .allowsHitTesting(rowHovered || saved)
        .accessibilityLabel(saved ? "Remove from Liked Songs" : "Add to Liked Songs")
        .help(model.library.heartsBlockedUntil.map { UserFacingError.quotaBlocked(.hearts, until: $0).message }
              ?? (saved ? "In your Spotify Liked Songs" : "Add to Liked Songs"))
    }
}

private extension View {
    /// Rows sit straight on the blur: no insets, separators or row backgrounds.
    func nowPlayingRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}
