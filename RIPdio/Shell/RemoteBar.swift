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
                .foregroundStyle(Color(RdioTheme.Color.textSecondary))
            Text("Playing on \(deviceName)")
                .font(.system(size: 13))
                .foregroundStyle(Color(RdioTheme.Color.textPrimary))
                .lineLimit(1)
            Spacer(minLength: 12)
            Button(action: playHere) {
                Text("PLAY HERE INSTEAD")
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
        .padding(.horizontal, 30)
        .frame(height: 42)
        .frame(maxWidth: .infinity)
        .background(Color(RdioTheme.Color.toolbar))
        .overlay(alignment: .top) { ShellColor.toolbarHairline.frame(height: 1) }
    }
}
