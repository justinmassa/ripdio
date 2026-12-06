import MediaPlayer
import Observation
import RIPdioKit

/// Feeds Control Center and the media keys from the coordinator, and sends their commands back.
@MainActor
final class NowPlayingBridge {
    private let coordinator: PlaybackCoordinator

    init(coordinator: PlaybackCoordinator) {
        self.coordinator = coordinator
    }

    func start() {
        registerCommands()
        observe()
    }

    private func registerCommands() {
        let center = MPRemoteCommandCenter.shared()
        let c = coordinator
        // Command handlers aren't main-actor isolated; hop over before touching the coordinator.
        center.playCommand.addTarget { @Sendable _ in
            Task { @MainActor in if !c.isPlaying { c.togglePlay() } }
            return .success
        }
        center.pauseCommand.addTarget { @Sendable _ in
            Task { @MainActor in if c.isPlaying { c.togglePlay() } }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { @Sendable _ in
            Task { @MainActor in c.togglePlay() }
            return .success
        }
        center.nextTrackCommand.addTarget { @Sendable _ in
            Task { @MainActor in c.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { @Sendable _ in
            Task { @MainActor in c.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { @Sendable event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let ms = Int(e.positionTime * 1000)
            Task { @MainActor in c.seek(ms: ms) }
            return .success
        }
    }

    /// Re-publishes whenever the track, play state or position changes.
    private func observe() {
        withObservationTracking {
            update()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func update() {
        let info = MPNowPlayingInfoCenter.default()
        guard let track = coordinator.nowPlaying else {
            info.nowPlayingInfo = nil
            info.playbackState = .stopped
            return
        }
        info.nowPlayingInfo = [
            MPMediaItemPropertyTitle: track.name,
            MPMediaItemPropertyArtist: track.artists.map(\.name).joined(separator: ", "),
            MPMediaItemPropertyAlbumTitle: track.album?.name ?? "",
            MPMediaItemPropertyPlaybackDuration: Double(track.durationMs) / 1000,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(coordinator.progressMs) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: coordinator.isPlaying ? 1.0 : 0.0,
        ]
        // macOS shows nothing in Control Center unless the state is set explicitly.
        info.playbackState = coordinator.isPlaying ? .playing : .paused
    }
}
