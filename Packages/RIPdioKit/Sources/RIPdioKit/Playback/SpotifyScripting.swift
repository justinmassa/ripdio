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
    /// macOS hasn't been answered yet about controlling Spotify: the question couldn't be shown
    /// (RIPdio wasn't the active app), or it went unanswered for 30 s. Never a denial; the
    /// selecting engine plays that call over Connect and tries the Spotify app again next time.
    case permissionPending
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
    /// Asks macOS (and shows the one-time prompt when `askIfNeeded`). Never on the main actor,
    /// and never on the queue the scripts run on: an ask whose prompt macOS never shows doesn't
    /// return, and must not hold up anything else.
    func permission(askIfNeeded: Bool) async -> AutomationPermission
    /// Whether macOS can show the "wants to control Spotify" prompt now: RIPdio is the active
    /// app. A prompt asked for in the background may never appear.
    func canAskForPermission() async -> Bool
    /// Runs AppleScript source against Spotify; returns the result as text.
    func run(_ source: String) async throws -> String
    /// Whether the running Spotify answers Apple Events yet (a just-launched one may not).
    /// Never shows a prompt.
    func acceptsEvents() async -> Bool
}

extension SpotifyScripting {
    public func acceptsEvents() async -> Bool { isRunning() }
    public func canAskForPermission() async -> Bool { true }
}

/// The song RIPdio meant to play, for recognising Spotify's substitute when it plays a
/// region-relinked copy with a different ID.
public struct ExpectedTrack: Sendable, Equatable {
    public let name: String
    public let artist: String
    /// The catalog's length, when known: the engine settles Spotify's duration unit with it.
    public let durationMs: Int?
    public init(name: String, artist: String, durationMs: Int? = nil) {
        self.name = name; self.artist = artist; self.durationMs = durationMs
    }

    /// Same name, and the state's artist text names `artist` (case and accents ignored).
    func matches(_ track: Track) -> Bool {
        let fold: (String) -> String = { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        guard !name.isEmpty, !artist.isEmpty, fold(track.name) == fold(name) else { return false }
        return track.artists.contains { fold($0.name).contains(fold(artist)) }
    }
}

/// The AppleScript RIPdio sends, from Spotify's own dictionary (`Spotify.sdef`). Each script
/// is wrapped in a 2 second timeout, so a hung Spotify can't hold a call for long.
public enum SpotifyScript {
    /// One line: state|positionSeconds|uri|name|artist|album|duration|artworkURL|volume. `|`
    /// inside a name becomes `/`. Stopped reads "stopped|0|||||||<volume>". The volume (Spotify's
    /// `sound volume`, 0...100) rides last, in the same Apple Event, so the player bar follows a
    /// change made in the Spotify app at no extra cost.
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
        \t\tset ps to player state
        \t\tset vol to ""
        \t\ttry
        \t\t\tset vol to my clean(sound volume)
        \t\tend try
        \t\tif ps is stopped then return "stopped|0|||||||" & vol
        \t\tif ps is playing then
        \t\t\tset playerState to "playing"
        \t\telse
        \t\t\tset playerState to "paused"
        \t\tend if
        \t\tset pos to my clean(player position)
        \t\tset t to current track
        \t\tif t is missing value then return playerState & "|" & pos & "|||||||" & vol
        \t\treturn playerState & "|" & pos & "|" & my clean(id of t) & "|" & my clean(name of t) & "|" & my clean(artist of t) & "|" & my clean(album of t) & "|" & my clean(duration of t) & "|" & my clean(artwork url of t) & "|" & vol
        \tend tell
        end timeout
        """

    public static let play = wrap("play")
    public static let pause = wrap("pause")
    public static let next = wrap("next track")
    public static let previous = wrap("previous track")

    /// Plays one song by Spotify URI. RIPdio owns repeat (it plays one song at a time), so
    /// Spotify's own repeat is turned off first, or the song would loop forever; inside a `try`,
    /// so a Spotify that refuses the setting still plays the song.
    public static func playTrack(_ uri: String) -> String {
        """
        with timeout of 2 seconds
        \ttell application "Spotify"
        \t\ttry
        \t\t\tset repeating to false
        \t\tend try
        \t\tplay track \(literal(uri))
        \tend tell
        end timeout
        """
    }

    /// Plays a playlist or album as a whole by Spotify URI, Spotify choosing the songs; the
    /// user's own repeat is left alone.
    public static func playContext(_ uri: String) -> String { wrap("play track \(literal(uri))") }

    /// Turns Spotify's repeat off, for a song started over the Web API (which leaves it as it is).
    public static let repeatOff = wrap("set repeating to false")

    /// AppleScript number literals always use a decimal point, whatever the locale.
    public static func seek(seconds: Double) -> String {
        wrap("set player position to \(String(describing: max(0, seconds)))")
    }

    public static func volume(_ percent: Int) -> String { wrap("set sound volume to \(min(100, max(0, percent)))") }
    public static func shuffle(_ on: Bool) -> String { wrap("set shuffling to \(on)") }

    /// The scripts that never change, worth keeping compiled. Parameterised ones (a URI, a
    /// position, a volume) are compiled each time so the cache can't grow without bound.
    public static let fixed: Set<String> = [state, play, pause, next, previous, repeatOff]

    /// The raw duration field of a `state` line, for spotting a version that reports ms.
    static func rawDuration(_ output: String) -> Double? {
        let f = fields(output)
        guard f.count >= 8 else { return nil }
        return Double(f[6].replacingOccurrences(of: ",", with: "."))
    }

    /// Parses `state` output. Nil for "stopped" with no track, or output that isn't a state line.
    /// Duration: Spotify's dictionary says seconds, but some versions report milliseconds.
    /// A value over 36_000 (ten hours in seconds) can only be ms; once one has been seen the
    /// engine passes `durationsInMs` so short songs are read as ms too. Until then a value is
    /// read as ms only when over 36_000.
    /// A ninth field is Spotify's volume, carried as the device's `volumePercent` (nil when it's
    /// missing or not a number: an 8-field line from an older script still parses).
    static func parseState(_ output: String, device: Device, durationsInMs: Bool = false) -> PlaybackState? {
        let f = fields(output)
        guard f.count >= 8, ["playing", "paused", "stopped"].contains(f[0]) else { return nil }
        let uri = f[2]
        if f[0] == "stopped" && uri.isEmpty { return nil }
        let device = Device(id: device.id, name: device.name, type: device.type, isActive: device.isActive,
                            volumePercent: volume(f) ?? device.volumePercent)
        let seconds = Double(f[1].replacingOccurrences(of: ",", with: ".")) ?? 0
        var item: Track?
        if !uri.isEmpty {
            let rawDuration = Double(f[6].replacingOccurrences(of: ",", with: ".")) ?? 0
            let durationMs = (durationsInMs || rawDuration > 36_000) ? Int(rawDuration) : Int((rawDuration * 1000).rounded())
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

    /// The volume field of a `state` line, 0...100; nil when absent or not a number.
    static func volume(_ output: String) -> Int? { volume(fields(output)) }

    private static func volume(_ f: [String]) -> Int? {
        guard f.count >= 9, let v = Double(f[8].replacingOccurrences(of: ",", with: ".")) else { return nil }
        return min(100, max(0, Int(v.rounded())))
    }

    private static func fields(_ output: String) -> [String] {
        output.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "|", omittingEmptySubsequences: false).map(String.init)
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
