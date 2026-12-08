import SwiftUI
import RIPdioKit

/// Settings, as a page in the content area: Spotify, ListenBrainz, your taste, rAIdio, Playback, Appearance and
/// "How RIPdio works". Every change applies at once; nothing needs a relaunch.
struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var spotify: CheckResult?
    @State private var listenBrainz: CheckResult?
    @State private var ai: CheckResult?
    @State private var appearance: AppearanceMode = .light

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 0) {
                Text("Settings")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(Color.rdio(.textPrimary))
                    .padding(.bottom, 8)
                section("Spotify") {
                    SpotifyConnectControls(model: model, result: $spotify)
                    HStack(spacing: 18) {
                        if model.userName != nil {
                            RdioButton(title: "Sign out") { model.signOut(); spotify = nil }
                        }
                        WebLink(title: "Your Spotify developer app",
                                url: SetupLinks.spotifyApp(clientID: model.spotifyClientID))
                    }
                    SpotifyUsageNote(quota: model.api.quota)
                }
                section("ListenBrainz") {
                    SetupNote(text: "Optional. Lets RIPdio suggest music from what you play, and gives rAIdio a feel for your taste.")
                    ListenBrainzControls(model: model, result: $listenBrainz)
                    WebLink(title: "Your ListenBrainz profile", url: SetupLinks.listenBrainz)
                }
                section("Your taste") {
                    TasteField(model: model)
                }
                section("rAIdio") {
                    AIControls(model: model, result: $ai)
                }
                section("Playback") {
                    Toggle(isOn: $model.autoPlay) {
                        labelled("AutoPlay", "When your queue runs out, keep playing similar music.")
                    }
                    .toggleStyle(.switch)
                    .fixedSize()
                    AdventurousnessSlider(value: $model.adventurousness)
                    Toggle(isOn: $model.miniPlayerFloats) {
                        labelled("Mini player stays on top of other windows",
                                 "Keeps the mini player (\u{2325}\u{2318}M) above other apps.")
                    }
                    .toggleStyle(.switch)
                    .fixedSize()
                }
                section("Appearance") {
                    Picker("Theme", selection: $appearance) {
                        Text("Light").tag(AppearanceMode.light)
                        Text("Dark").tag(AppearanceMode.dark)
                        Text("Match system").tag(AppearanceMode.system)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .onChange(of: appearance) { _, mode in
                        guard !model.isPreview else { return }
                        var s = Settings(); s.appearance = mode
                    }
                    Toggle(isOn: $model.modernChrome) {
                        labelled("Modern look", "A glass toolbar in place of the classic 2014 one.")
                    }
                    .toggleStyle(.switch)
                    .fixedSize()
                }
                section("About") {
                    Button { model.navigate(.howItWorks) } label: {
                        HStack {
                            labelled("How RIPdio works", "What each service does, what stays on your Mac, and credits.")
                            Spacer()
                            Image(systemName: Icons.forward)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(ShellColor.controlIcon)
                        }
                        .frame(width: 440)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    RdioButton(title: "Run setup again") { model.showOnboarding = true }
                }
            }
            .padding(.leading, 40)
            .padding(.trailing, 40)
            .padding(.top, 22)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            appearance = Settings().appearance
            #if DEBUG
            if let o = AppearanceMode.launchOverride(in: CommandLine.arguments) { appearance = o }
            #endif
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Color.rdio(.hairline).frame(height: 1).padding(.bottom, 6)
            SetupSectionTitle(text: title)
            content()
        }
        .padding(.top, 18)
        .frame(maxWidth: 640, alignment: .leading)
    }

    private func labelled(_ title: String, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.rdio(.textPrimary))
            Text(hint)
                .font(.system(size: 12))
                .foregroundStyle(Color.rdio(.textSecondary))
        }
    }
}

/// Spotify caps a development app's requests per day without publishing the number. Shows
/// today's count, and the reset time once the allowance is spent.
private struct SpotifyUsageNote: View {
    let quota: SpotifyQuota

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            if let until = quota.exhaustedUntil {
                SetupNote(text: "Requests to Spotify today: \(quota.requestsToday.formatted()). Spotify\u{2019}s daily limit is used up for some features until \(until.formatted(date: .abbreviated, time: .shortened)); everything else, including playing music, keeps working.")
            } else {
                SetupNote(text: "Requests to Spotify today: \(quota.requestsToday.formatted()). Spotify limits each developer account per day; listening itself doesn\u{2019}t count.")
            }
        }
    }
}

/// A few typed words about the listener's taste, saved on every edit and capped at 500 characters.
private struct TasteField: View {
    let model: AppModel
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Describe your taste (optional)")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.rdio(.textPrimary))
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .accessibilityLabel("Describe your taste")
                if text.isEmpty {
                    Text("Warm 70s soul, Krautrock, nothing too polished")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.rdio(.textSecondary))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 12)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: 440, height: 80)
            .background(RoundedRectangle(cornerRadius: 3).fill(Color.rdio(.page)))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.rdio(.hairline), lineWidth: 1))
            .onChange(of: text) { _, new in
                if new.count > Settings.tasteDescriptionLimit {
                    text = String(new.prefix(Settings.tasteDescriptionLimit))
                    return
                }
                model.saveTaste(new)
            }
            SetupNote(text: "Used for recommendations and rAIdio. Sent to your AI provider.")
        }
        .onAppear { text = model.isPreview ? "" : Settings().tasteDescription }
    }
}
