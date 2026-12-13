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
                needs
                spotify
                spotifyLimits
                listenBrainz
                wikipedia
                apple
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

    private var spotifyLimits: some View {
        section("Spotify's limits") {
            para("Spotify limits how many requests a hobby app like RIPdio can make per day. The number isn't published and it is per developer account. Each song RIPdio starts costs one request, including every next song of an album or playlist and Next (Spotify's own app would otherwise jump to the front each time); pausing, seeking and showing what plays cost none. If the limit is reached, songs still start, but Spotify's window may flash up. Settings shows today's count, and the time it comes back if the limit is reached.")
            para("Playlists you made or collaborate on work fully. Playlists made by other people, or by Spotify, play whole, but RIPdio can't show their song list. That is Spotify's rule since February 2026. Make your own copy in Spotify to see its songs.")
            para("Hearts save to Spotify: songs go to Liked Songs and albums to your Library. The only things stored just in RIPdio are your play queue and recently played.")
        }
    }

    private var needs: some View {
        section("What you need") {
            para("Spotify is the only thing you have to set up: Spotify Premium, the Spotify app on this Mac and a free Spotify developer app. ListenBrainz and an AI key are optional.")
            para("Without ListenBrainz, playback, Favorites (your Spotify Liked Songs, saved albums and followed artists), playlists, search, New Releases, Trending (Everyone), Browse and Stations all work. Everyone on Trending is ListenBrainz's public charts, and Stations use ListenBrainz's public similar-artist data. Neither needs an account.")
            para("Recommendations need one of two things: an AI key plus a few words about your taste, or a ListenBrainz account with some listening history. With both, your AI picks from your real history, which gives the best results. With neither, the Recommendations page explains these two options.")
        }
    }

    private var listenBrainz: some View {
        section("ListenBrainz and MusicBrainz") {
            para("ListenBrainz is a free, open listening history run by the nonprofit MetaBrainz Foundation. MusicBrainz is its open music encyclopedia. Their data is free to use (CC0).")
            para("What RIPdio reads from ListenBrainz: the public charts for Trending, and similar artists and top songs for Stations. If you add your ListenBrainz username, it also reads your own listening history and stats. RIPdio never posts listens to ListenBrainz and never sends it anything from Spotify.")
            para("What MusicBrainz gets: artist names, to find their IDs, and genre searches for Browse. On an artist page it also gets that artist's MusicBrainz ID, to find the artist's official website and Wikipedia article. When iTunes has no match for the blurred background art, RIPdio also sends the playing album's barcode (UPC), as Spotify lists it, and fetches the matching cover from the Cover Art Archive. Those images are used only for the blurred background and belong to their rights holders. For record labels: on an album page, the album's barcode (UPC) as Spotify lists it, or its artist and title when the barcode finds nothing, to learn its label; on a label page or label station, the label's MusicBrainz ID and the years being listed; and when you search, what you typed, to find labels. Album labels are kept on your Mac for 30 days.")
            para("To use your own listening: make a free ListenBrainz account (you sign in with a MusicBrainz login), connect Spotify inside ListenBrainz so it records what you play from now on, and optionally import your Spotify extended streaming history file. History builds up over days.")
            para("Listening data from ListenBrainz. Music data from MusicBrainz.")
            links([("listenbrainz.org", SetupLinks.listenBrainz),
                   ("musicbrainz.org", SetupLinks.musicBrainz),
                   ("metabrainz.org", URL(string: "https://metabrainz.org")!),
                   ("coverartarchive.org", URL(string: "https://coverartarchive.org")!)])
        }
    }

    private var wikipedia: some View {
        section("Wikipedia") {
            para("The short bio on an artist page comes from English Wikipedia. RIPdio asks only for the article MusicBrainz links to that artist, by its title, or by its Wikidata item when MusicBrainz names that instead (Wikidata then gives the title). Wikipedia and Wikidata get nothing else: no Spotify data, nothing about you. Bios and websites are kept on your Mac for 30 days. If nothing is found, the page shows nothing.")
            para("Bios are from Wikipedia, under CC BY-SA; \u{201C}More\u{201D} opens the full article.")
            links([("wikipedia.org", URL(string: "https://en.wikipedia.org")!),
                   ("wikidata.org", URL(string: "https://www.wikidata.org")!)])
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

    private var raidio: some View {
        let settings = Settings()
        let kind = settings.aiProvider
        let configured = AppModel.isAIProviderSetUp(settings: settings) { model.secrets.get($0) }
        return section("rAIdio") {
            para(configured ? "You chose \(kind.displayName) as your AI provider." : "You haven't set up an AI provider. rAIdio stays off until you add a key (or your server's address) in Settings.")
            para("Sent to your AI provider: only what you type, your taste description, and your ListenBrainz listening history if you added a username. Recommendations uses the same rules. Never sent: anything from Spotify, including your library, playlists, songs, search results or artwork. rAIdio finds the suggested songs on Spotify itself, on this Mac. Requests use your own AI account, which may charge you.")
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
