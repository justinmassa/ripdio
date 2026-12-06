#if DEBUG
import Foundation
import RIPdioKit

/// A fake rAIdio for `-RIPdioPreview`: no AI provider, no ListenBrainz, no Spotify. The "model" picks
/// "Preview song n" by "Preview artist n" and every pick is found.
///
/// `-RIPdioPreviewRoute raidio` opens the panel; `-RIPdioPreviewRAIdio results|disclosure|nokey`
/// shows a finished list, the first-use disclosure, or the no-key state.
enum PreviewRAIdio {
    static let mode = argument("-RIPdioPreviewRAIdio")

    @MainActor static func panel(requestGuard: RAIdioRequestGuard) -> RAIdioPanelModel {
        let accepted = LockedFlag(mode != "disclosure")
        let agent = RAIdioAgent(makeProvider: { _ in FakeProvider() }, listenBrainz: { nil }, listenBrainzUsername: { nil },
                                tasteDescription: { "" }, resolver: FakeResolver(), playlists: FakeWriter(),
                                spotifyNames: { [] }, requestGuard: requestGuard)
        let panel = RAIdioPanelModel(agent: agent, hasKey: { mode != "nokey" },
                                     disclosureAccepted: { accepted.value }, acceptDisclosure: { accepted.value = true })
        if mode == "results" || mode == "disclosure" {
            panel.prompt = "Rainy Sunday cooking, 90s trip-hop, nothing obvious"
            panel.submit()
        }
        return panel
    }

    private static func argument(_ name: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    @MainActor private final class LockedFlag {
        var value: Bool
        init(_ value: Bool) { self.value = value }
    }

    private struct FakeProvider: LLMProvider {
        func complete(system: String, messages: [ChatMessage], tools: [ToolSpec]) async throws -> LLMTurn {
            try await Task.sleep(for: .milliseconds(400))
            let picks = (1...33).map { Pick(artist: "Preview artist \($0 % 7 + 1)", title: "Preview song \($0)") }
            return .picks(picks, summary: "Rainy kitchen trip-hop",
                          call: ToolCall(id: "preview", name: RAIdioTools.submitPicks, arguments: [:]))
        }
    }

    private struct FakeResolver: RAIdioTrackResolving {
        func resolveTrack(artist: String, title: String) async -> TrackResolution {
            let n = Int(title.split(separator: " ").last ?? "") ?? 1
            let json = """
            {"id": "raidio-preview-\(n)", "name": "\(title)", "uri": "spotify:track:raidio-preview-\(n)",
             "duration_ms": \(180_000 + n * 7_000), "track_number": \(n), "explicit": \(n % 9 == 0),
             "artists": [{"id": "preview-artist", "name": "\(artist)", "uri": "spotify:artist:preview"}],
             "album": {"id": "preview-album-\(n % 5)", "name": "Preview album \(n % 5 + 1)",
                       "uri": "spotify:album:preview-\(n % 5)", "images": [{"url": "\(PreviewCatalog.artURL(n).absoluteString)"}]}}
            """
            guard let t = try? SpotifyAPI.decoder.decode(Track.self, from: Data(json.utf8)) else { return .miss }
            return .found(t)
        }
    }

    private struct FakeWriter: RAIdioPlaylistWriting {
        func createPlaylist(name: String, description: String?, isPublic: Bool) async throws -> Playlist {
            let json = #"{"id": "raidio-saved", "name": "\#(name)", "uri": "spotify:playlist:raidio-saved", "owner": {"id": "\#(PreviewCatalog.userID)"}}"#
            return try SpotifyAPI.decoder.decode(Playlist.self, from: Data(json.utf8))
        }
        func addItems(playlistID: String, uris: [String], position: Int?) async throws -> String { "preview" }
    }
}
#endif
