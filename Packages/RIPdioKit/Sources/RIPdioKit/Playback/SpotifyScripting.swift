import Foundation

/// Whether macOS lets RIPdio control the Spotify app (Privacy & Security > Automation).
public enum AutomationPermission: Sendable, Equatable { case granted, denied, notDetermined }

public enum SpotifyScriptError: Error, Sendable, Equatable {
    /// The user said no to "RIPdio wants to control Spotify" (errAEEventNotPermitted, -1743).
    case notPermitted
    /// Spotify isn't running (procNotFound, -600).
    case notRunning
    /// Spotify didn't answer within the script's 2 s timeout (errAETimeout, -1712).
    case timedOut
    case failed(code: Int)

    /// Maps an AppleScript / Apple Event error number.
    public init(code: Int) {
        switch code {
        case -1743: self = .notPermitted
        case -600: self = .notRunning
        case -1712: self = .timedOut
        default: self = .failed(code: code)
        }
    }
}

/// Sends AppleScript to the Spotify Mac app. The app target supplies the real one
/// (`AppleEventSpotifyRunner`); tests use a fake and never send an Apple Event.
public protocol SpotifyScripting: Sendable {
    func isRunning() -> Bool
    /// Asks macOS (and shows the one-time prompt when `askIfNeeded`). Never on the main actor.
    func permission(askIfNeeded: Bool) async -> AutomationPermission
    /// Runs AppleScript source against Spotify; returns the result as text.
    func run(_ source: String) async throws -> String
}

/// The AppleScript RIPdio sends, from Spotify's own dictionary (`Spotify.sdef`). Each script
/// is wrapped in a 2 second timeout, so a hung Spotify can't hold a call for long.
public enum SpotifyScript {
    /// One line: state|positionSeconds|uri|name|artist|album|duration|artworkURL. `|` inside a
    /// name becomes `/`. Stopped reads "stopped|0||||||".
    public static let state: String = """
        on clean(v)
        \tif v is missing value then return ""
        \tset AppleScript's text item delimiters to "|"
        \tset parts to text items of (v as text)
        \tset AppleScript's text item delimiters to "/"
        \tset r to parts as text
        \tset AppleScript's text item delimiters to ""
        \treturn r
        end clean
        with timeout of 2 seconds
        \ttell application "Spotify"
        \t\tif player state is stopped then return "stopped|0||||||"
        \t\tif player state is playing then
        \t\t\tset st to "playing"
        \t\telse
        \t\t\tset st to "paused"
        \t\tend if
        \t\tset pos to my clean(player position)
        \t\tset t to current track
        \t\tif t is missing value then return st & "|" & pos & "||||||"
        \t\treturn st & "|" & pos & "|" & my clean(id of t) & "|" & my clean(name of t) & "|" & my clean(artist of t) & "|" & my clean(album of t) & "|" & my clean(duration of t) & "|" & my clean(artwork url of t)
        \tend tell
        end timeout
        """

    public static let play = wrap("play")
    public static let pause = wrap("pause")
    public static let next = wrap("next track")
    public static let previous = wrap("previous track")

    /// Plays a track, or a playlist or album as a whole, by Spotify URI.
    public static func playTrack(_ uri: String) -> String { wrap("play track \(literal(uri))") }

    /// AppleScript number literals always use a decimal point, whatever the locale.
    public static func seek(seconds: Double) -> String {
        wrap("set player position to \(String(describing: max(0, seconds)))")
    }

    public static func volume(_ percent: Int) -> String { wrap("set sound volume to \(min(100, max(0, percent)))") }
    public static func shuffle(_ on: Bool) -> String { wrap("set shuffling to \(on)") }

    /// Parses `state` output. Nil for "stopped" with no track, or output that isn't a state line.
    /// Duration: Spotify's dictionary says seconds, but some versions report milliseconds, so
    /// values over 36_000 (ten hours in seconds) are read as ms, anything else as seconds.
    static func parseState(_ output: String, device: Device) -> PlaybackState? {
        let f = output.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard f.count >= 8, ["playing", "paused", "stopped"].contains(f[0]) else { return nil }
        let uri = f[2]
        if f[0] == "stopped" && uri.isEmpty { return nil }
        let seconds = Double(f[1].replacingOccurrences(of: ",", with: ".")) ?? 0
        var item: Track?
        if !uri.isEmpty {
            let rawDuration = Double(f[6].replacingOccurrences(of: ",", with: ".")) ?? 0
            let durationMs = rawDuration > 36_000 ? Int(rawDuration) : Int((rawDuration * 1000).rounded())
            let artwork = f[7]
            let album: AlbumRef? = f[5].isEmpty && artwork.isEmpty ? nil
                // No album ID over AppleScript; callers that need one look it up.
                : AlbumRef(id: "", name: f[5], uri: "", images: artwork.isEmpty ? [] : [SpotifyImage(url: artwork)])
            item = Track(id: uri.split(separator: ":").last.map(String.init) ?? uri, name: f[3], uri: uri,
                         durationMs: durationMs, trackNumber: 0, explicit: false,
                         artists: f[4].isEmpty ? [] : [ArtistRef(id: "", name: f[4], uri: "")],
                         album: album, isPlayable: nil)
        }
        return PlaybackState(device: device, isPlaying: f[0] == "playing",
                             progressMs: Int((seconds * 1000).rounded()), item: item, context: nil,
                             shuffle: false, repeatMode: .off)
    }

    private static func wrap(_ body: String) -> String {
        """
        with timeout of 2 seconds
        \ttell application "Spotify" to \(body)
        end timeout
        """
    }

    /// An AppleScript string literal; quotes and backslashes are escaped, line breaks dropped.
    private static func literal(_ s: String) -> String {
        let escaped = s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .filter { !$0.isNewline }
        return "\"\(escaped)\""
    }
}
