import Foundation

/// Why the coordinator might ask Spotify's Web API what plays on other devices.
public enum ProbeTrigger: Sendable, Equatable {
    case launch
    case appActivated
    /// The Spotify app on this Mac paused or stopped mid-song without RIPdio asking: usually
    /// playback moved to a phone or speaker.
    case unexpectedLocalStop
    /// Another device is in charge: keep the remote bar current.
    case remoteTick
}

/// When to probe `GET /me/player`. With the AppleScript engine nothing local shows a phone
/// starting to play, and every probe spends the daily request budget, so: at launch; on app
/// activation while nothing plays here (at most every 15 minutes; always while remote); once,
/// 3 s after an unexpected local stop; and every 60 s while remote, only with RIPdio in front.
public struct RemoteProbePolicy: Sendable, Equatable {
    public static let idleGap: TimeInterval = 900
    public static let remoteInterval: TimeInterval = 60
    public static let unexpectedStopDelay: TimeInterval = 3

    public var lastProbe: Date?

    public init(lastProbe: Date? = nil) { self.lastProbe = lastProbe }

    public func shouldProbe(_ trigger: ProbeTrigger, now: Date, mode: PlaybackMode,
                            localPlaying: Bool, appActive: Bool) -> Bool {
        let remote: Bool = if case .remote = mode { true } else { false }
        switch trigger {
        case .launch, .unexpectedLocalStop:
            return true
        case .appActivated:
            if remote { return true }
            if localPlaying { return false }
            return elapsed(now) >= Self.idleGap
        case .remoteTick:
            return remote && appActive && elapsed(now) >= Self.remoteInterval
        }
    }

    private func elapsed(_ now: Date) -> TimeInterval {
        lastProbe.map { now.timeIntervalSince($0) } ?? .infinity
    }
}
