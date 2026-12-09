import SwiftUI
import RIPdioKit

/// Wizard step 2 (skippable): a ListenBrainz username and, optionally, its token.
struct ListenBrainzStep: View {
    let model: AppModel
    @Binding var result: CheckResult?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("ListenBrainz is a free, open listening history run by the nonprofit MetaBrainz Foundation. RIPdio reads it to suggest music. It never posts anything.")
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
            SetupNote(text: "This step is optional. Adding it lets RIPdio suggest music from what you actually play, and gives rAIdio a feel for your taste. You can skip it and add it later in Settings.")
            NumberedStep(1, "Create a free ListenBrainz account (it uses a MusicBrainz login).") {
                RdioButton(title: "Open ListenBrainz", symbol: "arrow.up.right") {
                    SetupLinks.open(SetupLinks.listenBrainzSignUp)
                }
            }
            NumberedStep(2, "In ListenBrainz, connect Spotify so it records what you play from now on.") {
                RdioButton(title: "Open ListenBrainz's Spotify page", symbol: "arrow.up.right") {
                    SetupLinks.open(SetupLinks.listenBrainzConnectSpotify)
                }
            }
            NumberedStep(3, "To bring in your past listening, download your extended streaming history from Spotify's privacy page, then import it on ListenBrainz's import page. Spotify can take a few days to send the file.") {
                HStack(spacing: 10) {
                    RdioButton(title: "Open Spotify's privacy page", symbol: "arrow.up.right") {
                        SetupLinks.open(SetupLinks.spotifyPrivacy)
                    }
                    RdioButton(title: "Open ListenBrainz's import page", symbol: "arrow.up.right") {
                        SetupLinks.open(SetupLinks.listenBrainzImport)
                    }
                }
            }
            NumberedStep(4, "Type your ListenBrainz username here. Adding your token is optional; it lets RIPdio confirm the username is yours.") {
                VStack(alignment: .leading, spacing: 8) {
                    ListenBrainzControls(model: model, result: $result)
                    WebLink(title: "Where to find your token", url: SetupLinks.listenBrainzToken)
                }
            }
            SetupNote(text: "A new ListenBrainz account starts with no listens. That's fine: Check passes, and your history builds up as you play.")
            SetupNote(text: "Recommendations need either an AI key plus a few words about your taste, or a ListenBrainz account with some listening history. Both is best.")
        }
    }
}

/// Username, optional token and Check. Shared by the wizard and Settings.
struct ListenBrainzControls: View {
    let model: AppModel
    @Binding var result: CheckResult?
    @State private var username = ""
    @State private var token = ""
    @State private var saved = false
    @State private var saveError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SetupTextField(placeholder: "ListenBrainz username", text: $username, width: 220, onSubmit: { save() })
                    .accessibilityLabel("ListenBrainz username")
                RdioButton(title: "Save") { save() }
            }
            SecretInput(placeholder: "Token (optional)", text: $token, isSaved: saved, remove: {
                model.secrets.remove(.listenBrainzToken)
                saved = false
                result = nil
            }, onSubmit: { save() })
            .accessibilityLabel("ListenBrainz token")
            if let saveError { SetupNote(text: saveError) }
            CheckButton(result: $result, okText: "ListenBrainz is connected") {
                // A failed save leaves nothing new stored: checking now could report the old
                // settings as "connected", so show the save error instead.
                guard save() else {
                    return .problem(message: Self.saveFailed, fix: "Try again.")
                }
                let stored = model.secrets.get(.listenBrainzToken) ?? ""
                return await model.setupChecks.listenBrainz(username: username, token: stored.isEmpty ? nil : stored)
            }
        }
        .onAppear {
            saved = model.secrets.has(.listenBrainzToken)
            username = model.isPreview ? "" : (Settings().listenBrainzUsername ?? "")
        }
    }

    static let saveFailed = "Couldn't save to your Keychain."

    /// Saves the username and token; false (with the error shown) when the Keychain refused.
    @discardableResult
    private func save() -> Bool {
        do {
            // An empty token field means "keep the saved token"; Remove clears it.
            let new = token.trimmingCharacters(in: .whitespacesAndNewlines)
            try model.saveListenBrainz(username: username, token: new.isEmpty ? (model.secrets.get(.listenBrainzToken) ?? "") : new)
            token = ""
            saved = model.secrets.has(.listenBrainzToken)
            saveError = nil
            return true
        } catch {
            saveError = "Couldn't save the token to your Keychain. Try again."
            return false
        }
    }
}
