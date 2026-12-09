import SwiftUI
import RIPdioKit

/// Rdio's remote-control bar, shown while Spotify plays on another device (spec 5.9).
struct RemoteBar: View {
    let deviceName: String
    let playHere: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: Icons.remote)
                .font(.system(size: 14))
                .foregroundStyle(Color.rdio(.textSecondary))
            Text("Playing on \(deviceName)")
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textPrimary))
                .lineLimit(1)
            Spacer(minLength: 12)
            BarButton(title: "PLAY HERE INSTEAD", action: playHere)
        }
        .modifier(BarChrome())
    }
}

/// The same bar while RIPdio has stopped following its queue: the user picked something else in
/// the Spotify app (or its keyboard keys did), so RIPdio mirrors Spotify and its queue waits.
/// "Back to my queue" plays the interrupted queue song again from where it was (review I5).
struct FollowingSpotifyBar: View {
    let backToQueue: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: Icons.followingSpotify)
                .font(.system(size: 14))
                .foregroundStyle(Color.rdio(.textSecondary))
                .accessibilityHidden(true)
            Text("Spotify is playing something else")
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textPrimary))
                .lineLimit(1)
            Spacer(minLength: 12)
            BarButton(title: "BACK TO MY QUEUE", action: backToQueue)
        }
        .modifier(BarChrome())
    }
}

/// Rdio's blue bar button.
private struct BarButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .kerning(0.4)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.2), radius: 0, y: -1)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(
                    LinearGradient(colors: [ShellColor.blueButtonTop, Color(RdioTheme.Color.accent)],
                                   startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(ShellColor.blueButtonBorder, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The bar's size, background and top hairline, above the player bar.
private struct BarChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 30)
            .frame(height: 42)
            .frame(maxWidth: .infinity)
            .background(Color.rdio(.toolbar))
            .overlay(alignment: .top) { ShellColor.toolbarHairline.frame(height: 1) }
    }
}
