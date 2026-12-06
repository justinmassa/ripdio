import SwiftUI
import RIPdioKit

/// Rdio's bordered header button: white-to-#f5f7fa fill, #b8c3c9 border, 3pt corners, 13pt label.
struct RdioButton: View {
    let title: String
    var symbol: String?
    var caret = false
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) { RdioButtonLabel(title: title, symbol: symbol, caret: caret) }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.5)
    }
}

struct RdioButtonLabel: View {
    let title: String
    var symbol: String?
    var caret = false

    var body: some View {
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
            }
            if !title.isEmpty { Text(title).font(.system(size: 13)) }
            if caret {
                Image(systemName: Icons.caret).font(.system(size: 7, weight: .bold))
            }
        }
        .foregroundStyle(Color.rdio(.textPrimary))
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(BorderedFill().clipShape(RoundedRectangle(cornerRadius: 3)))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(ShellColor.controlBorder, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

/// Small grey caps section label ("ALBUMS", "UP NEXT").
struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: RdioTheme.Metric.sectionHeaderSize))
            .foregroundStyle(Color.rdio(.textSecondary))
    }
}

/// The heart: grey outline, Rdio red when saved.
struct HeartButton: View {
    let saved: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: saved ? "heart.fill" : "heart")
                .font(.system(size: 13))
                .foregroundStyle(saved ? Color(RdioTheme.Color.explicit) : ShellColor.controlIcon)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(saved ? "Remove from Liked Songs" : "Add to Liked Songs")
        .help(saved ? "In your Spotify Liked Songs (albums: your Spotify Library)" : "Save to Spotify: Liked Songs for songs, your Library for albums")
    }
}

/// White play circle with a blue triangle (hover on tiles and rows). Fixed colors: it reads as a
/// white button in both light and dark mode.
struct PlayCircle: View {
    var size: CGFloat = 36
    var outlined = false

    var body: some View {
        ZStack {
            Circle().fill(Color.white)
            if outlined { Circle().strokeBorder(Color.rdio(.hairline), lineWidth: 1) }
            Image(systemName: Icons.play)
                .font(.system(size: size * 0.36))
                .foregroundStyle(Color(RdioTheme.Color.accent))
                .offset(x: size * 0.04)
        }
        .frame(width: size, height: size)
        .shadow(color: outlined ? .clear : .black.opacity(0.25), radius: 2, y: 1)
    }
}

enum Durations {
    /// 245000 → "4:05"
    static func short(_ ms: Int) -> String {
        let s = max(ms, 0) / 1000
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Total for a header: "(3:23:42)" style, hours only when needed.
    static func long(_ ms: Int) -> String {
        let s = max(ms, 0) / 1000
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func songs(_ n: Int) -> String { n == 1 ? "1 song" : "\(n) songs" }
}
