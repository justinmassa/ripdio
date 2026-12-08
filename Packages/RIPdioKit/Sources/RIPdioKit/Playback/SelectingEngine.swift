import Foundation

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

    public init(local: AppleScriptEngine, connect: ConnectEngine) {
        self.local = local
        self.connect = connect
    }

    public func kind() -> EngineKind { current }

    // MARK: - Local playback: AppleScript, Connect after a denial

    public func prepare() async throws -> Device { try await routed { try await $0.prepare() } }
    public func play(trackURIs: [String], startMs: Int) async throws {
        try await routed { try await $0.play(trackURIs: trackURIs, startMs: startMs) }
    }
    public func play(trackURIs: [String], startMs: Int, expecting: ExpectedTrack?) async throws {
        try await routed { try await $0.play(trackURIs: trackURIs, startMs: startMs, expecting: expecting) }
    }
    public func pause() async throws { try await routed { try await $0.pause() } }
    public func resume() async throws { try await routed { try await $0.resume() } }
    public func seek(ms: Int) async throws { try await routed { try await $0.seek(ms: ms) } }
    public func setVolume(_ percent: Int) async throws { try await routed { try await $0.setVolume(percent) } }
    public func state() async throws -> PlaybackState? { try await routed { try await $0.state() } }
    public func playContext(_ uri: String, shuffle: Bool) async throws {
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
