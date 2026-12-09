import SwiftUI
import RIPdioKit

/// The setup wizard: welcome, Spotify, ListenBrainz (skippable), rAIdio (optional), done. Drawn as a
/// card over the dimmed window on first launch, and again from Settings ("Run setup again").
struct OnboardingFlow: View {
    enum Step: Int, CaseIterable {
        case welcome, spotify, listenBrainz, ai, done

        var title: String {
            switch self {
            case .welcome: "Welcome to RIPdio"
            case .spotify: "Connect Spotify"
            case .listenBrainz: "Connect ListenBrainz"
            case .ai: "Set up rAIdio"
            case .done: "You're all set"
            }
        }
    }

    let model: AppModel
    @State private var step: Step = .welcome
    @State private var spotify: CheckResult?
    @State private var listenBrainz: CheckResult?
    @State private var ai: CheckResult?
    @State private var contentHeight: CGFloat = 300
    static let maxContentHeight: CGFloat = 520

    var body: some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea().onTapGesture {}
            VStack(alignment: .leading, spacing: 0) {
                header
                Color.rdio(.hairline).frame(height: 1)
                ScrollView {
                    content
                        .padding(.horizontal, 28)
                        .padding(.vertical, 20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(GeometryReader { g in
                            Color.clear.preference(key: ContentHeightKey.self, value: g.size.height)
                        })
                }
                // Fit short steps; long ones scroll inside the card's maximum height.
                .frame(height: contentHeight)
                .onPreferenceChange(ContentHeightKey.self) { contentHeight = min($0, Self.maxContentHeight) }
                Color.rdio(.hairline).frame(height: 1)
                footer
            }
            .frame(width: 640)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.rdio(.page)))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(ShellColor.popoverBorder, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .shadow(color: .black.opacity(0.3), radius: 20, y: 8)
            .padding(.vertical, 24)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        .onAppear {
            #if DEBUG
            if let s = PreviewSetup.onboardingStep { step = s }
            #endif
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            Text(step.title)
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(Color.rdio(.textPrimary))
            Spacer()
            if step != .welcome && step != .done {
                Text("Step \(step.rawValue) of 3")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.rdio(.textSecondary))
            }
        }
        .padding(.horizontal, 28)
        .frame(height: 60)
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .welcome: WelcomeContent()
        case .spotify: SpotifyStep(model: model, result: $spotify)
        case .listenBrainz: ListenBrainzStep(model: model, result: $listenBrainz)
        case .ai: AIStep(model: model, result: $ai)
        case .done: DoneContent(model: model, spotify: spotify, listenBrainz: listenBrainz, ai: ai)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if step == .welcome || step == .spotify {
                Button("Set up later") { model.showOnboarding = false }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
            } else if step != .done {
                RdioButton(title: "Back") { go(-1) }
            }
            Spacer()
            switch step {
            case .welcome:
                BlueButton(title: "Get started") { go(1) }.keyboardShortcut(.defaultAction)
            case .spotify:
                if spotify != .ok { SetupNote(text: "Check passes before you continue.") }
                BlueButton(title: "Continue", enabled: spotify == .ok) { go(1) }.keyboardShortcut(.defaultAction)
            case .listenBrainz:
                RdioButton(title: "Skip") { listenBrainz = nil; go(1) }
                BlueButton(title: "Continue", enabled: listenBrainz == .ok) { go(1) }.keyboardShortcut(.defaultAction)
            case .ai:
                RdioButton(title: "Skip") { ai = nil; go(1) }
                BlueButton(title: "Continue", enabled: ai == .ok) { go(1) }.keyboardShortcut(.defaultAction)
            case .done:
                BlueButton(title: "Start listening") { model.finishOnboarding() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 28)
        .frame(height: 56)
    }

    private func go(_ delta: Int) {
        step = Step(rawValue: step.rawValue + delta) ?? step
    }
}

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct WelcomeContent: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(scheme == .dark ? "WordmarkWhite" : "Wordmark")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(height: 44)
                .accessibilityLabel("RIPdio")
            Text("RIPdio brings back the 2014 Rdio app, playing through your own Spotify account.")
                .font(.system(size: 15))
                .foregroundStyle(Color.rdio(.textPrimary))
                .fixedSize(horizontal: false, vertical: true)
            Text("Setup takes about ten minutes. Here's what you'll need:")
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textSecondary))
            VStack(alignment: .leading, spacing: 8) {
                bullet("Spotify Premium, and the Spotify app for Mac installed and signed in")
                bullet("A free Spotify developer app (the next step walks you through it)")
                bullet("Optional: a free ListenBrainz account, so RIPdio can suggest music from what you play")
                bullet("Optional: a key from an AI provider, for rAIdio and AI recommendations")
            }
            Text("Your keys stay in your Mac's Keychain. Nothing is sent to RIPdio's makers.")
                .font(.system(size: 12))
                .foregroundStyle(Color.rdio(.textSecondary))
        }
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(Color.rdio(.accent)).frame(width: 5, height: 5).offset(y: -2)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textPrimary))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct DoneContent: View {
    let model: AppModel
    let spotify: CheckResult?
    let listenBrainz: CheckResult?
    let ai: CheckResult?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("RIPdio is ready. Pick an album and press play.")
                .font(.system(size: 15))
                .foregroundStyle(Color.rdio(.textPrimary))
            row("Spotify", spotify, skipped: "Not checked")
            // Check saves the username before it runs, so Skip after a Check can still leave one
            // stored: say so rather than "Skipped" while RIPdio uses it.
            row("ListenBrainz", listenBrainz, skipped: listenBrainzSaved
                ? "Saved, not checked. Change it any time in Settings."
                : "Skipped. Add it any time in Settings.")
            row("rAIdio", ai, skipped: "Skipped. Add a key any time in Settings.")
            SetupNote(text: "Change any of this later in Settings, from the menu under your name. \u{201C}How RIPdio works\u{201D} there explains what each service does.")
        }
    }

    private var listenBrainzSaved: Bool {
        !model.isPreview && !(Settings().listenBrainzUsername ?? "").isEmpty
    }

    private func row(_ name: String, _ result: CheckResult?, skipped: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.rdio(.textPrimary))
                .frame(width: 90, alignment: .leading)
            if result == nil {
                Text(skipped).font(.system(size: 13)).foregroundStyle(Color.rdio(.textSecondary))
            } else {
                CheckResultLine(result: result, okText: "Connected")
            }
        }
    }
}

#if DEBUG
/// DEBUG `-RIPdioPreviewOnboarding welcome|spotify|listenbrainz|ai|done` opens the wizard at a step.
enum PreviewSetup {
    static var onboardingStep: OnboardingFlow.Step? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "-RIPdioPreviewOnboarding"), i + 1 < args.count else { return nil }
        return switch args[i + 1] {
        case "spotify": .spotify
        case "listenbrainz": .listenBrainz
        case "ai": .ai
        case "done": .done
        default: .welcome
        }
    }
}
#endif
