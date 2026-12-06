import SwiftUI
import RIPdioKit

/// Artist names as links, like Rdio's: each name opens that artist's page. Built as one
/// AttributedString so a long line still truncates as text; `artistLinkHandler` turns the
/// `ripdio-artist://<id>` links into navigation.
enum ArtistLinks {
    static let scheme = "ripdio-artist"

    /// "Name, Name" with each name linked, then `suffix` as plain text. Keeps the surrounding
    /// text's color (links are not drawn in the accent color) and underlines nothing.
    static func text(_ artists: [ArtistRef], suffix: String = "") -> AttributedString {
        var out = AttributedString()
        for (i, artist) in artists.enumerated() {
            if i > 0 { out += AttributedString(", ") }
            var name = AttributedString(artist.name)
            if !artist.id.isEmpty, let url = URL(string: "\(scheme)://\(artist.id)") {
                name.link = url
            }
            out += name
        }
        out += AttributedString(suffix)
        return out
    }

    static func artistID(_ url: URL) -> String? {
        guard url.scheme == scheme, let id = url.host(), !id.isEmpty else { return nil }
        return id
    }
}

extension View {
    /// Opens the artist page for `ArtistLinks` links inside this view; `then` runs after (e.g.
    /// closing now playing). Other links open as usual.
    func artistLinkHandler(_ model: AppModel, then: @escaping () -> Void = {}) -> some View {
        environment(\.openURL, OpenURLAction { url in
            guard let id = ArtistLinks.artistID(url) else { return .systemAction }
            model.navigate(.artist(id: id))
            then()
            return .handled
        })
    }

    /// Link runs drawn in the given color instead of the accent color.
    func artistLinkColor(_ color: Color) -> some View { tint(color) }
}
