import Foundation

/// New Releases' clean-up (F26): one card per release, and no compilations.
///
/// Spotify's `tag:new` and the artist albums page return separate IDs for the explicit, clean and
/// regional copies of one album, and for its standard and deluxe editions. Labels also tag
/// multi-artist collections ("80 Pieces for Classical Piano", a "Presents: ... Christmas") as
/// `album`, so `album_type` alone lets them through.
public enum NewReleaseFilter {
    /// More credited artists than this reads as a compilation, not one artist's album.
    static let maxArtists = 3

    /// A various-artists collection: Spotify's own `compilation` type, an artist named
    /// "Various Artists", more than three credited artists, or a title in a compilation's
    /// pattern ("<curator> Presents: ...", "80 Pieces for ...", "Greatest Hits").
    public static func isCompilation(_ a: Album) -> Bool {
        if a.albumType.lowercased() == "compilation" { return true }
        if a.artists.count > maxArtists { return true }
        if a.artists.contains(where: { TitleNormalizer.normalize($0.name) == "various artists" }) { return true }
        let title = a.name
        let patterns = [
            #"\bpresents\s*:"#,                                            // "Tiny Harris Presents: ..."
            #"^\s*\d+\s+(pieces|songs|tracks|hits|classics|greatest)\b"#,  // "80 Pieces for Classical Piano"
            #"\bgreatest\s+hits\b"#,
        ]
        return patterns.contains { title.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    /// The release a card stands for: its first artist and its title, both normalized with
    /// edition marks dropped ("FRESH (Deluxe)" is "FRESH"). A title that normalizes to nothing
    /// (only symbols) keeps its raw name, so two such albums by one artist stay apart.
    static func releaseKey(_ a: Album) -> String {
        let artist = a.artists.first.map { TitleNormalizer.normalize($0.name) } ?? ""
        let normalized = TitleNormalizer.normalize(a.name)
        let title = normalized.isEmpty ? a.name.lowercased() : normalized
        return artist + "|" + title
    }

    /// Each release once, in the first copy's place. Of the copies, the one with the most songs is
    /// kept (the fuller edition), the first on a tie.
    public static func dedupe(_ albums: [Album]) -> [Album] {
        var out: [Album] = []
        var at: [String: Int] = [:]
        for a in albums {
            let key = releaseKey(a)
            if let i = at[key] {
                if a.totalTracks > out[i].totalTracks { out[i] = a }
            } else {
                at[key] = out.count
                out.append(a)
            }
        }
        return out
    }

    /// Full albums only (`album_type` "album"), no compilations, each release once.
    public static func clean(_ albums: [Album]) -> [Album] {
        dedupe(albums.filter { SpotifyNewReleases.isAlbum($0) && !isCompilation($0) })
    }
}

extension NewReleaseSections {
    /// Each section without compilations and each release once, in only its first section (the
    /// same album under another ID or edition included). Used on fresh results and on the copy
    /// painted from disk, so a list cached before this rule is cleaned at once. The album-type
    /// rule stays with the sources that already had it ("Popular new albums" never had it).
    public func cleaned() -> NewReleaseSections {
        var seen = Set<String>()
        func pass(_ albums: [Album]) -> [Album] {
            NewReleaseFilter.dedupe(albums.filter { !NewReleaseFilter.isCompilation($0) })
                .filter { seen.insert(NewReleaseFilter.releaseKey($0)).inserted }
        }
        var out = self
        out.fromYourArtists = pass(fromYourArtists)
        out.outThisWeek = pass(outThisWeek)
        out.popular = pass(popular)
        return out
    }
}
