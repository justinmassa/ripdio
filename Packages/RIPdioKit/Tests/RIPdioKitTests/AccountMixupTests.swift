import Foundation
import Testing
@testable import RIPdioKit

// MARK: - Review fix 8: account mix-ups

/// "Sign in again" as someone else must forget the first account before anything loads.
@Suite struct AccountSwitchTests {
    @Test func aDifferentAccountIsForgotten() {
        #expect(SpotifyAccountSwitch.mustForget(previousID: "alice", signedInID: "bob"))
    }

    @Test func theSameAccountKeepsEverything() {
        #expect(!SpotifyAccountSwitch.mustForget(previousID: "alice", signedInID: "alice"))
    }

    @Test func aFirstSignInHasNothingToForget() {
        #expect(!SpotifyAccountSwitch.mustForget(previousID: nil, signedInID: "bob"))
        #expect(!SpotifyAccountSwitch.mustForget(previousID: nil, signedInID: nil))
    }

    /// /me failed right after the sign-in: whose library this is can't be told, so the old one
    /// is forgotten rather than have the new account's rows saved under the old ID.
    @Test func anUnknownAccountAfterAPreviousOneIsForgotten() {
        #expect(SpotifyAccountSwitch.mustForget(previousID: "alice", signedInID: nil))
    }
}

/// rAIdio and AI Recommendations never spend a paid AI call while Spotify isn't signed in.
@Suite struct NotSignedInAICostsNothingTests {
    @Test func raidioThrowsBeforeAnyAIRequest() async throws {
        let provider = RAIdioAgentTests.FakeProvider { _, _ in RAIdioAgentTests.picksTurn(RAIdioAgentTests.picks(3)) }
        let made = LockedBox(0)
        let agent = RAIdioAgent(makeProvider: { _ in made.mutate { $0 += 1 }; return provider },
                                listenBrainz: { nil }, listenBrainzUsername: { nil }, tasteDescription: { "" },
                                resolver: RAIdioAgentTests.FakeResolver(), playlists: RAIdioAgentTests.FakeWriter(),
                                spotifyNames: { [] }, requestGuard: RAIdioRequestGuard(),
                                spotifySignedIn: { false })
        await #expect(throws: RAIdioError.spotifyNotSignedIn) { _ = try await agent.propose(prompt: "rainy jazz") }
        await #expect(throws: RAIdioError.spotifyNotSignedIn) { _ = try await agent.refine("more horns") }
        #expect(made.value == 0)
        #expect(provider.calls.value.isEmpty)
    }

    @Test func recommendationsThrowBeforeAnyAIRequest() async throws {
        let rig = FeedRig()
        defer { rig.cleanUp() }
        let feed = rig.feed(spotifySignedIn: { false })
        await #expect(throws: SpotifyAuthError.notSignedIn) { _ = try await feed.load(force: true) }
        await #expect(throws: SpotifyAuthError.notSignedIn) { _ = try await feed.more() }
        #expect(rig.fakeAgent.calls.value.isEmpty)
        #expect(rig.resolver.looked.value.isEmpty)
        // The message is the sign-in one, with the way to Spotify setup.
        #expect(UserFacingError(SpotifyAuthError.notSignedIn).action == .spotifySetup)
    }
}
