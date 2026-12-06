import Foundation
@testable import RIPdioKit

/// Shared rAIdio test material. Nothing here reaches a real AI provider or Last.fm.
enum RAIdioTestData {
    static let fakeKey = "sk-test-NOT-A-REAL-KEY-123"

    /// A Spotify search response, as Spotify sends it.
    static let searchJSON = """
    {"tracks": {"items": [
      {"id": "4uLU6hMCjMI75M1A2tKUQC", "name": "Wandering Star", "uri": "spotify:track:4uLU6hMCjMI75M1A2tKUQC",
       "duration_ms": 293000, "track_number": 3, "explicit": false,
       "artists": [{"id": "6liAMWkVf5LH7YR9yfFy1Y", "name": "Portishead", "uri": "spotify:artist:6liAMWkVf5LH7YR9yfFy1Y"}],
       "album": {"id": "3539EbNgIdEDGBKkUf4wno", "name": "Dummy", "uri": "spotify:album:3539EbNgIdEDGBKkUf4wno",
                 "images": [{"url": "https://i.scdn.co/image/ab67616d0000b273abc", "width": 640, "height": 640}]}}
    ], "next": null, "total": 1}}
    """

    /// A Spotify track, built the way the resolver would hand it back.
    static func track(_ artist: String, _ title: String, id: String? = nil, playable: Bool? = nil) -> Track {
        let id = id ?? "id-\(artist)-\(title)".replacingOccurrences(of: " ", with: "_")
        let playableJSON = playable.map { #", "is_playable": \#($0)"# } ?? ""
        let json = """
        {"id": "\(id)", "name": "\(title)", "uri": "spotify:track:\(id)", "duration_ms": 200000,
         "track_number": 1, "explicit": false\(playableJSON),
         "artists": [{"id": "a-\(id)", "name": "\(artist)", "uri": "spotify:artist:a-\(id)"}],
         "album": {"id": "al-\(id)", "name": "Album of \(title)", "uri": "spotify:album:al-\(id)", "images": []}}
        """
        return try! SpotifyAPI.decoder.decode(Track.self, from: Data(json.utf8))
    }

    static let pickCall = ToolCall(id: "call_picks", name: "submit_picks",
                                   arguments: .object(["picks": .array([.object(["artist": "Morcheeba", "title": "Trigger Hippie"])]),
                                                       "summary": "Rainy kitchen"]))

    /// A conversation with every message shape: user text, a tool call and its result, a pick
    /// submission and its neutral result, then a refine.
    static let conversation: [ChatMessage] = [
        .user("rainy sunday"),
        .assistant(text: "Let me look.", toolCalls: [ToolCall(id: "call_1", name: "similar_artists",
                                                               arguments: .object(["name": "Morcheeba"]),
                                                               signature: "sig-abc")]),
        .toolResult(callID: "call_1", name: "similar_artists", content: "Similar artists: Morcheeba"),
        .assistant(text: nil, toolCalls: [pickCall]),
        .toolResult(callID: "call_picks", name: "submit_picks", content: RAIdioPrompts.picksReceived),
        .user("rainy sunday"),
    ]

    /// The request a provider of `kind` would send, built with a pass-through checker.
    static func request(_ kind: AIProviderKind, messages: [ChatMessage],
                        tools: [ToolSpec] = RAIdioTools.specs(lastFM: true, username: true)) throws -> URLRequest {
        let provider = try LLMProviders.make(kind: kind, model: kind == .anthropic ? "" : "test-model",
                                             compatibleBaseURL: URL(string: "http://localhost:11434/v1"),
                                             key: { _ in fakeKey }, checker: PassChecker())
        let http = provider as! any HTTPLLMProvider
        return try http.makeRequest(system: RAIdioPrompts.system, messages: messages, tools: tools)
    }

    static func json(_ request: URLRequest) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as! [String: Any]
    }
}

struct PassChecker: RequestChecking {
    func check(_ body: Data) throws {}
}

/// Records every body it is asked to check; optionally refuses.
final class SpyChecker: RequestChecking, @unchecked Sendable {
    let bodies = LockedBox<[Data]>([])
    let refuse: Bool
    init(refuse: Bool = false) { self.refuse = refuse }
    func check(_ body: Data) throws {
        bodies.mutate { $0.append(body) }
        if refuse { throw RAIdioError.blockedSpotifyData }
    }
}
