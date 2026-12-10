import Foundation
import os

public enum EngineKind: Sendable, Equatable { case appleScript, connect }

/// Plays on this Mac through the Spotify app's AppleScript (no Web API requests), and uses
/// Spotify Connect for everything AppleScript can't see: other devices, moving playback here,
/// the remote bar. If the user says no to "RIPdio wants to control Spotify" (or turns it off
/// later), the same call is retried over Connect and Connect plays for the rest of the
/// session. Nothing is stored: on the next launch macOS answers "denied" without asking again,
/// and once the user allows it in System Settings the next launch uses AppleScript.
public actor SelectingEngine: PlaybackEngine {
    private let local: AppleScriptEngine
    private let connect: ConnectEngine
    private var current: EngineKind = .appleScript
    /// Songs start with a Web API play (one request each) because Spotify's AppleScript
    /// `play track` brings its window to the front (Spotify's bug since 1.2.31). Off for the
    /// session once this Mac's Spotify can't be found over Connect; any other failure falls back
    /// to AppleScript for that one play.
    private var startsOverConnect = true
    private static let log = Logger(subsystem: "app.ripdio", category: "applescript")

    public init(local: AppleScriptEngine, connect: ConnectEngine) {
        self.local = local
        self.connect = connect
    }

    public func kind() -> EngineKind { current }

    // MARK: - Local playback: AppleScript, Connect after a denial

    public func prepare() async throws -> Device { try await routed { try await $0.prepare() } }
    public func play(trackURIs: [String], startMs: Int) async throws {
        try await play(trackURIs: trackURIs, startMs: startMs, expecting: nil)
    }
    public func play(trackURIs: [String], startMs: Int, expecting: ExpectedTrack?) async throws {
        if let uri = trackURIs.first, await startHere(uris: trackURIs, context: nil, startMs: startMs) {
            await local.expect(uri, expecting)
            return
        }
        try await routed { try await $0.play(trackURIs: trackURIs, startMs: startMs, expecting: expecting) }
    }
    public func pause() async throws { try await routed { try await $0.pause() } }
    public func resume() async throws { try await routed { try await $0.resume() } }
    public func seek(ms: Int) async throws { try await routed { try await $0.seek(ms: ms) } }
    public func setVolume(_ percent: Int) async throws { try await routed { try await $0.setVolume(percent) } }
    public func state() async throws -> PlaybackState? { try await routed { try await $0.state() } }
    public func playContext(_ uri: String, shuffle: Bool) async throws {
        if await startHere(uris: nil, context: uri, startMs: nil) {
            try await routed { engine in
                if let local = engine as? AppleScriptEngine { try await local.applyShuffle(shuffle) }
            }
            return
        }
        try await routed { try await $0.playContext(uri, shuffle: shuffle) }
    }
    public func nextTrack() async throws { try await routed { try await $0.nextTrack() } }
    public func previousTrack() async throws { try await routed { try await $0.previousTrack() } }

    public func preparedDeviceID() async -> String? {
        current == .appleScript ? await local.preparedDeviceID() : await connect.preparedDeviceID()
    }

    public func stateIsLocal() async -> Bool { current == .appleScript }

    /// Either engine's idea of this Mac: the AppleScript device, or Connect's prepared device.
    public func isLocalDevice(_ device: Device) async -> Bool {
        if await local.isLocalDevice(device) { return true }
        return await connect.isLocalDevice(device)
    }

    // MARK: - Other devices: always Connect

    public func devices() async throws -> [Device] { try await connect.devices() }
    public func transferHere() async throws { try await connect.transferHere() }
    public func sendToActiveDevice(_ command: ActiveDeviceCommand) async throws {
        try await connect.sendToActiveDevice(command)
    }
    public func remoteState() async throws -> PlaybackState? { try await connect.remoteState() }

    // MARK: - Private

    /// Starts a play over the Web API on the Spotify app here (launched hidden first, with
    /// Automation permission checked, as an AppleScript play would). True when Spotify took it;
    /// false sends the caller to its AppleScript play.
    private func startHere(uris: [String]?, context: String?, startMs: Int?) async -> Bool {
        guard current == .appleScript, startsOverConnect else { return false }
        do {
            _ = try await local.prepare()
            // RIPdio owns repeat for its songs; a playlist Spotify plays keeps the user's.
            if uris != nil { await local.turnRepeatOff() }
            try await connect.playHere(uris: uris, contextURI: context, startMs: startMs)
            return true
        } catch PlaybackEngineError.deviceNotFound {
            Self.log.notice("This Mac's Spotify isn't visible over Connect; songs start over AppleScript")
            startsOverConnect = false
        } catch SpotifyError.premiumRequired {
            // A free account: every Web API play is refused, so don't spend one per song (M-8).
            Self.log.notice("Web API plays need Premium; songs start over AppleScript for this session")
            startsOverConnect = false
        } catch {
            Self.log.notice("Web API play failed (\(String(describing: error), privacy: .public)); playing over AppleScript")
        }
        return false
    }

    /// Runs `body` on AppleScript; on "not permitted", switches to Connect for good and runs it
    /// there. Timeouts and other script errors are thrown as they are: they aren't a denial.
    private func routed<T: Sendable>(_ body: (any PlaybackEngine) async throws -> T) async throws -> T {
        if current == .appleScript {
            do {
                return try await body(local)
            } catch SpotifyScriptError.notPermitted {
                current = .connect
            }
        }
        return try await body(connect)
    }
}
