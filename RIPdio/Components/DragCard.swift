import SwiftUI
import RIPdioKit

/// What follows the cursor while dragging an album or song (Rdio: a translucent white card with
/// the art, title and track count).
struct DragCard: View {
    let artURL: URL?
    let title: String
    let subtitle: String
    let count: String?

    var body: some View {
        HStack(spacing: 12) {
            ArtImage(url: artURL).frame(width: 50, height: 50)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14))
                    .foregroundStyle(Color(RdioTheme.Color.textPrimary))
                Text(subtitle).font(.system(size: 12))
                    .foregroundStyle(Color(RdioTheme.Color.textSecondary))
            }
            .lineLimit(1)
            Spacer(minLength: 24)
            if let count {
                Text(count).font(.system(size: 12))
                    .foregroundStyle(Color(RdioTheme.Color.textSecondary))
            }
        }
        .padding(8)
        .frame(width: 320)
        .background(Color.white.opacity(0.82))
        .overlay(Rectangle().strokeBorder(Color(RdioTheme.Color.hairline), lineWidth: 1))
    }
}
