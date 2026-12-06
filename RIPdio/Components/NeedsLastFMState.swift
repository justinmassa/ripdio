import SwiftUI

/// Stands in for a Last.fm-powered section when no key is stored (or Last.fm refused it): one
/// line and a button to Settings. Never an error alert or an empty grid.
struct NeedsLastFMState: View {
    let model: AppModel
    var invalidKey = false

    var body: some View {
        HStack(spacing: 12) {
            Text(invalidKey ? "Last.fm didn't accept your key. Check it in Settings." : "Connect Last.fm to turn this on")
                .font(.system(size: 13))
                .foregroundStyle(Color.rdio(.textSecondary))
            Button { model.navigate(.settings) } label: {
                RdioButtonLabel(title: "Open settings")
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 24)
    }
}
