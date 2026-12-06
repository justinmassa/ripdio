import Foundation

public protocol PlaybackEngine: Sendable {
    /// Makes sure a playback target exists on this Mac and returns it.
    func prepare() async throws -> Device
    func play(trackURIs: [String], startMs: Int) async throws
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
}

public enum ActiveDeviceCommand: Sendable, Equatable {
    case pause, resume
    case seek(ms: Int)
}

extension PlaybackEngine {
    public func preparedDeviceID() async -> String? { nil }

    public func sendToActiveDevice(_ command: ActiveDeviceCommand) async throws {
        switch command {
        case .pause: try await pause()
        case .resume: try await resume()
        case .seek(let ms): try await seek(ms: ms)
        }
    }
}

public enum PlaybackEngineError: Error, Equatable, Sendable {
    case spotifyNotInstalled
    case deviceNotFound(waitedSeconds: Int)
}
