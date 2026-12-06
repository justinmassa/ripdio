import SwiftUI

/// Stands in for Recommendations when ListenBrainz can't help yet: no username (and nothing else
/// to go on), a username ListenBrainz doesn't know, or an account it hasn't worked out yet. One
/// calm line and a button to Settings; never an error alert or an empty grid.
struct NeedsListenBrainzState: View {
    let model: AppModel
    let reason: NeedsListenBrainz
    /// The page's own wording when it needs to say more (Recommendations explains both ways in).
    var message: String?

    static func text(_ reason: NeedsListenBrainz) -> String {
        switch reason {
        case .missing: "Add your ListenBrainz username in Settings to get recommendations."
        case .unknownUser: "ListenBrainz doesn\u{2019}t know that username. Check it in Settings."
        case .notReady: "ListenBrainz hasn\u{2019}t worked out your recommendations yet. Check back tomorrow."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(message ?? Self.text(reason))
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 520, alignment: .leading)
            Button { model.navigate(.settings) } label: {
                RdioButtonLabel(title: "Open settings")
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 24)
    }
}
