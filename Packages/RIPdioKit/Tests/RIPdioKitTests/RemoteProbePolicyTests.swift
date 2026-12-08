import Foundation
import Testing
@testable import RIPdioKit

/// When the coordinator may ask Spotify's Web API what plays on other devices: AppleScript sees
/// only this Mac, and every probe spends the daily request budget.
@Suite struct RemoteProbePolicyTests {
    private let t0 = Date(timeIntervalSince1970: 10_000)

    private func policy(lastProbeAgo seconds: TimeInterval?) -> RemoteProbePolicy {
        RemoteProbePolicy(lastProbe: seconds.map { t0.addingTimeInterval(-$0) })
    }

    @Test func launchAlwaysProbes() {
        #expect(policy(lastProbeAgo: nil).shouldProbe(.launch, now: t0, mode: .local, localPlaying: false, appActive: true))
        #expect(policy(lastProbeAgo: 1).shouldProbe(.launch, now: t0, mode: .local, localPlaying: true, appActive: false))
    }

    @Test func activationWhileLocalPlayingSkips() {
        #expect(!policy(lastProbeAgo: nil).shouldProbe(.appActivated, now: t0, mode: .local,
                                                       localPlaying: true, appActive: true))
    }

    @Test func activationIdleRespectsGap() {
        #expect(!policy(lastProbeAgo: 600).shouldProbe(.appActivated, now: t0, mode: .local,
                                                       localPlaying: false, appActive: true))
        #expect(policy(lastProbeAgo: 901).shouldProbe(.appActivated, now: t0, mode: .local,
                                                      localPlaying: false, appActive: true))
        #expect(policy(lastProbeAgo: nil).shouldProbe(.appActivated, now: t0, mode: .local,
                                                      localPlaying: false, appActive: true))
    }

    @Test func activationInRemoteModeProbes() {
        #expect(policy(lastProbeAgo: 5).shouldProbe(.appActivated, now: t0, mode: .remote(deviceName: "Phone"),
                                                    localPlaying: false, appActive: true))
    }

    @Test func unexpectedStopAlwaysProbes() {
        #expect(policy(lastProbeAgo: 1).shouldProbe(.unexpectedLocalStop, now: t0, mode: .local,
                                                    localPlaying: false, appActive: false))
    }

    @Test func remoteTickOnlyWhileActiveAndRemote() {
        let remote = PlaybackMode.remote(deviceName: "Phone")
        #expect(policy(lastProbeAgo: 61).shouldProbe(.remoteTick, now: t0, mode: remote, localPlaying: false, appActive: true))
        #expect(!policy(lastProbeAgo: 61).shouldProbe(.remoteTick, now: t0, mode: remote, localPlaying: false, appActive: false))
        #expect(!policy(lastProbeAgo: 61).shouldProbe(.remoteTick, now: t0, mode: .local, localPlaying: false, appActive: true))
        #expect(!policy(lastProbeAgo: 30).shouldProbe(.remoteTick, now: t0, mode: remote, localPlaying: false, appActive: true))
    }
}
