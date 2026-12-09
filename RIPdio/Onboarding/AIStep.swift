import SwiftUI
import RIPdioKit

/// Wizard step 3 (optional): an AI provider and key for rAIdio.
struct AIStep: View {
    let model: AppModel
    @Binding var result: CheckResult?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("rAIdio builds playlists from a sentence, like \u{201C}rainy Sunday cooking, 90s trip-hop\u{201D}. It uses your own AI account, which may charge you for each request. Skip this if you don't want it.")
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
            AIControls(model: model, result: $result)
            SetupNote(text: "rAIdio sends your AI provider only what you type, including the words about your taste you add in Settings, and, if you connected ListenBrainz, a summary of your listening history. Nothing from Spotify is ever sent.")
        }
    }
}

/// Provider, key, model and (for a compatible server) base URL, plus Check. Shared by the wizard
/// and Settings. Every change applies at once; rAIdio reads them on each request.
struct AIControls: View {
    let model: AppModel
    @Binding var result: CheckResult?
    @State private var kind: AIProviderKind = .anthropic
    @State private var key = ""
    @State private var saved = false
    @State private var aiModel = ""
    @State private var baseURL = ""
    @State private var urlError: String?
    @State private var saveError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Provider", selection: $kind) {
                ForEach(AIProviderKind.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.menu)
            .fixedSize()
            .onChange(of: kind) { _, k in
                if !model.isPreview { var s = Settings(); s.aiProvider = k }
                // Each provider keeps its own model.
                aiModel = model.isPreview ? "" : Settings().aiModel(for: k)
                key = ""
                saved = model.secrets.has(LLMProviders.secretKey(for: k))
                result = nil
            }
            HStack(spacing: 10) {
                SecretInput(placeholder: kind == .compatible ? "API key (optional)" : "API key",
                            text: $key, isSaved: saved, remove: {
                                model.secrets.remove(LLMProviders.secretKey(for: kind))
                                saved = false
                                result = nil
                            }, onSubmit: saveKey)
                .accessibilityLabel("\(kind.displayName) API key")
                if let url = SetupLinks.aiKeys(kind) { WebLink(title: "Get a key", url: url) }
            }
            HStack(spacing: 8) {
                SetupTextField(placeholder: LLMProviders.modelHint(for: kind),
                               text: $aiModel, width: 260, onSubmit: saveModel)
                    .accessibilityLabel("Model")
                RdioButton(title: "Save") { saveKey(); saveModel(); saveURL() }
            }
            if kind == .compatible {
                SetupTextField(placeholder: "Server address, like http://localhost:11434/v1",
                               text: $baseURL, width: 360, onSubmit: { saveURL() })
                    .accessibilityLabel("Server address")
                if let urlError { SetupNote(text: urlError).foregroundStyle(Color(RdioTheme.Color.explicit)) }
            }
            if let saveError { SetupNote(text: saveError) }
            CheckButton(result: $result, okText: "rAIdio is ready") {
                saveKey(); saveModel()
                guard saveURL() else {
                    return .problem(message: "That server address won't work", fix: CompatibleBaseURL.invalidMessage)
                }
                let stored = model.secrets.get(LLMProviders.secretKey(for: kind)) ?? ""
                return await model.setupChecks.ai(kind: kind, key: stored)
            }
        }
        .onAppear {
            let s = Settings()
            kind = model.isPreview ? .anthropic : s.aiProvider
            aiModel = model.isPreview ? "" : s.aiModel(for: kind)
            baseURL = model.isPreview ? "" : (s.compatibleBaseURL?.absoluteString ?? "")
            saved = model.secrets.has(LLMProviders.secretKey(for: kind))
        }
    }

    private func saveKey() {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        do {
            try model.saveAIKey(k, for: kind)
            key = ""
            saved = true
            saveError = nil
        } catch {
            saveError = "Couldn't save the key to your Keychain. Try again."
        }
    }

    private func saveModel() {
        guard !model.isPreview else { return }
        var s = Settings()
        s.setAIModel(aiModel.trimmingCharacters(in: .whitespacesAndNewlines), for: kind)
    }

    /// Saves the compatible server address if it is valid; false (and nothing saved) if not.
    @discardableResult
    private func saveURL() -> Bool {
        guard kind == .compatible else { return true }
        switch CompatibleBaseURL.validate(baseURL) {
        case .invalid:
            urlError = CompatibleBaseURL.invalidMessage
            return false
        case .empty:
            urlError = nil
            if !model.isPreview { var s = Settings(); s.compatibleBaseURL = nil }
        case .valid(let url):
            urlError = nil
            if !model.isPreview { var s = Settings(); s.compatibleBaseURL = url }
        }
        return true
    }
}
