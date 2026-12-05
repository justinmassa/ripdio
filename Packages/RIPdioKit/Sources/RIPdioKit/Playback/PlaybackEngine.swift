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
}

public enum PlaybackEngineError: Error, Equatable, Sendable {
    case spotifyNotInstalled
    case deviceNotFound(waitedSeconds: Int)
}
