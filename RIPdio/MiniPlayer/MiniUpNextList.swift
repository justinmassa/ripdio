import SwiftUI
import RIPdioKit

/// The flip side's sizes. The top row is the strip's own height, so the cover stays put.
enum MiniUpNextMetric {
    static let rowHeight = CGFloat(MiniPlayerLayout.rowHeight)
    static let hairline = CGFloat(MiniPlayerLayout.hairline)
    static let bottomPadding = CGFloat(MiniPlayerLayout.bottomPadding)
    /// The spec's "next 5 songs".
    static let limit = MiniPlayerLayout.maxLines
}

/// What the flip side lists, worked out from the coordinator's state alone (no Spotify calls).
@MainActor
enum MiniUpNext {
    struct Row: Identifiable {
        let id: String
        let title: String
        /// A song's length, or a queued item's subtitle.
        let detail: String
        let isSong: Bool
        let accessibilityLabel: String
        let play: () -> Void
    }

    enum Content {
        /// Whole-playlist playback: RIPdio can't see Spotify's song list.
        case spotifyPicks
        /// A station is playing: its songs are picked as it goes, so a line saying so, then the
        /// queued items after it.
        case station([Row])
        /// Nothing follows the current song (or nothing with details, once they're settled).
        case nothing
        /// The rows to show. Empty while the current item's songs are still loading.
        case rows([Row])
    }

    /// How many entries to look at before dropping songs without details, so the list still
    /// fills to five.
    private static let lookahead = 15

    static func content(for model: AppModel) -> Content {
        let coordinator = model.coordinator
        if coordinator.contextURI != nil { return .spotifyPicks }
        let queue = coordinator.queue
        // Queued items with songs, in queue order (`upcoming` skips empty ones the same way).
        let itemRows = queue.upNext.filter { !$0.trackURIs.isEmpty }.map { itemRow($0, coordinator) }
        // Nothing current: `upcoming` lists nothing either.
        guard let current = queue.current else { return .nothing }
        if case .station = current.kind {
            return .station(Array(itemRows.prefix(MiniUpNextMetric.limit - 1)))
        }
        let entries = queue.upcoming(limit: lookahead)
        var laterSongs = false
        let songRows: [Row] = entries.compactMap { entry in
            guard case .song(let index, let uri) = entry else { return nil }
            laterSongs = true
            // A song whose details aren't loaded is skipped, never shown made up.
            guard let track = model.queueDetails.track(for: uri, in: current) else { return nil }
            let length = Durations.short(track.durationMs)
            return Row(id: "song-\(current.id.uuidString)-\(index)", title: track.name, detail: length,
                       isSong: true, accessibilityLabel: "Play \(track.name), \(length)") {
                coordinator.jump(toTrack: index)
            }
        }
        // Still loading the current item's songs: keep a blank line rather than show the queued
        // items first and push them down when the names arrive.
        if laterSongs, songRows.isEmpty, !model.queueDetails.isSettled(for: current) { return .rows([]) }
        let rows = Array((songRows + itemRows).prefix(MiniUpNextMetric.limit))
        return rows.isEmpty ? .nothing : .rows(rows)
    }

    private static func itemRow(_ item: QueueItem, _ coordinator: PlaybackCoordinator) -> Row {
        Row(id: item.id.uuidString, title: item.title, detail: item.subtitle,
            isSong: false, accessibilityLabel: "Play \(item.title)") {
            // No queue call plays a waiting item in place: take it out of up next and play it
            // now (the playing item goes to history, as with any plain play).
            coordinator.remove(id: item.id)
            coordinator.play(item, gesture: .plain)
        }
    }

    /// The flip side's window height (`MiniPlayerLayout.windowHeight`): the strip row, the
    /// hairline, the lines and a little space.
    static func height(for content: Content) -> CGFloat {
        let lines: Int
        switch content {
        case .spotifyPicks, .nothing: lines = 1
        case .station(let rows): lines = 1 + rows.count
        case .rows(let rows): lines = max(rows.count, 1)
        }
        return CGFloat(MiniPlayerLayout.windowHeight(flipped: true, lines: lines))
    }
}

/// The mini player's flip side: the strip's top row (`leading`, which carries the cover that flips
/// back) beside the "UP NEXT" header, a hairline, then the next songs. Clicking one plays it.
struct MiniUpNextList<Leading: View>: View {
    let content: MiniUpNext.Content
    @ViewBuilder let leading: Leading

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                leading
                Text("UP NEXT")
                    .font(.system(size: RdioTheme.Metric.sectionHeaderSize))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.leading, 12)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            .frame(height: MiniPlayerMetric.height)
            Rectangle()
                .fill(.white.opacity(0.25))
                .frame(height: MiniUpNextMetric.hairline)
                .padding(.horizontal, 12)
                .accessibilityHidden(true)
            lines
            Spacer(minLength: MiniUpNextMetric.bottomPadding)
        }
        .frame(width: MiniPlayerMetric.width, height: MiniUpNext.height(for: content), alignment: .top)
    }

    @ViewBuilder private var lines: some View {
        switch content {
        case .spotifyPicks:
            message("Spotify picks the next song")
        case .station(let rows):
            message("The station picks the next song")
            ForEach(rows) { MiniUpNextRow(row: $0) }
        case .nothing:
            message("Nothing up next")
        case .rows(let rows):
            if rows.isEmpty {
                // Still loading the current item's songs: keep the line's space, show nothing.
                Color.clear.frame(height: MiniUpNextMetric.rowHeight)
            } else {
                ForEach(rows) { MiniUpNextRow(row: $0) }
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.white.opacity(0.6))
            .padding(.horizontal, 16)
            .frame(height: MiniUpNextMetric.rowHeight, alignment: .leading)
    }
}

/// One line of the flip side: a song's name and length, or a queued item's title over its
/// subtitle. The whole line is the play button.
private struct MiniUpNextRow: View {
    let row: MiniUpNext.Row
    @State private var hover = false

    var body: some View {
        Button(action: row.play) {
            HStack(spacing: 0) {
                if row.isSong {
                    Text(row.title)
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 12)
                    Text(row.detail)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.title)
                            .font(.system(size: 12))
                            .foregroundStyle(.white)
                        if !row.detail.isEmpty {
                            Text(row.detail)
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .lineLimit(1)
                    .truncationMode(.tail)
                    Spacer(minLength: 12)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: MiniUpNextMetric.rowHeight)
            .background(.white.opacity(hover ? 0.08 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(row.accessibilityLabel)
    }
}
