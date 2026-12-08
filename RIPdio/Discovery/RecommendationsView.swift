import SwiftUI
import RIPdioKit

/// Recommendations (spec 5.5): albums picked for you, 20 at a time with "More recommendations".
///
/// Spotify is all RIPdio needs; ListenBrainz and an AI key are both optional. Recommendations need
/// one of two things: an AI key plus a few words about your taste, or a ListenBrainz account with
/// some listening history. With both, your AI picks from your real listening (best). With only
/// ListenBrainz, they are ListenBrainz's own picks. With neither, the page explains the two ways in.
/// Albums you already saved are skipped on this Mac; the AI's one-line reason is the tile's hover text.
struct RecommendationsView: View {
    let model: AppModel
    private var discovery: DiscoveryModel { model.discovery }
    private var key: String { DiscoveryModel.recommendationsKey }

    var body: some View {
        let inputs = discovery.recommendationInputs()
        let feed = discovery.recommendations
        let albums = feed?.list.albums ?? []
        let state = discovery.state(key)
        DiscoveryPage(model: model, title: "Recommendations") {
            if state == .needsAIConsent {
                DisclosureCard(title: "Before your AI picks albums",
                               keyLine: "Recommendations use the AI key you added in Settings. Your provider may charge you for each request.",
                               footer: "RIPdio finds the suggested albums on Spotify itself, on this Mac, and skips the ones you already saved.",
                               accept: { Task { await discovery.acceptAIConsentAndLoad() } })
                    .padding(.top, 8)
            } else if case .needsListenBrainz(let reason) = state {
                NeedsListenBrainzState(model: model, reason: reason, message: Self.needsMessage(reason, inputs))
            } else if albums.isEmpty {
                if Self.showsLoading(state: state, hasBatch: feed != nil) {
                    DiscoveryStatusNote(model: model, state: .loading)
                } else {
                    RecommendationsEmptyState(model: model,
                                              thinTaste: Self.thinTaste(discovery.recommendationTasteThin, inputs))
                }
            } else {
                if let feed { SourceNote(lines: Self.sourceLines(feed.source, inputs)) }
                AlbumGrid(model: model, albums: albums) { feed?.reason(for: $0) }
                if discovery.canLoadMore(key) {
                    MoreButton(title: "More recommendations", loading: discovery.loadingMore.contains(key)) {
                        Task { await discovery.moreRecommendations() }
                    }
                }
            }
        }
        .task { await discovery.loadRecommendations(generate: true) }
    }

    /// "Loading…" only while a load runs, or before the first one starts. A finished load with
    /// nothing to show (or a failed one) gets the empty state with "Try again" instead.
    static func showsLoading(state: LoadState, hasBatch: Bool) -> Bool {
        switch state {
        case .loading: true
        case .idle: !hasBatch
        default: false
        }
    }

    /// Suggest describing your taste when the AI had little to go on: no typed taste and no
    /// ListenBrainz top artists or albums. Typed taste only reaches an AI, so only with one set up.
    static func thinTaste(_ reported: Bool?, _ inputs: RecommendationInputs) -> Bool {
        guard inputs.aiConfigured else { return false }
        return reported ?? inputs.taste.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Under the title: where these came from, and the one thing that would make them better.
    static func sourceLines(_ source: RecommendationSource, _ inputs: RecommendationInputs) -> [String] {
        let hasUser = !(inputs.username ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        switch source {
        case .ai where hasUser:
            return ["Picked by your AI from your ListenBrainz listening"]
        case .ai:
            return ["Picked by your AI from the taste you described",
                    "Add your ListenBrainz username in Settings and your AI picks from what you actually play."]
        case .listenBrainz:
            return ["From ListenBrainz",
                    "Add an AI key in Settings and your AI picks from your ListenBrainz listening, with a reason for each."]
        }
    }

    /// Spells out the rule when there is nothing to go on: either ListenBrainz with some history,
    /// or an AI key plus typed taste; both together is best.
    static func needsMessage(_ reason: NeedsListenBrainz, _ inputs: RecommendationInputs) -> String? {
        let typed = !inputs.taste.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        switch reason {
        case .missing where inputs.aiConfigured:
            return "Your AI needs something to go on. Add a few words about your taste in Settings, or your ListenBrainz username so it can pick from what you play. Both together work best."
        case .missing:
            return "RIPdio needs only Spotify. ListenBrainz and an AI key are both optional, but Recommendations need one of them: a ListenBrainz account with some listening history, or an AI key plus a few words about your taste. Both together work best."
        case .notReady where inputs.aiConfigured && !typed:
            return NeedsListenBrainzState.text(.notReady) + " Or add a few words about your taste in Settings for your AI to work from."
        case .unknownUser, .notReady:
            return nil
        }
    }
}

/// A finished load with no albums: say so plainly and offer another try; when the AI had little
/// to go on, point to the taste box in Settings.
private struct RecommendationsEmptyState: View {
    let model: AppModel
    let thinTaste: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("No recommendations yet.")
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textSecondary))
            RdioButton(title: "Try again") { Task { await model.discovery.retryRecommendations() } }
            if thinTaste {
                Text("Describe your taste in Settings and your AI has more to go on.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.rdio(.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 520, alignment: .leading)
                    .padding(.top, 8)
                RdioButton(title: "Open settings") { model.navigate(.settings) }
            }
        }
        .padding(.vertical, 24)
    }
}

/// Secondary lines under the page title.
private struct SourceNote: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(lines, id: \.self) { line in
                Text(line)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.rdio(.textSecondary))
            }
        }
        .padding(.top, -8)
        .padding(.bottom, 20)
    }
}
