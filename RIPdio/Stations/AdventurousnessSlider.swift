import SwiftUI

/// Rdio's adventurousness slider: Familiar on the left (your own artists), Adventurous on the
/// right (similar artists you don't have yet). Disabled and dimmed without a Last.fm key.
struct AdventurousnessSlider: View {
    @Binding var value: Double
    var enabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Adventurousness")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.rdio(.textPrimary))
            Slider(value: $value, in: 0...1)
                .tint(Color.rdio(.accent))
                .disabled(!enabled)
                .frame(width: 320)
                .accessibilityLabel("Adventurousness")
                .accessibilityValue("\(Int((value * 100).rounded())) percent")
            HStack {
                Text("Familiar")
                Spacer()
                Text("Adventurous")
            }
            .font(.system(size: 12))
            .foregroundStyle(Color.rdio(.textSecondary))
            .frame(width: 320)
        }
        .opacity(enabled ? 1 : 0.5)
    }
}
