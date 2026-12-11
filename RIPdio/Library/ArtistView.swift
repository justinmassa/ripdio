import SwiftUI
import RIPdioKit

/// An artist page (spec 5.9): header with "Play station", then the discography grid grouped
/// Albums / Singles & EPs / Appears on.
struct ArtistView: View {
    let model: AppModel
    let id: String
    @State private var artist: Artist?
    @State private var sections: [ArtistDiscography.Section] = []
    @State private var albumsProblem: UserFacingError?
    @State private var albumsLoaded = false
    /// Why the artist itself didn't load (its own limit, the sign-in, the connection).
    @State private var headerProblem: UserFacingError?
    /// Website and bio (owner polish 2026-12-10); nothing shows when none was found.
    @State private var about: (id: String, value: ArtistAbout)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let a = artist {
                    CatalogHeader(
                        title: a.name, byline: "Artist",
                        detail: a.genres.prefix(3).joined(separator: ", ").capitalizedFirst,
                        uri: a.uri,
                        art: { ArtImage(url: QueueItemArt.url(a.images)) },
                        buttons: {
                            RdioButton(title: "Play station", symbol: "dot.radiowaves.left.and.right",
                                       enabled: !model.isBuildingStation) {
                                model.startStation(.artist(name: a.name))
                            }
                            PlusMenuButton(model: model, target: .artist(a))
                        })
                    if let about, about.id == a.id { ArtistAboutView(artistID: a.id, about: about.value) }
                } else {
                    PageNote(text: headerProblem?.message ?? "Loading\u{2026}")
                }
                if artist != nil {
                    if let albumsProblem {
                        PageNote(text: albumsProblem.message)
                    } else if albumsLoaded, sections.isEmpty {
                        PageNote(text: "Spotify lists no albums for this artist.")
                    }
                }
                ForEach(sections, id: \.title) { section in
                    Text(section.title)
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(Color.rdio(.textPrimary))
                        .padding(.top, 28)
                        .padding(.bottom, 16)
                    TileGrid {
                        ForEach(section.albums, id: \.id) { AlbumTile.album($0, model: model) }
                    }
                }
            }
            .pagePadding()
            .padding(.bottom, 40)
        }
        .task(id: id) { await load() }
        // Its own task: never holds up the discography, and runs for a page kept from earlier too.
        .task(id: artist?.id) { await loadAbout() }
        // Spotify's limit lifted while this page said it couldn't load: load it once more.
        .task(id: model.quotaLifts) {
            if albumsProblem?.isQuotaMessage == true || headerProblem?.isQuotaMessage == true { await load() }
        }
    }

    private func loadAbout() async {
        guard let a = artist, let source = model.artistAbout else { return }
        let found = await source.about(spotifyArtistID: a.id, name: a.name)
        guard !Task.isCancelled else { return }
        about = found.map { (a.id, $0) }
    }

    private func load() async {
        // Read in full earlier this session: shown at once, no request (second review I2).
        if let kept = model.artistPages.entry(id: id) {
            artist = kept.artist
            sections = kept.discography.sections
            albumsProblem = nil
            headerProblem = nil
            albumsLoaded = true
            return
        }
        headerProblem = nil
        sections = []
        albumsProblem = nil
        albumsLoaded = false
        let loaded: Artist
        do {
            loaded = try await model.catalog.artist(id: id)
        } catch {
            guard !Task.isCancelled else { return }
            // Says why (its own limit, the sign-in, the connection), and reloads after a lift (M8).
            headerProblem = UserFacingError.precise(error)
                ?? UserFacingError(message: "Couldn\u{2019}t load this artist. Try again in a moment.")
            return
        }
        artist = loaded
        // Nothing asked while Spotify's allowance for this endpoint is spent; any failure is said
        // on the page instead of showing an empty discography (F73/F24).
        let catalog = model.catalog, id = id
        let d = await ArtistDiscography.load(
            blockedUntil: model.api.quota.blockedUntil(path: DiscoveryService.artistAlbumsEndpoint)) { group, offset in
            try await catalog.artistAlbums(id: id, groups: [group], offset: offset)
        }
        guard !Task.isCancelled else { return }
        sections = d.sections
        albumsProblem = d.problem
        albumsLoaded = true
        model.artistPages.store(id: id, artist: loaded, discography: d)
    }
}

