import Foundation
import Observation
import RIPdioKit

/// State behind the rAIdio panel: the prompt, the current list, refine, save, and the one-time
/// disclosure that has to be accepted before anything is sent.
@MainActor @Observable
final class RAIdioPanelModel {
    var prompt = ""
    var refineText = ""
    var saveName = ""
    private(set) var isThinking = false
    private(set) var isSaving = false
    private(set) var result: RAIdioResult?
    /// A one-line problem shown under the prompt; `needsSettings` adds an "Open settings" button.
    private(set) var problem: (message: String, needsSettings: Bool)?
    private(set) var savedAs: String?
    /// True once the current list is saved: one playlist per result, however often Save is pressed.
    private(set) var savedCurrent = false

    var canSave: Bool { result != nil && !savedCurrent && !isSaving && !isThinking }
    private(set) var keyMissing = false
    var showDisclosure = false

    @ObservationIgnored private let agent: RAIdioAgent
    @ObservationIgnored private let hasKey: () -> Bool
    @ObservationIgnored private let disclosureAccepted: () -> Bool
    @ObservationIgnored private let acceptDisclosureForever: () -> Void
    @ObservationIgnored private var pending: (() -> Void)?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var runID = UUID()

    static let targetCount = 25

    init(agent: RAIdioAgent, hasKey: @escaping () -> Bool,
         disclosureAccepted: @escaping () -> Bool = { Settings().raidioDisclosureAccepted },
         acceptDisclosure: @escaping () -> Void = { var s = Settings(); s.raidioDisclosureAccepted = true }) {
        self.agent = agent
        self.hasKey = hasKey
        self.disclosureAccepted = disclosureAccepted
        self.acceptDisclosureForever = acceptDisclosure
        keyMissing = !hasKey()
    }

    /// Re-reads the key (it may have been added in Settings since).
    func refreshKeyState() { keyMissing = !hasKey() }

    func submit() {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        gated { [agent] in try await agent.propose(prompt: text, targetCount: Self.targetCount) }
    }

    func refine() {
        let text = refineText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        gated { [agent] in try await agent.refine(text) }
    }

    func acceptDisclosure() {
        acceptDisclosureForever()
        showDisclosure = false
        let next = pending
        pending = nil
        next?()
    }

    func declineDisclosure() {
        showDisclosure = false
        pending = nil
    }

    /// Saves as a private playlist, then `onSaved` refreshes the sidebar.
    func save(onSaved: @escaping @MainActor () async -> Void) {
        guard canSave else { return }
        let name = saveName.trimmingCharacters(in: .whitespacesAndNewlines)
        isSaving = true
        problem = nil
        Task { [agent] in
            defer { isSaving = false }
            do {
                let playlist = try await agent.save(name: name)
                savedAs = playlist.name
                savedCurrent = true
                await onSaved()
            } catch {
                problem = ("Couldn\u{2019}t save the playlist to Spotify. Try again.", false)
            }
        }
    }

    // MARK: Running

    /// Nothing is sent until the disclosure has been accepted once.
    private func gated(_ op: @escaping @Sendable () async throws -> RAIdioResult) {
        // Return in a field submits even while a request is running; one at a time.
        guard !isThinking else { return }
        refreshKeyState()
        guard !keyMissing else { return }
        guard disclosureAccepted() else {
            pending = { [weak self] in self?.run(op) }
            showDisclosure = true
            return
        }
        run(op)
    }

    private func run(_ op: @escaping @Sendable () async throws -> RAIdioResult) {
        work?.cancel()
        let id = UUID()
        runID = id
        isThinking = true
        problem = nil
        work = Task {
            // Every exit clears "Thinking…", unless a newer run has taken over.
            defer { if runID == id { isThinking = false } }
            do {
                let r = try await op()
                guard !Task.isCancelled else { return }
                result = r
                saveName = r.summary
                savedAs = nil
                savedCurrent = false
                refineText = ""
            } catch is CancellationError {
                return
            } catch let error as RAIdioError {
                guard !Task.isCancelled else { return }
                if error == .noKey { keyMissing = true } else { problem = Self.describe(error) }
            } catch {
                guard !Task.isCancelled else { return }
                problem = ("Something went wrong. Try again.", false)
            }
        }
    }

    static func describe(_ error: RAIdioError) -> (String, Bool) {
        switch error {
        case .noKey: ("Add an AI key in Settings to use rAIdio", true)
        case .noModel: ("Choose a model for your AI provider in Settings.", true)
        case .noBaseURL: ("Add your AI server\u{2019}s address in Settings.", true)
        case .keyRejected: ("Your AI provider didn\u{2019}t accept the key. Check it in Settings.", true)
        case .blockedSpotifyData:
            ("rAIdio never sends Spotify links or data to your AI provider. Describe the music in your own words.", false)
        case .tooManySteps: ("rAIdio took too many steps. Try again, or describe it a little differently.", false)
        case .spotifyBusy: ("Spotify is busy. Try again in a moment.", false)
        case .noMatches: ("Couldn\u{2019}t find those songs on Spotify. Try describing it differently.", false)
        case .rateLimited: ("Your AI provider is busy or over its limit. Try again in a moment.", false)
        case .network: ("Couldn\u{2019}t reach your AI provider. Check your connection.", false)
        case .providerFailed, .badResponse: ("Your AI provider couldn\u{2019}t answer. Try again.", false)
        case .nothingToSave: ("Make a playlist first.", false)
        case .spotifyNotSignedIn: ("Sign in to Spotify first. rAIdio finds and plays its songs there.", true)
        }
    }
}
