import SwiftUI
import RIPdioKit

/// rAIdio (spec 6): describe a vibe, get a playable Rdio track list, refine it, save it. An Rdio
/// page, not a chat: one prompt field, a status line, then the list.
struct RAIdioView: View {
    let model: AppModel

    var body: some View {
        // Without Spotify (no Client ID, or signed out) nothing can be found or played, so no AI
        // request is worth paying for.
        if !model.isSpotifyConfigured || !model.isSignedIn {
            RoutePlaceholder(model: model)
        } else {
            panelBody
        }
    }

    private var panelBody: some View {
        @Bindable var panel = model.raidio
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: Icons.sparkle)
                        .font(.system(size: 18, weight: .light))
                        .foregroundStyle(Color.rdio(.accent))
                    PageTitle(text: "rAIdio")
                }
                if panel.keyMissing {
                    NeedsAIKeyState(model: model)
                } else {
                    Text("Describe what you want to hear. rAIdio picks the songs and finds them on Spotify.")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.rdio(.textSecondary))
                        .padding(.bottom, 14)
                    RAIdioField(placeholder: "Rainy Sunday cooking, 90s trip-hop, nothing obvious",
                                text: $panel.prompt, button: "Make playlist", symbol: Icons.sparkle,
                                enabled: !panel.isThinking) { panel.submit() }
                    status(panel)
                    if let result = panel.result { results(result, panel: panel) }
                }
            }
            .pagePadding()
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay {
            if panel.showDisclosure {
                RAIdioDisclosure(accept: { panel.acceptDisclosure() }, decline: { panel.declineDisclosure() })
            }
        }
        .onAppear { panel.refreshKeyState() }
    }

    @ViewBuilder private func status(_ panel: RAIdioPanelModel) -> some View {
        if panel.isThinking {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Thinking\u{2026}")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.rdio(.textSecondary))
            }
            .padding(.top, 14)
        }
        if let problem = panel.problem {
            HStack(spacing: 12) {
                Text(problem.message)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.rdio(.textPrimary))
                if problem.needsSettings {
                    Button { model.navigate(.settings) } label: { RdioButtonLabel(title: "Open settings") }
                        .buttonStyle(.plain)
                }
            }
            .padding(.top, 14)
        }
    }

    @ViewBuilder private func results(_ result: RAIdioResult, panel: RAIdioPanelModel) -> some View {
        @Bindable var panel = panel
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(result.summary)
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(Color.rdio(.textPrimary))
                .lineLimit(1)
            Text(Durations.songs(result.tracks.count))
                .font(.system(size: 12))
                .foregroundStyle(Color.rdio(.textSecondary))
        }
        .padding(.top, 28)
        .padding(.bottom, 12)
        HStack(spacing: 10) {
            RdioButton(title: "Play all", symbol: "play.fill") { playAll(result) }
            Spacer(minLength: 24)
            RAIdioInput(placeholder: "Playlist name", text: $panel.saveName, width: 220)
            RdioButton(title: panel.isSaving ? "Saving\u{2026}" : panel.savedCurrent ? "Saved" : "Save to Spotify",
                       enabled: panel.canSave) {
                panel.save { await model.refreshLibrary() }
            }
        }
        if let name = panel.savedAs {
            Text("Saved to your Spotify playlists as \u{201C}\(name)\u{201D}.")
                .font(.system(size: 12))
                .foregroundStyle(Color.rdio(.textSecondary))
                .padding(.top, 8)
        }
        RAIdioField(placeholder: "More like this, less like that\u{2026}", text: $panel.refineText,
                    button: "Refine", symbol: nil, enabled: !panel.isThinking) { panel.refine() }
            .padding(.top, 18)
            .padding(.bottom, 8)
        VStack(spacing: 0) {
            ForEach(Array(result.tracks.enumerated()), id: \.element.uri) { i, track in
                TrackRow(model: model, track: track, number: i + 1)
            }
        }
    }

    private func playAll(_ result: RAIdioResult) {
        let uris = result.tracks.map(\.uri)
        guard !uris.isEmpty else { return }
        // A list of songs: the `.track` kind plays its URIs in order and never loads anything by id.
        let item = QueueItem(kind: .track(id: "raidio-\(UUID().uuidString)"), title: result.summary,
                             subtitle: "rAIdio", artURL: QueueItemArt.url(result.tracks.first?.album?.images ?? []),
                             trackURIs: uris)
        model.coordinator.play(item, gesture: PlayGesture.current())
    }
}

/// A single-line Rdio input with its button on the right.
private struct RAIdioField: View {
    let placeholder: String
    @Binding var text: String
    let button: String
    let symbol: String?
    let enabled: Bool
    let submit: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            RAIdioInput(placeholder: placeholder, text: $text, width: nil, submit: submit)
            RdioButton(title: button, symbol: symbol,
                       enabled: enabled && !text.trimmingCharacters(in: .whitespaces).isEmpty, action: submit)
        }
        .frame(maxWidth: 680, alignment: .leading)
    }
}

private struct RAIdioInput: View {
    let placeholder: String
    @Binding var text: String
    let width: CGFloat?
    var submit: (() -> Void)?

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Color.rdio(.textSecondary)))
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(Color.rdio(.textPrimary))
            .onSubmit { submit?() }
            .padding(.horizontal, 10)
            .frame(width: width, height: 28)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .background(RoundedRectangle(cornerRadius: 3).fill(ShellColor.field))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(ShellColor.controlBorder, lineWidth: 1))
            .accessibilityLabel(placeholder)
    }
}

/// No AI key: one line and a button to Settings, never an error.
private struct NeedsAIKeyState: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            Text(Settings().aiProvider == .compatible
                 ? "Add your AI server\u{2019}s address in Settings to use rAIdio"
                 : "Add an AI key in Settings to use rAIdio")
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textSecondary))
            Button { model.navigate(.settings) } label: { RdioButtonLabel(title: "Open settings") }
                .buttonStyle(.plain)
        }
        .padding(.vertical, 24)
    }
}
