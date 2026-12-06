import SwiftUI
import RIPdioKit

/// Shown once, before rAIdio's first request: what goes to the AI provider, what never does,
/// and that it runs on the user's own AI account. Nothing is sent until "Continue".
struct RAIdioDisclosure: View {
    let accept: () -> Void
    let decline: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
                .onTapGesture {}
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    Image(systemName: Icons.sparkle)
                        .font(.system(size: 16, weight: .light))
                        .foregroundStyle(Color.rdio(.accent))
                    Text("Before you use rAIdio")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(Color.rdio(.textPrimary))
                }
                item(title: "What is sent to your AI provider",
                     text: "What you type, and your Last.fm listening history if you\u{2019}ve connected it.")
                item(title: "What is never sent",
                     text: "Nothing from Spotify: no library, playlists, songs or search results.")
                item(title: "Your own AI account",
                     text: "rAIdio uses the AI key you added in Settings. Your provider may charge you for each request.")
                Text("rAIdio finds the suggested songs on Spotify itself, on this Mac.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.rdio(.textSecondary))
                HStack(spacing: 10) {
                    Spacer()
                    RdioButton(title: "Not now", action: decline)
                        .keyboardShortcut(.cancelAction)
                    Button(action: accept) {
                        Text("Continue")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 14)
                            .frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 3).fill(ShellColor.blueButtonTop))
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(ShellColor.blueButtonBorder, lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.top, 4)
            }
            .padding(24)
            .frame(width: 440)
            .background(RoundedRectangle(cornerRadius: 4).fill(ShellColor.popover))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(ShellColor.popoverBorder, lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 18, y: 6)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }

    private func item(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.rdio(.textPrimary))
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