/// Rdio's artist bio: grey 13 pt text under the header, three lines with "More" to open it in place
/// and "Less" to close it (owner polish), then one small line with the "From Wikipedia" credit
/// (CC BY-SA; links to the article) and the artist's own website. Links open in the default browser.
private struct ArtistAboutView: View {
    let artistID: String
    let about: ArtistAbout
    @State private var expansion = ArtistBioExpansion()
    /// The bio's height at three lines and whole, to tell whether three lines cut it short.
    @State private var limitedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    private static let lessURL = URL(string: "ripdio-bio:less")!

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let bio = about.bio { bioText(bio) }
            if about.bio != nil && about.wikipediaPage != nil || about.website != nil {
                HStack(spacing: 12) {
                    if about.bio != nil, let page = about.wikipediaPage {
                        Link("From Wikipedia", destination: page)
                            .foregroundStyle(Color.rdio(.accent))
                            .help(page.absoluteString)
                    }
                    if let site = about.website {
                        Link("Website", destination: site)
                            .foregroundStyle(Color.rdio(.accent))
                            .help(site.host ?? site.absoluteString)
                    }
                }
                .font(.system(size: 11))
            }
        }
        .frame(maxWidth: 640, alignment: .leading)
        .padding(.top, 18)
        .onChange(of: artistID, initial: true) { _, id in expansion.show(artistID: id) }
    }

    private var truncated: Bool { fullHeight > limitedHeight + 1 }

    @ViewBuilder private func bioText(_ bio: String) -> some View {
        let control = expansion.control(truncated: truncated)
        Text(control == .less ? Self.withLess(bio) : AttributedString(bio))
            .font(.system(size: 13))
            .foregroundStyle(Color.rdio(.textSecondary))
            .lineSpacing(3)
            .lineLimit(expansion.lineLimit)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            // "Less" is a link at the end of the open bio; it folds it, opening nothing.
            .environment(\.openURL, OpenURLAction { url in
                guard url == Self.lessURL else { return .systemAction }
                expansion.toggle()
                return .handled
            })
            .background(HeightReader { limitedHeight = $0 })
            .background(
                // The whole bio at the same width, unseen, to know whether three lines cut it.
                Text(bio)
                    .font(.system(size: 13))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(HeightReader { fullHeight = $0 })
                    .hidden(),
                alignment: .topLeading)
            .overlay(alignment: .bottomTrailing) {
                if control == .more {
                    // The fade covers the text's own ellipsis, so the button carries one.
                    Button { expansion.toggle() } label: {
                        Text("\u{2026} ").foregroundStyle(Color.rdio(.textSecondary))
                            + Text("More").foregroundStyle(Color.rdio(.accent))
                    }
                        .buttonStyle(.plain)
                        .font(.system(size: 13))
                        .padding(.leading, 28)
                        .background(
                            LinearGradient(stops: [.init(color: Color.rdio(.page).opacity(0), location: 0),
                                                   .init(color: Color.rdio(.page), location: 0.45)],
                                           startPoint: .leading, endPoint: .trailing))
                        .accessibilityLabel("Show the whole bio")
                }
            }
    }

    /// The bio with a " Less" link at its end.
    private static func withLess(_ bio: String) -> AttributedString {
        var less = AttributedString(" Less")
        less.link = lessURL
        less.foregroundColor = Color.rdio(.accent)
        return AttributedString(bio) + less
    }
}

/// Reports its view's height when it appears and changes.
private struct HeightReader: View {
    let report: (CGFloat) -> Void

    var body: some View {
        GeometryReader { g in
            Color.clear
                .onAppear { report(g.size.height) }
                .onChange(of: g.size.height) { _, h in report(h) }
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
