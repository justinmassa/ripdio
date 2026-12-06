import Foundation

/// The tools offered to the model. All of them read ListenBrainz or MusicBrainz (never Spotify),
/// except the terminal `submit_picks`.
public enum RAIdioTools {
    public static let submitPicks = "submit_picks"
    static let errorResult = "That lookup failed. Carry on without it."
    static let ranges: [LBRange] = [.thisWeek, .thisMonth, .thisYear, .allTime]

    /// `similar_artists` and `artist_top_tracks` are always offered; the `my_*` tools need a
    /// ListenBrainz username.
    public static func specs(username: Bool) -> [ToolSpec] {
        var out: [ToolSpec] = [
            ToolSpec(name: "similar_artists", description: "Artists similar to one artist, from ListenBrainz.",
                     parameters: schema(["name": string("The artist's name.")])),
            ToolSpec(name: "artist_top_tracks", description: "An artist's most listened songs on ListenBrainz.",
                     parameters: schema(["artist": string("The artist's name.")])),
        ]
        if username {
            let range: JSONValue = ["type": "string", "enum": .array(ranges.map { .string($0.rawValue) }),
                                    "description": "How far back to look."]
            out += [
                ToolSpec(name: "my_top_artists", description: "The listener's most played artists on ListenBrainz over a period.",
                         parameters: schema(["range": range])),
                ToolSpec(name: "my_recent_listens", description: "Songs the listener played most recently, from ListenBrainz.",
                         parameters: schema([:])),
                ToolSpec(name: "my_top_albums", description: "The listener's most played albums on ListenBrainz over a period.",
                         parameters: schema(["range": range])),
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

    /// Runs one tool call against ListenBrainz. Failures answer with a fixed message; the loop goes on.
    static func run(_ call: ToolCall, listenBrainz: (any RAIdioListenBrainz)?, username: String?, limit: Int) async -> String {
        let a = call.arguments
        func arg(_ k: String) -> String { a[k]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        guard let lb = listenBrainz else { return errorResult }
        let range = LBRange(rawValue: arg("range")) ?? .allTime
        do {
            switch call.name {
            case "similar_artists":
                return lines(try await lb.similarArtists(to: arg("name"), limit: limit))
            case "artist_top_tracks":
                return lines(try await lb.topTracks(of: arg("artist"), limit: limit))
            case "my_top_artists":
                guard let username else { return errorResult }
                return lines(try await lb.userTopArtists(user: username, range: range, count: limit).map(\.name))
            case "my_recent_listens":
                guard let username else { return errorResult }
                return lines(try await lb.recentListens(user: username, count: limit).map { "\($0.artist) - \($0.track)" })
            case "my_top_albums":
                guard let username else { return errorResult }
                return lines(try await lb.userTopReleaseGroups(user: username, range: range, count: limit)
                    .map { "\($0.artist) - \($0.title)" })
            default:
                return errorResult
            }
        } catch {
            return errorResult
        }
    }

    private static func lines(_ list: [String]) -> String {
        list.isEmpty ? "No results." : list.joined(separator: "\n")
    }

    private static func string(_ description: String) -> JSONValue {
        ["type": "string", "description": .string(description)]
    }

    private static func schema(_ properties: [String: JSONValue]) -> JSONValue {
        ["type": "object", "properties": .object(properties),
         "required": .array(properties.keys.sorted().map { .string($0) })]
    }
}
