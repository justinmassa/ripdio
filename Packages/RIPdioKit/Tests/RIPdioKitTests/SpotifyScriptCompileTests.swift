import AppKit
import Foundation
import Testing
@testable import RIPdioKit

/// Compiles every script RIPdio sends against the real Spotify dictionary, without running
/// them (nothing is sent to Spotify). The engine tests use a fake runner, so a script that
/// doesn't compile (2026-12-08: `st` is a reserved word, every state read failed and each song
/// was replayed, then skipped) passed them all. Needs Spotify installed; skipped otherwise.
@Suite(.enabled(if: NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.spotify.client") != nil,
                "Spotify isn't installed"))
struct SpotifyScriptCompileTests {
    static let scripts: [(String, String)] = [
        ("state", SpotifyScript.state), ("play", SpotifyScript.play), ("pause", SpotifyScript.pause),
        ("next", SpotifyScript.next), ("previous", SpotifyScript.previous),
        ("playTrack", SpotifyScript.playTrack("spotify:track:4kxcVF4kEZTQZDlnNfDeur")),
        ("seek", SpotifyScript.seek(seconds: 12.5)), ("volume", SpotifyScript.volume(40)),
        ("shuffle", SpotifyScript.shuffle(true)),
        ("playContext", SpotifyScript.playContext("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")),
        ("repeatOff", SpotifyScript.repeatOff),
    ]

    @Test(arguments: scripts.map(\.0))
    func compiles(_ name: String) throws {
        let source = try #require(Self.scripts.first { $0.0 == name }?.1)
        let script = try #require(NSAppleScript(source: source))
        var error: NSDictionary?
        let ok = script.compileAndReturnError(&error)
        #expect(ok, "\(name) does not compile: \(error?[NSAppleScript.errorMessage] ?? "?")")
    }
}
