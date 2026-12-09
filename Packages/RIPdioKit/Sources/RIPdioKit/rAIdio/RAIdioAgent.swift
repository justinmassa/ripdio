import Foundation

/// The ListenBrainz and MusicBrainz reads rAIdio's tools make. `RAIdioListenBrainzSource`
/// conforms; tests use a fake.
public protocol RAIdioListenBrainz: Sendable {
    func similarArtists(to name: String, limit: Int) async throws -> [String]
    func topTracks(of artist: String, limit: Int) async throws -> [String]
    func userTopArtists(user: String, range: LBRange, count: Int) async throws -> [LBArtist]
    func recentListens(user: String, count: Int) async throws -> [LBListen]
    func userTopReleaseGroups(user: String, range: LBRange, count: Int) async throws -> [LBReleaseGroup]
}

public struct RAIdioListenBrainzSource: RAIdioListenBrainz {
    private let listenBrainz: ListenBrainz
    private let stations: ListenBrainzStationSource
    public init(listenBrainz: ListenBrainz, stations: ListenBrainzStationSource) {
        self.listenBrainz = listenBrainz; self.stations = stations
    }
    public func similarArtists(to name: String, limit: Int) async throws -> [String] {
        try await stations.similarArtistNames(name, limit: limit)
    }
    public func topTracks(of artist: String, limit: Int) async throws -> [String] {
        try await stations.topTrackNames(artist, limit: limit)
    }
    public func userTopArtists(user: String, range: LBRange, count: Int) async throws -> [LBArtist] {
        try await listenBrainz.userTopArtists(user: user, range: range, count: count)
    }
    public func recentListens(user: String, count: Int) async throws -> [LBListen] {
        try await listenBrainz.recentListens(user: user, count: count)
    }
    public func userTopReleaseGroups(user: String, range: LBRange, count: Int) async throws -> [LBReleaseGroup] {
        try await listenBrainz.userTopReleaseGroups(user: user, range: range, count: count)
    }
}

public protocol RAIdioTrackResolving: Sendable {
    func resolveTrack(artist: String, title: String) async -> TrackResolution
}
extension SpotifyResolver: RAIdioTrackResolving {}

public protocol RAIdioPlaylistWriting: Sendable {
    func createPlaylist(name: String, description: String?, isPublic: Bool) async throws -> Playlist
    @discardableResult
    func addItems(playlistID: String, uris: [String], position: Int?) async throws -> String
}
extension SpotifyAPI: RAIdioPlaylistWriting {}

public struct RAIdioResult: Sendable, Equatable {
    public let tracks: [Track]
    /// The model's short name for the playlist (or the user's words when it gave none).
    public let summary: String
    public init(tracks: [Track], summary: String) { self.tracks = tracks; self.summary = summary }
}

