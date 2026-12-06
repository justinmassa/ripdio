import AppKit
import SwiftUI
import RIPdioKit

/// Spotify's full logo plus an "Open in Spotify" link, on album, artist and playlist headers and
/// in now playing. Spotify's rules: full logo (icon and wordmark), at least 70pt wide, clear space
/// of half the icon height, never recolored: black on RIPdio's white pages, white over dark art.
struct SpotifyAttribution: View {
    enum Background { case light, dark }

    let uri: String
    var background: Background = .light

    /// The SVG is 823x225; 80pt wide keeps the icon about 20pt tall, above the 70pt minimum width.
    static let logoWidth: CGFloat = 80
    private static let logoHeight: CGFloat = logoWidth * 225.25 / 823.46

    var body: some View {
        HStack(spacing: 14) {
            Image(background == .light ? "SpotifyLogoBlack" : "SpotifyLogoWhite")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: Self.logoWidth, height: Self.logoHeight)
                .padding(Self.logoHeight / 2)   // clear space: half the icon height
                .accessibilityLabel("Spotify")
            if let url = SpotifyLink.url(for: uri) {
                Link("Open in Spotify", destination: url)
                    .font(.system(size: 12))
                    .foregroundStyle(background == .light ? Color(RdioTheme.Color.accent) : .white)
            }
        }
        .fixedSize()
    }
}
