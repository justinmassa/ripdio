import Foundation

/// The tools offered to the model. All of them read Last.fm (never Spotify), except the terminal
/// `submit_picks`.
public enum RAIdioTools {
    public static let submitPicks = "submit_picks"
    static let errorResult = "That lookup failed. Carry on without it."
    static let periods = ["overall", "7day", "1month", "3month", "6month", "12month"]

    /// Last.fm tools need a Last.fm key; the `my_lastfm_*` ones also need a username.
    public static func specs(lastFM: Bool, username: Bool) -> [ToolSpec] {
        var out: [ToolSpec] = []
        if lastFM {
            out += [
                ToolSpec(name: "similar_artists", description: "Artists similar to one artist, from Last.fm.",
                         parameters: schema(["name": string("The artist's name.")])),
                ToolSpec(name: "similar_tracks", description: "Songs similar to one song, from Last.fm.",
                         parameters: schema(["artist": string("The song's artist."), "track": string("The song's title.")])),
                ToolSpec(name: "tag_top_tracks", description: "The most listened songs for a genre or mood tag on Last.fm, such as trip-hop or rainy day.",
                         parameters: schema(["tag": string("The tag.")])),
            ]
        }
        if lastFM && username {
            out += [
                ToolSpec(name: "my_lastfm_top_artists", description: "The listener's most played artists on Last.fm over a period.",
                         parameters: schema(["period": ["type": "string", "enum": .array(periods.map { .string($0) }),
                                                        "description": "How far back to look."]])),
                ToolSpec(name: "my_lastfm_recent_tracks", description: "Songs the listener played most recently, from Last.fm.",
                         parameters: schema([:])),
                ToolSpec(name: "my_lastfm_loved_tracks", description: "Songs the listener marked as loved on Last.fm.",
                         parameters: schema([:])),
            ]
        }
        out.append(ToolSpec(
            name: submitPicks,
            description: "Submit the finished playlist. Call this once, with every song in playing order.",
            parameters: schema([
                "picks": ["type": "array", "description": "The songs, in playing order.",
                          "items": schema(["artist": string("The artist."), "title": string("The song title.")])],
                "summary": string("A short playlist name, two to five words."),
            ])))
        return out
    }

    /// Runs one tool call against Last.fm. Failures answer with a fixed message; the loop goes on.
    static func run(_ call: ToolCall, lastFM: (any RAIdioLastFM)?, username: String?, limit: Int) async -> String {
        let a = call.arguments
        func arg(_ k: String) -> String { a[k]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        guard let lfm = lastFM else { return errorResult }
        do {
            switch call.name {
            case "similar_artists":
                return artists(try await lfm.similarArtists(arg("name"), limit: limit))
            case "similar_tracks":
                return tracks(try await lfm.similarTracks(artist: arg("artist"), track: arg("track"), limit: limit))
            case "tag_top_tracks":
                return tracks(try await lfm.tagTopTracks(arg("tag"), limit: limit))
            case "my_lastfm_top_artists":
                guard let username else { return errorResult }
                let period = periods.contains(arg("period")) ? arg("period") : "overall"
                return artists(try await lfm.userTopArtists(user: username, period: period, limit: limit))
            case "my_lastfm_recent_tracks":
                guard let username else { return errorResult }
                return tracks(try await lfm.userRecentTracks(user: username, limit: limit))
            case "my_lastfm_loved_tracks":
                guard let username else { return errorResult }
                return tracks(try await lfm.userLovedTracks(user: username, limit: limit))
            default:
                return errorResult
            }
        } catch {
            return errorResult
        }
    }

    private static func artists(_ list: [LFArtist]) -> String {
        list.isEmpty ? "No results." : list.map(\.name).joined(separator: "\n")
    }

    private static func tracks(_ list: [LFTrack]) -> String {
        list.isEmpty ? "No results." : list.map { "\($0.artist) - \($0.name)" }.joined(separator: "\n")
    }

    private static func string(_ description: String) -> JSONValue {
        ["type": "string", "description": .string(description)]
    }

    private static func schema(_ properties: [String: JSONValue]) -> JSONValue {
        ["type": "object", "properties": .object(properties),
         "required": .array(properties.keys.sorted().map { .string($0) })]
    }
}
