import Foundation

/// An artist page's discography (spec 5.9): Albums, Singles & EPs, Appears on, read 10 a page
/// (Development Mode's cap) up to a few pages per group, so a prolific artist costs at most six
/// requests a visit. Nothing is cached: a failed or blocked read is said on the page, never shown
/// as "no albums".
public struct ArtistDiscography: Sendable {
    public struct Section: Sendable {
        public var title: String
        public var albums: [Album]
    }

    /// Each group with the pages it may read (10 albums a page).
    public static let groups: [(title: String, group: AlbumGroup, pages: Int)] = [
        ("Albums", .album, 3), ("Singles & EPs", .single, 2), ("Appears on", .appearsOn, 1),
    ]

    public var sections: [Section] = []
    /// Why the page is empty or short: Spotify's daily limit (with when it comes back), or a
    /// failed read. Nil when every group answered (an artist with no albums is an answer).
    public var problem: UserFacingError?

    /// - Parameters:
    ///   - blockedUntil: when Spotify's allowance for `/artists/{id}/albums` comes back, nil when
    ///     it isn't spent. While blocked nothing is asked.
    ///   - fetchPage: one page of one group at an offset.
    public static func load(blockedUntil: Date?, now: Date = Date(),
                            fetchPage: @Sendable (AlbumGroup, Int) async throws -> Page<Album>) async -> ArtistDiscography {
        var out = ArtistDiscography()
        if let until = blockedUntil, until > now {
            out.problem = .quotaBlocked(.artistPages, until: until, now: now)
            return out
        }
        var seen: Set<String> = []
        for (title, group, pages) in groups {
            var albums: [Album] = []
            // Spotify's offsets count null rows too (`Page.rows`); an album already listed (in this
            // group or an earlier one) is never shown twice.
            var offset = 0
            do {
                for _ in 0..<pages {
                    let page = try await fetchPage(group, offset)
                    offset += page.rows
                    for album in page.items where seen.insert(album.id).inserted { albums.append(album) }
                    if page.next == nil || page.rows == 0 { break }
                }
            } catch {
                if !albums.isEmpty { out.sections.append(Section(title: title, albums: albums)) }
                if isCancellation(error) { return out }
                if case SpotifyError.rateLimited(let seconds, quotaExceeded: true) = error {
                    out.problem = .quotaBlocked(.artistPages, until: now.addingTimeInterval(TimeInterval(seconds)), now: now)
                    return out
                }
                if UserFacingError.isSignInRequired(error) || error is URLError {
                    out.problem = UserFacingError.precise(error)
                } else {
                    out.problem = UserFacingError(message: "Couldn\u{2019}t load this artist\u{2019}s albums. Try again in a moment.")
                }
                // A sign-in, permission or Premium failure is the same for every group: ask nothing
                // more. A network or server blip may be one group's only.
                if Self.stopsEveryGroup(error) { return out }
                continue
            }
            if !albums.isEmpty { out.sections.append(Section(title: title, albums: albums)) }
        }
        return out
    }

    static func stopsEveryGroup(_ error: Error) -> Bool {
        if UserFacingError.isSignInRequired(error) { return true }
        switch error {
        case SpotifyError.forbidden, SpotifyError.premiumRequired, SpotifyError.appOwnerPremiumRequired: return true
        default: return false
        }
    }
}
