import Foundation

public protocol PlaybackEngine: Sendable {
    /// Makes sure a playback target exists on this Mac and returns it.
    func prepare() async throws -> Device
    func play(trackURIs: [String], startMs: Int) async throws
    /// `play`, naming the song so an engine can recognise a region-relinked copy of it.
    func play(trackURIs: [String], startMs: Int, expecting: ExpectedTrack?) async throws
    func pause() async throws
    func resume() async throws
    func seek(ms: Int) async throws
    func setVolume(_ percent: Int) async throws
    func state() async throws -> PlaybackState?
    func devices() async throws -> [Device]
    func transferHere() async throws
    /// The device ID `prepare()` settled on, or nil before the first prepare. The coordinator
    /// decides "is this device the Mac" by this ID, because `prepare()` may pick a device whose
    /// name differs from the computer's name.
    func preparedDeviceID() async -> String?
    /// Transport for whichever device is active (the remote bar: a phone or speaker in charge).
    func sendToActiveDevice(_ command: ActiveDeviceCommand) async throws
    func playContext(_ uri: String, shuffle: Bool) async throws
    /// True when `state()` is read on this Mac at no Web API cost (the AppleScript engine).
    func stateIsLocal() async -> Bool
    /// The Web API's view of playback on any device (a phone or speaker in charge).
    func remoteState() async throws -> PlaybackState?
    /// Whether `device` is this Mac.
    func isLocalDevice(_ device: Device) async -> Bool
    /// Spotify's own skip on this Mac.
    func nextTrack() async throws
    func previousTrack() async throws
}

public enum ActiveDeviceCommand: Sendable, Equatable {
    case pause, resume
    case seek(ms: Int)
    /// Spotify's own skip, for a playlist Spotify plays as a whole (`playContext`).
    case next, previous
}

extension PlaybackEngine {
    public func preparedDeviceID() async -> String? { nil }

    public func sendToActiveDevice(_ command: ActiveDeviceCommand) async throws {
        switch command {
        case .pause: try await pause()
        case .resume: try await resume()
        case .seek(let ms): try await seek(ms: ms)
        case .next, .previous: throw PlaybackEngineError.unsupported
        }
    }

    /// Plays a whole Spotify playlist on this Mac, Spotify choosing the songs. For playlists
    /// whose song list Spotify won't show RIPdio (other people's, since February 2026).
    public func playContext(_ uri: String, shuffle: Bool) async throws { throw PlaybackEngineError.unsupported }

    public func play(trackURIs: [String], startMs: Int, expecting: ExpectedTrack?) async throws {
        try await play(trackURIs: trackURIs, startMs: startMs)
    }

    public func stateIsLocal() async -> Bool { false }
    public func remoteState() async throws -> PlaybackState? { try await state() }

    /// By the prepared device ID only: the default can't see the computer's name, so a caller
    /// using this default keeps its own name fallback. The shipped engines override it.
    public func isLocalDevice(_ device: Device) async -> Bool {
        guard let prepared = await preparedDeviceID(), let id = device.id else { return false }
        return id == prepared
    }

    public func nextTrack() async throws { throw PlaybackEngineError.unsupported }
    public func previousTrack() async throws { throw PlaybackEngineError.unsupported }
}

public enum PlaybackEngineError: Error, Equatable, Sendable {
    case spotifyNotInstalled
    case deviceNotFound(waitedSeconds: Int)
    case unsupported
    /// Spotify took the play but never moved: still stopped, or still on the song it had (not
    /// signed in, offline, still starting up). Not the song's fault, so nothing is skipped.
    case spotifyNotReady
    /// An ad is playing (a free account) and Spotify ignores plays until it ends.
    case adPlaying
}

extension PlaybackEngineError {
    /// Spotify's URIs for an ad between songs on a free account.
    static func isAd(_ uri: String?) -> Bool { uri?.hasPrefix("spotify:ad:") == true }
}
