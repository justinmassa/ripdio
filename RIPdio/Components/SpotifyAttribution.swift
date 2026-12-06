import AppKit
import SwiftUI
import RIPdioKit

/// Spotify's full logo plus an "Open in Spotify" link, on album, artist and playlist headers and
/// in now playing. Spotify's rules: full logo (icon and wordmark), at least 70pt wide, clear space
/// of half the icon height, never recolored: black on light pages, the white monochrome logo on
/// dark-mode pages and over dark art.
struct SpotifyAttribution: View {
    /// `.page` follows the page's appearance; `.dark` is for surfaces dark in both modes.
    enum Background { case page, dark }

    let uri: String
    var background: Background = .page
    @Environment(\.colorScheme) private var colorScheme

    private var onLight: Bool { background == .page && colorScheme == .light }

    /// The SVG is 823x225; 80pt wide keeps the icon about 20pt tall, above the 70pt minimum width.
    static let logoWidth: CGFloat = 80

    var body: some View {
        HStack(spacing: 14) {
            SpotifyLogo(onLight: onLight)
            if let url = SpotifyLink.url(for: uri) {
                Link("Open in Spotify", destination: url)
                    .font(.system(size: 12))
                    .foregroundStyle(background == .page ? Color.rdio(.accent) : .white)
            }
        }
        .fixedSize()
    }
}

/// Spotify's full logo alone (icon and wordmark), at the attribution size with its clear space.
/// Black on light pages, the white monochrome logo on dark ones; never recolored.
struct SpotifyLogo: View {
    let onLight: Bool

    var body: some View {
        Image(onLight ? "SpotifyLogoBlack" : "SpotifyLogoWhite")
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: SpotifyAttribution.logoWidth, height: Self.height)
            .padding(Self.height / 2)   // clear space: half the icon height
            .accessibilityLabel("Spotify")
    }

    static let height: CGFloat = SpotifyAttribution.logoWidth * 225.25 / 823.46
}
