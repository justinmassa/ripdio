import SwiftUI
import RIPdioKit

/// "How RIPdio works": plain-language notes on each service RIPdio uses, what goes where, what
/// stays on this Mac, and credits. Every link opens in the default browser.
struct HowItWorksView: View {
    let model: AppModel
    @Environment(\.colorScheme) private var scheme

    /// The source repository. Nil until the project is published; the license link shows instead.
    static let repository: URL? = nil
    static let disclaimer = "RIPdio is an unofficial fan tribute. It is not affiliated with or endorsed by Rdio, Pandora, SiriusXM or Spotify."

    var body: some View {
        PageScroll {
            VStack(alignment: .leading, spacing: 0) {
                Image(scheme == .dark ? "WordmarkWhite" : "Wordmark")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(height: 40)
                    .accessibilityLabel("RIPdio")
                    .padding(.bottom, 10)
                Text("How RIPdio works")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(Color.rdio(.textPrimary))
                Text("RIPdio is a Mac app that looks like Rdio did in 2014 and plays music through your own Spotify account. Here is every service it talks to, and why.")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.rdio(.textSecondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                spotify
                listenBrainz
                apple
                musicBrainz
                raidio
                onYourMac
                credits
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.leading, 40)
            .padding(.trailing, 40)
            .padding(.top, 26)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var spotify: some View {
        section("Spotify") {
            SpotifyLogo(onLight: scheme != .dark)
                .padding(.leading, -SpotifyLogo.height / 2)
            para("Your music, library and playlists are your Spotify account's. RIPdio signs in to Spotify in your browser and plays through the Spotify app on your Mac, which it opens in the background, so playback follows Spotify's own rules and needs Premium.")
            para("The \u{201C}Out this week\u{201D} albums on New Releases come from a Spotify search for new albums.")
            para("Spotify only lets a small number of people use each developer app, so every RIPdio user brings their own free one. That's the Client ID you pasted in setup. Album art and song details are shown as Spotify sends them, with a link back to Spotify.")
            links([("Spotify for Developers", SetupLinks.spotifyDevelopers),
                   ("Your Spotify developer app", SetupLinks.spotifyApp(clientID: model.spotifyClientID))])
        }
    }

    private var listenBrainz: some View {
        section("ListenBrainz") {
            para("Trending, Recommendations, Browse, Stations and similar artists come from ListenBrainz, a free, open listening history run by the nonprofit MetaBrainz Foundation. If you add your ListenBrainz username, RIPdio can also use your own listening: your top artists and recent tracks. RIPdio only reads from ListenBrainz; it never posts anything to your profile.")
            para("Listening data from ListenBrainz and MusicBrainz.")
            links([("listenbrainz.org", SetupLinks.listenBrainz), ("musicbrainz.org", SetupLinks.musicBrainz)])
        }
    }

    private var apple: some View {
        section("Apple") {
            para("The blurred background behind the player bar uses album art found with the iTunes Search API, never Spotify's artwork. To find it, RIPdio sends Apple the playing album's barcode (UPC), artist and title, as Spotify lists them. The \u{201C}Most played\u{201D} albums on New Releases come from Apple Music's public RSS feed for your country. Neither needs an account.")
            para("Album art and charts courtesy of Apple.")
            links([("iTunes Search API", URL(string: "https://performance-partners.apple.com/search-api")!),
                   ("Apple Music RSS feeds", URL(string: "https://rss.marketingtools.apple.com")!)])
        }
    }

    private var musicBrainz: some View {
        section("MusicBrainz and the Cover Art Archive") {
            para("When iTunes has no match, RIPdio sends the playing album's barcode (UPC), as Spotify lists it, to MusicBrainz, then fetches the matching cover from the Cover Art Archive.")
            para("MusicBrainz is an open music encyclopedia whose core data is CC0 public domain. Both are used only for the background art; the images belong to their rights holders.")
            para("Release data from MusicBrainz. Cover images from the Cover Art Archive.")
            links([("musicbrainz.org", URL(string: "https://musicbrainz.org")!),
                   ("coverartarchive.org", URL(string: "https://coverartarchive.org")!)])
        }
    }

    private var raidio: some View {
        let settings = Settings()
        let kind = settings.aiProvider
        let configured = AppModel.isAIProviderSetUp(settings: settings) { model.secrets.get($0) }
        return section("rAIdio") {
            para(configured ? "You chose \(kind.displayName) as your AI provider." : "You haven't set up an AI provider. rAIdio stays off until you add a key (or your server's address) in Settings.")
            para("Sent to your AI provider: only what you type, including the words about your taste you add in Settings, and a summary of your ListenBrainz listening if you connected it. Never sent: anything from Spotify, including your library, playlists, songs, search results or artwork. rAIdio finds the suggested songs on Spotify itself, on this Mac. Requests use your own AI account, which may charge you.")
            if let url = SetupLinks.aiProvider(kind) {
                links([(kind.displayName, url)])
            }
        }
    }

    private var onYourMac: some View {
        section("What stays on your Mac") {
            para("Your Spotify Client ID and sign-in, your ListenBrainz token and your AI key are kept in your Mac's Keychain. Your queue, play history and caches are files on this Mac. RIPdio has no servers and sends nothing to its makers: no analytics, no accounts, no tracking.")
        }
    }

    private var credits: some View {
        section("Credits") {
            para(Self.disclaimer)
            para("Rdio's design was the work of a team that included Wilson Miner, Ryan Sims, Geoff Koops and Mike Towber. RIPdio is made in admiration of it; every icon and graphic here is redrawn.")
            para("RIPdio is open source under the MIT license.")
            if let repo = Self.repository {
                links([("Source code", repo), ("MIT license", URL(string: "https://opensource.org/license/mit")!)])
            } else {
                links([("MIT license", URL(string: "https://opensource.org/license/mit")!)])
            }
        }
    }

    // MARK: - Pieces

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Color.rdio(.hairline).frame(height: 1).padding(.bottom, 6)
            SetupSectionTitle(text: title)
            content()
        }
        .padding(.top, 22)
    }

    private func para(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Color.rdio(.textPrimary))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func links(_ items: [(String, URL)]) -> some View {
        HStack(spacing: 18) {
            ForEach(items, id: \.0) { WebLink(title: $0.0, url: $0.1) }
        }
    }
}