/// rAIdio's playlist helper (spec 6). The model sees what the user types and, through tools,
/// ListenBrainz data; it answers with artist + title picks. RIPdio asks for 30% more than it needs,
/// finds them on Spotify locally and trims, so nothing about Spotify's catalog flows back.
public actor RAIdioAgent {
    public static let maxTurns = 8
    static let toolResultLimit = 25

    private let makeProvider: @Sendable (any RequestChecking) throws -> any LLMProvider
    private let listenBrainz: @Sendable () -> (any RAIdioListenBrainz)?
    private let listenBrainzUsername: @Sendable () -> String?
    private let tasteDescription: @Sendable () -> String
    private let resolver: any RAIdioTrackResolving
    private let playlists: any RAIdioPlaylistWriting
    private let spotifyNames: @Sendable () async -> Set<String>
    /// False while Spotify isn't signed in: every request stops before the AI is asked.
    private let spotifySignedIn: @Sendable () -> Bool
    /// One guard per session: Spotify names seen and allowed text accumulate.
    public nonisolated let requestGuard: RAIdioRequestGuard

    private var history: [ChatMessage] = []
    private var targetCount = 25
    private var lastPrompt = ""
    private var current: RAIdioResult?

    public init(makeProvider: @escaping @Sendable (any RequestChecking) throws -> any LLMProvider,
                listenBrainz: @escaping @Sendable () -> (any RAIdioListenBrainz)?,
                listenBrainzUsername: @escaping @Sendable () -> String?,
                tasteDescription: @escaping @Sendable () -> String,
                resolver: any RAIdioTrackResolving,
                playlists: any RAIdioPlaylistWriting,
                spotifyNames: @escaping @Sendable () async -> Set<String>,
                requestGuard: RAIdioRequestGuard,
                spotifySignedIn: @escaping @Sendable () -> Bool = { true }) {
        self.makeProvider = makeProvider
        self.listenBrainz = listenBrainz
        self.listenBrainzUsername = listenBrainzUsername
        self.tasteDescription = tasteDescription
        self.resolver = resolver
        self.playlists = playlists
        self.spotifyNames = spotifyNames
        self.requestGuard = requestGuard
        self.spotifySignedIn = spotifySignedIn
    }

    static func pickCount(for target: Int) -> Int { Int((Double(target) * 1.3).rounded(.up)) }

    /// Starts a new playlist from the user's description.
    public func propose(prompt: String, targetCount: Int = 25) async throws -> RAIdioResult {
        // Without Spotify every song lookup fails: a paid AI request would buy nothing.
        guard spotifySignedIn() else { throw RAIdioError.spotifyNotSignedIn }
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = max(1, targetCount)
        // A new conversation, committed only if it succeeds: a failed propose keeps the last one.
        let taste = tasteDescription().trimmingCharacters(in: .whitespacesAndNewlines)
        let tastePrefix = taste.isEmpty ? "" : "About my taste: \(taste)\n\n"
        return try await run(tastePrefix + RAIdioPrompts.request(prompt, count: Self.pickCount(for: target)),
                             base: [], target: target, prompt: prompt)
    }

    /// Asks for a new version of the whole list ("more like this, less like that").
    public func refine(_ instruction: String) async throws -> RAIdioResult {
        guard spotifySignedIn() else { throw RAIdioError.spotifyNotSignedIn }
        let instruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !history.isEmpty else { return try await propose(prompt: instruction, targetCount: targetCount) }
        return try await run(RAIdioPrompts.refine(instruction, count: Self.pickCount(for: targetCount)),
                             base: history, target: targetCount, prompt: lastPrompt)
    }

    /// Saves the current list as a private playlist in the user's Spotify account.
    public func save(name: String) async throws -> Playlist {
        guard let current, !current.tracks.isEmpty else { throw RAIdioError.nothingToSave }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let playlist = try await playlists.createPlaylist(name: name.isEmpty ? current.summary : name,
                                                          description: "Made with rAIdio in RIPdio", isPublic: false)
        let uris = current.tracks.map(\.uri)
        for start in stride(from: 0, to: uris.count, by: 100) {
            try await playlists.addItems(playlistID: playlist.id, uris: Array(uris[start..<min(start + 100, uris.count)]),
                                         position: nil)
        }
        return playlist
    }

    // MARK: The loop

    /// One request: `base` plus the new user text. History, prompt, size and the current list
    /// change only when it succeeds, so a failed or blocked turn leaves no trace and an
    /// overlapping run can't write into another's conversation.
    private func run(_ userText: String, base: [ChatMessage], target: Int, prompt: String) async throws -> RAIdioResult {
        let provider = try makeProvider(requestGuard)
        let lb = listenBrainz()
        let user = listenBrainzUsername()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let username = (user?.isEmpty ?? true) ? nil : user
        let tools = RAIdioTools.specs(username: username != nil)

        requestGuard.addSpotifyNames(await spotifyNames())
        for text in RAIdioPrompts.staticTexts(tools: tools) { requestGuard.allow(text) }
        requestGuard.allow(userText)
        var messages = base + [.user(userText)]

        for _ in 0..<Self.maxTurns {
            try Task.checkCancellation()
            let turn = try await provider.complete(system: RAIdioPrompts.system, messages: messages, tools: tools)
            switch turn {
            case .text(let text):
                requestGuard.allow(text)
                // Anthropic and Gemini reject an empty assistant turn.
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    messages.append(.assistant(text: text, toolCalls: []))
                }
                messages.append(.user(RAIdioPrompts.nudge))
            case .toolCalls(let calls):
                calls.forEach { requestGuard.allow($0.arguments.jsonString()) }
                messages.append(.assistant(text: nil, toolCalls: calls))
                for call in calls {
                    let result = await RAIdioTools.run(call, listenBrainz: lb, username: username, limit: Self.toolResultLimit)
                    requestGuard.allow(result)
                    messages.append(.toolResult(callID: call.id, name: call.name, content: result))
                }
            case .picks(let picks, let summary, let call):
                requestGuard.allow(call.arguments.jsonString())
                // The model hears the same receipt whatever matched: no catalog information flows back.
                messages.append(.assistant(text: nil, toolCalls: [call]))
                messages.append(.toolResult(callID: call.id, name: call.name, content: RAIdioPrompts.picksReceived))
                // Never look up more than was asked for, however many the model sent.
                let tracks = try await resolve(Array(picks.prefix(Self.pickCount(for: target))), target: target)
                let name = summary.trimmingCharacters(in: .whitespacesAndNewlines)
                let result = RAIdioResult(tracks: tracks, summary: name.isEmpty ? Self.fallbackName(prompt) : name)
                history = messages
                targetCount = target
                lastPrompt = prompt
                current = result
                return result
            }
        }
        throw RAIdioError.tooManySteps
    }

    /// Finds each pick on Spotify (at most four searches at once through the shared limiter),
    /// keeps the model's order, drops duplicates and unplayable songs, and trims.
    private func resolve(_ picks: [Pick], target: Int) async throws -> [Track] {
        guard !picks.isEmpty else { throw RAIdioError.noMatches }
        let resolver = resolver
        let outcomes = try await FanOut.map(picks, limit: 4) { p in
            await resolver.resolveTrack(artist: p.artist, title: p.title)
        }
        let failed = outcomes.filter { $0 == .failed }.count
        if failed * 2 > outcomes.count { throw RAIdioError.spotifyBusy }
        var seen = Set<String>(), tracks: [Track] = []
        for case .found(let t) in outcomes where t.isPlayable != false && seen.insert(t.uri).inserted {
            tracks.append(t)
        }
        requestGuard.addSpotifyNames(tracks.flatMap { [$0.name] + $0.artists.map(\.name) + [$0.album?.name].compactMap { $0 } })
        guard !tracks.isEmpty else { throw RAIdioError.noMatches }
        return Array(tracks.prefix(target))
    }

    static func fallbackName(_ prompt: String) -> String {
        let p = prompt.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard p.count > 60 else { return p.isEmpty ? "rAIdio playlist" : p }
        return String(p.prefix(60)).trimmingCharacters(in: .whitespaces)
    }
}

