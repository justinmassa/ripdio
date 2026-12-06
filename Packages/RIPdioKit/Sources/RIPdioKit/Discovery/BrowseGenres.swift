import Foundation

/// The genres offered on the Browse screen. Each is a MusicBrainz genre name, so it works
/// directly as a `tag:` in `MusicBrainzLookup.releaseGroups(tag:limit:)`.
public enum BrowseGenres {
    public static let all: [String] = [
        "rock", "pop", "hip hop", "electronic", "jazz", "classical", "folk", "country", "blues", "soul",
        "funk", "reggae", "metal", "punk", "indie rock", "shoegaze", "ambient", "house", "techno",
        "trip hop", "r&b", "disco", "gospel", "latin", "afrobeat", "psychedelic rock", "post-rock",
        "dream pop", "singer-songwriter", "drum and bass",
    ]
}
