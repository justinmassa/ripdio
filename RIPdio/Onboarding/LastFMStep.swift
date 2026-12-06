import SwiftUI
import RIPdioKit

/// Wizard step 2 (skippable): a free Last.fm API key and, optionally, a username.
struct LastFMStep: View {
    let model: AppModel
    @Binding var result: CheckResult?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Last.fm powers Trending, Recommendations, Browse and Stations, and gives rAIdio a feel for your taste. The key is free. You can skip this and add it later in Settings.")
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
            NumberedStep(1, "Open Last.fm's API account page and log in. If you don't have a Last.fm account, sign up for a free one first.") {
                RdioButton(title: "Open Last.fm API page", symbol: "arrow.up.right") {
                    SetupLinks.open(SetupLinks.lastfmCreateAPI)
                }
            }
            NumberedStep(2, "Fill in a contact email and an application name such as RIPdio. Leave the callback URL and homepage blank, then submit.")
            NumberedStep(3, "Copy the API key (not the shared secret) and paste it here. Add your Last.fm username too if you want rAIdio to use your listening history.") {
                LastFMControls(model: model, result: $result)
            }
        }
    }
}

/// API key, optional username and Check. Shared by the wizard and Settings.
struct LastFMControls: View {
    let model: AppModel
    @Binding var result: CheckResult?
    @State private var key = ""
    @State private var username = ""
    @State private var saved = false
    @State private var saveError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SecretInput(placeholder: "API key", text: $key, isSaved: saved, remove: {
                model.secrets.remove(.lastfmAPIKey)
                model.discovery.refreshKeyPresence()
                saved = false
                result = nil
            }, onSubmit: save)
            .accessibilityLabel("Last.fm API key")
            HStack(spacing: 8) {
                SetupTextField(placeholder: "Username (optional)", text: $username, width: 200, onSubmit: save)
                    .accessibilityLabel("Last.fm username")
                RdioButton(title: "Save") { save() }
            }
            if let saveError { SetupNote(text: saveError) }
            CheckButton(result: $result, okText: "Last.fm is connected") {
                save()
                return await model.setupChecks.lastfm(key: model.secrets.get(.lastfmAPIKey) ?? "",
                                                      username: username)
            }
        }
        .onAppear {
            saved = model.secrets.has(.lastfmAPIKey)
            username = model.isPreview ? "" : (Settings().lastfmUsername ?? "")
        }
    }

    private func save() {
        do {
            // An empty key field means "keep the saved key"; Remove clears it.
            let newKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            try model.saveLastFM(key: newKey.isEmpty ? (model.secrets.get(.lastfmAPIKey) ?? "") : newKey,
                                 username: username)
            key = ""
            saved = model.secrets.has(.lastfmAPIKey)
            saveError = nil
        } catch {
            saveError = "Couldn't save the key to your Keychain. Try again."
        }
    }
}
