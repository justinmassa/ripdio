import SwiftUI
import RIPdioKit

/// Wizard step 1: register a Spotify developer app, paste its Client ID, sign in, check.
struct SpotifyStep: View {
    let model: AppModel
    @Binding var result: CheckResult?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("RIPdio plays music through your own Spotify account. Spotify asks each person to register a free developer app first. It takes about five minutes, and you only do it once.")
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
            NumberedStep(1, "Open the Spotify developer dashboard and log in with your Spotify account. Accept the developer terms if Spotify asks.") {
                RdioButton(title: "Open developer dashboard", symbol: "arrow.up.right") {
                    SetupLinks.open(SetupLinks.spotifyDashboard)
                }
            }
            NumberedStep(2, "Click Create app. Any name and description will do, for example RIPdio.")
            NumberedStep(3, "Under Redirect URIs, paste this address exactly, then click Add.") {
                CopyValueRow(value: SpotifyAuth.redirectURI)
            }
            NumberedStep(4, "Under the APIs and SDKs you plan to use, tick Web API. Agree to the terms and click Save.")
            NumberedStep(5, "Open your new app, then User Management. Add your own name and the email address of your Spotify account, and save.")
            NumberedStep(6, "Go back to Basic Information, copy the Client ID and paste it here. Then click Sign in with Spotify and approve RIPdio in your browser.") {
                SpotifyConnectControls(model: model, result: $result, autoCheck: Self.autoCheck)
            }
            HStack(spacing: 12) {
                SetupNote(text: "You also need Spotify Premium and the Spotify app for Mac, opened once and signed in.")
                WebLink(title: "Get Spotify for Mac", url: SetupLinks.spotifyDownload)
            }
        }
    }
}

extension SpotifyStep {
    /// DEBUG `-RIPdioPreviewAutoCheck`: runs Check on appear, for screenshots of a result.
    static var autoCheck: Bool {
        #if DEBUG
        CommandLine.arguments.contains("-RIPdioPreviewAutoCheck")
        #else
        false
        #endif
    }
}

/// Client ID field, Sign in with Spotify (with a waiting state and Cancel) and Check. Shared by
/// the wizard and Settings.
struct SpotifyConnectControls: View {
    let model: AppModel
    @Binding var result: CheckResult?
    var autoCheck = false
    @State private var clientID = ""
    /// The Client ID as last saved (the Keychain value isn't observable).
    @State private var savedID = ""
    @State private var saveError: String?
    @State private var signIn: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SetupTextField(placeholder: "Client ID", text: $clientID, width: 300, onSubmit: save)
                    .accessibilityLabel("Spotify Client ID")
                RdioButton(title: "Save", enabled: trimmed != savedID) { save() }
            }
            if let saveError { SetupNote(text: saveError) }
            if signIn == nil {
                HStack(spacing: 12) {
                    BlueButton(title: model.userName == nil ? "Sign in with Spotify" : "Sign in again",
                               enabled: !trimmed.isEmpty) { startSignIn() }
                    if let name = model.userName {
                        Text("Signed in as \(name)")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.rdio(.textSecondary))
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for Spotify in your browser")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.rdio(.textPrimary))
                        RdioButton(title: "Cancel") { signIn?.cancel() }
                    }
                    SetupNote(text: "If the browser shows an error such as INVALID_CLIENT or an invalid redirect URI, check the Client ID here and the redirect URI in your Spotify app, then try again.")
                }
            }
            CheckButton(result: $result, okText: "Spotify is ready", autoRun: autoCheck) {
                save()
                return await model.setupChecks.spotify()
            }
        }
        .onAppear(perform: syncFromStore)
        // The wizard and Settings each hold a copy; re-read when the wizard closes.
        .onChange(of: model.showOnboarding) { syncFromStore() }
        // A different Client ID invalidates an earlier passing Check.
        .onChange(of: clientID) { if trimmed != savedID { result = nil } }
        // Leaving mid sign-in (Set up later, another page) stops waiting and frees the port.
        .onDisappear { signIn?.cancel() }
    }

    private var trimmed: String { clientID.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func syncFromStore() {
        clientID = model.spotifyClientID
        savedID = clientID
    }

    private func save() {
        do {
            try model.saveSpotifyClientID(clientID)
            clientID = trimmed
            savedID = trimmed
            saveError = nil
        } catch {
            saveError = "Couldn't save the Client ID to your Keychain. Try again."
        }
    }

    private func startSignIn() {
        save()
        result = nil
        signIn = Task {
            do {
                try await model.signInToSpotify()
                result = await model.setupChecks.spotify()
            } catch is CancellationError {
            } catch LoopbackError.cancelled {
            } catch LoopbackError.timedOut {
                result = .problem(message: "Spotify sign-in timed out", fix: SetupChecks.Fix.signIn)
            } catch LoopbackError.listenerFailed {
                result = .problem(message: "RIPdio couldn't listen for Spotify's reply",
                                  fix: "Quit any other copy of RIPdio, then sign in again")
            } catch {
                result = SetupChecks.spotifyProblem(error)
            }
            signIn = nil
        }
    }
}
