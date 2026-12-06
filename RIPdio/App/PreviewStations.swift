#if DEBUG
import Foundation
import RIPdioKit

/// A fake station builder for `-RIPdioPreview`: no Spotify, no Last.fm. Songs are
/// "<artist> / Song n" with URIs the preview engine can read back.
///
/// Launch arguments: `-RIPdioPreviewStation` starts "Preview artist station" at launch;
/// `-RIPdioPreviewRecentStations` fills the recent stations list; `-RIPdioPreviewNoLastFM`
/// (shared with discovery) builds stations without Last.fm.
enum PreviewStations {
    static let startsStation = CommandLine.arguments.contains("-RIPdioPreviewStation")
    static let seedsRecents = CommandLine.arguments.contains("-RIPdioPreviewRecentStations")

    static func builder() -> StationBuilder {
        StationBuilder(lastFM: { PreviewDiscovery.noLastFM ? nil : PreviewLastFM() },
                       resolver: PreviewResolver(), catalog: PreviewStationCatalog(),
                       library: {
                           StationLibrary(artists: ["Preview artist", "Preview artist 1", "Preview artist 2"],
                                          tracks: (1...6).map { track("Preview artist \($0 % 3)", $0) })
                       })
    }

    static func uri(_ artist: String, _ title: String) -> String { "spotify:track:pst~\(artist)~\(title)" }
    private static func track(_ artist: String, _ n: Int) -> StationTrack {
        StationTrack(uri: uri(artist, "Song \(n)"), artist: artist)
    }

    /// Splits a station URI back into artist and title; nil for any other URI.
    static func parse(_ uri: String) -> (artist: String, title: String)? {
        let prefix = "spotify:track:pst~"
        guard uri.hasPrefix(prefix) else { return nil }
        let parts = uri.dropFirst(prefix.count).split(separator: "~", maxSplits: 1).map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }

    static func seedRecents(_ log: PlayLog) {
        let kinds: [StationKind] = [.artist(name: "Preview artist"), .youFM, .artist(name: "Preview artist 2")]
        for (i, kind) in kinds.reversed().enumerated() {
            let seed = StationSeed(kind: kind, adventurousness: 0.5)
            log.append(.station(seed, trackURIs: [uri("Preview artist", "Song \(i)")]),
                       at: Date(timeIntervalSinceNow: Double(i - 10) * 60))
        }
    }

    private struct PreviewLastFM: StationLastFM {
        func similarArtistNames(_ artist: String, limit: Int) async throws -> [String] {
            (1...8).map { "Preview similar \($0)" }
        }
        func topTrackNames(_ artist: String, limit: Int) async throws -> [String] {
            (1...8).map { "Song \($0)" }
        }
    }

    private struct PreviewResolver: StationTrackResolving {
        func resolveStationTrack(artist: String, title: String) async -> StationTrackResolution {
            .found(StationTrack(uri: PreviewStations.uri(artist, title), artist: artist))
        }
    }

    private struct PreviewStationCatalog: StationCatalog {
        func tracks(byArtist name: String) async throws -> [StationTrack] {
            (1...8).map { PreviewStations.track(name, $0) }
        }
    }
}
#endif
