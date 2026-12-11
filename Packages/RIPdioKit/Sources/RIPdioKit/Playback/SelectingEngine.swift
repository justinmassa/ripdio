import Foundation
import os

public enum EngineKind: Sendable, Equatable { case appleScript, connect }

/// Plays on this Mac through the Spotify app's AppleScript (no Web API requests), and uses
/// Spotify Connect for everything AppleScript can't see: other devices, moving playback here,
/// the remote bar. If the user says no to "RIPdio wants to control Spotify" (or turns it off
/// later), the same call is retried over Connect and Connect plays for the rest of the
/// session. Nothing is stored: on the next launch macOS answers "denied" without asking again,
/// and once the user allows it in System Settings the next launch uses AppleScript.
///
/// Until macOS has an answer to that question (`permissionPending`: it couldn't be shown, or
/// went unanswered), each call that can't go through the app goes over Connect, that call
/// only, and the state counts as Connect's so polling keeps Connect's request budget; every
/// call still tries the app first (a check with no prompt), so the first one after the person
/// allows it switches back.
public actor SelectingEngine: PlaybackEngine {
    private let local: AppleScriptEngine
    private let connect: ConnectEngine
    private var current: EngineKind = .appleScript
    private var waitingForPermission = false
    /// Songs start with a Web API play (one request each) because Spotify's AppleScript
    /// `play track` brings its window to the front (Spotify's bug since 1.2.31). Off for the
    /// session on a free account. When this Mac's Spotify can't be found over Connect (a freshly
    /// launched Spotify takes a while to register), paused for `connectRetryDelay`, then the
    /// next song start looks again (one devices lookup), so at most one lookup a minute from
    /// here. Any other failure falls back to AppleScript for that one play.
    private var startsOverConnect = true
    private var connectStartsPausedUntil: Date?
    private let now: @Sendable () -> Date
    public static let connectRetryDelay: TimeInterval = 60
    private static let log = Logger(subsystem: "app.ripdio", category: "applescript")

    public init(local: AppleScriptEngine, connect: ConnectEngine,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.local = local
        self.connect = connect
        self.now = now
    }

    public func kind() -> EngineKind { current }

    // MARK: - Local playback: AppleScript, Connect after a denial

    public func prepare() async throws -> Device { try await routed { try await $0.prepare() } }
    public func play(trackURIs: [String], startMs: Int) async throws {
        try await play(trackURIs: trackURIs, startMs: startMs, expecting: nil)
    }
    public func play(trackURIs: [String], startMs: Int, expecting: ExpectedTrack?) async throws {
        if let uri = trackURIs.first {
            switch await startHere(uris: trackURIs, context: nil, startMs: startMs) {
            case .started:
                await local.expect(uri, expecting)
                return
            case .permissionPending:
                // Already waited for (or couldn't ask for) the permission: don't ask again.
                return try await connect.play(trackURIs: trackURIs, startMs: startMs)
            case .notStarted: break
            }
        }
        try await routed { try await $0.play(trackURIs: trackURIs, startMs: startMs, expecting: expecting) }
    }
    public func pause() async throws { try await routed { try await $0.pause() } }
    public func resume() async throws { try await routed { try await $0.resume() } }
    public func seek(ms: Int) async throws { try await routed { try await $0.seek(ms: ms) } }
    public func setVolume(_ percent: Int) async throws { try await routed { try await $0.setVolume(percent) } }
    public func state() async throws -> PlaybackState? { try await routed { try await $0.state() } }
    public func playContext(_ uri: String, shuffle: Bool) async throws {
        switch await startHere(uris: nil, context: uri, startMs: nil) {
        case .started:
            try await routed { engine in
                if let local = engine as? AppleScriptEngine { try await local.applyShuffle(shuffle) }
            }
            return
        case .permissionPending:
            return try await connect.playContext(uri, shuffle: shuffle)
        case .notStarted: break
        }
        try await routed { try await $0.playContext(uri, shuffle: shuffle) }
    }
    public func nextTrack() async throws { try await routed { try await $0.nextTrack() } }
    public func previousTrack() async throws { try await routed { try await $0.previousTrack() } }

    public func preparedDeviceID() async -> String? {
        usesLocal ? await local.preparedDeviceID() : await connect.preparedDeviceID()
    }

    public func stateIsLocal() async -> Bool { usesLocal }

    /// The app answers this session's calls: not denied, and not waiting on the permission.
    private var usesLocal: Bool { current == .appleScript && !waitingForPermission }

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
    private enum StartHere { case started, notStarted, permissionPending }

    private func startHere(uris: [String]?, context: String?, startMs: Int?) async -> StartHere {
        guard current == .appleScript, startsOverConnect else { return .notStarted }
        if let until = connectStartsPausedUntil {
            guard now() >= until else { return .notStarted }
            Self.log.notice("Trying Connect again for song starts")
            connectStartsPausedUntil = nil
        }
        do {
            _ = try await local.prepare()
            localAnswered()
            // RIPdio owns repeat for its songs; a playlist Spotify plays keeps the user's.
            if uris != nil { await local.turnRepeatOff() }
            try await connect.playHere(uris: uris, contextURI: context, startMs: startMs)
            return .started
        } catch SpotifyScriptError.permissionPending {
            startWaiting()
            return .permissionPending
        } catch SpotifyScriptError.notPermitted {
            Self.log.notice("Not allowed to control Spotify; Connect plays for this session")
            current = .connect
            waitingForPermission = false
        } catch PlaybackEngineError.deviceNotFound {
            Self.log.notice("This Mac's Spotify isn't visible over Connect; songs start over AppleScript for \(Int(Self.connectRetryDelay), privacy: .public) s")
            connectStartsPausedUntil = now().addingTimeInterval(Self.connectRetryDelay)
        } catch SpotifyError.premiumRequired {
            // A free account: every Web API play is refused, so don't spend one per song (M-8).
            Self.log.notice("Web API plays need Premium; songs start over AppleScript for this session")
            startsOverConnect = false
        } catch {
            Self.log.notice("Web API play failed (\(String(describing: error), privacy: .public)); playing over AppleScript")
        }
        return .notStarted
    }

    /// Runs `body` on AppleScript; on "not permitted", switches to Connect for good and runs it
    /// there. Timeouts and other script errors are thrown as they are: they aren't a denial.
    /// Waiting on the permission (`permissionPending`): that call only runs on Connect.
    private func routed<T: Sendable>(_ body: (any PlaybackEngine) async throws -> T) async throws -> T {
        if current == .appleScript {
            do {
                let result = try await body(local)
                localAnswered()
                return result
            } catch SpotifyScriptError.notPermitted {
                current = .connect
                waitingForPermission = false
            } catch SpotifyScriptError.permissionPending {
                startWaiting()
            }
        }
        return try await body(connect)
    }

    private func startWaiting() {
        guard !waitingForPermission else { return }
        Self.log.notice("Waiting for permission to control Spotify; Connect plays meanwhile")
        waitingForPermission = true
    }

    /// A call went through the app: the permission came, so the app plays again.
    private func localAnswered() {
        guard waitingForPermission else { return }
        Self.log.notice("Allowed to control Spotify; back to the Spotify app")
        waitingForPermission = false
    }
}