/// The fixed text RIPdio sends. Nothing here is user data.
public enum RAIdioPrompts {
    public static let system = """
    You are rAIdio, a music curator inside a desktop music player. You build playlists from what \
    the listener describes. Only name real, released recordings, each as the artist and the song \
    title as they are usually credited. Avoid remixes, live versions and covers unless asked. Do \
    not repeat a song. Use the tools to ground your picks in real listening data when it helps: \
    similar artists, an artist's top tracks, and the listener's own ListenBrainz history \
    when those tools are offered. Never invent songs. When you are ready, call submit_picks once \
    with the songs in playing order and a short playlist name of two to five words as the summary.
    """

    public static let picksReceived = "Received."
    public static let nudge = "Please call submit_picks with your songs now."

    static func request(_ prompt: String, count: Int) -> String {
        "\(prompt)\n\nPick \(count) songs for this playlist, then call submit_picks with all \(count)."
    }

    static func refine(_ instruction: String, count: Int) -> String {
        "\(instruction)\n\nMake a new version of the whole playlist with this change. Pick \(count) songs, then call submit_picks with all \(count)."
    }

    /// Fixed text that may appear in any request.
    public static func staticTexts(tools: [ToolSpec]) -> [String] {
        [system, picksReceived, nudge, "Pick songs for this playlist, then call submit_picks with all.",
         "Make a new version of the whole playlist with this change.", RAIdioTools.errorResult]
            + tools.flatMap { [$0.name, $0.description, $0.parameters.jsonString()] }
    }
}
