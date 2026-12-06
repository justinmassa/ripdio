import Foundation
import Testing
@testable import RIPdioKit

/// The app owns one `RAIdioRequestGuard` and hands it to both rAIdio and Recommendations. A name
/// Spotify sent that one of them learned blocks both, and text allowed through one passes for both.
@Suite struct SharedRequestGuardTests {
    /// Builds its body from the conversation plus `leak` (text that came from no allowed source)
    /// and checks it with the checker it was handed, like a real provider.
    final class LeakyProvider: LLMProvider, @unchecked Sendable {
        let checker: any RequestChecking
        let leak: String
        let turn: @Sendable () -> LLMTurn
        init(_ checker: any RequestChecking, leak: String, _ turn: @escaping @Sendable () -> LLMTurn) {
            self.checker = checker; self.leak = leak; self.turn = turn
        }
        func complete(system: String, messages: [ChatMessage], tools: [ToolSpec]) async throws -> LLMTurn {
            let strings = [system] + messages.map { RAIdioAgentTests.text($0) } + [leak]
            try checker.check(try JSONEncoder().encode(["messages": strings]))
            return turn()
        }
    }

    static let leak = "Hidden Gem"

    static func raidio(_ g: RAIdioRequestGuard, learns names: Set<String>) -> RAIdioAgent {
        RAIdioAgent(makeProvider: { LeakyProvider($0, leak: leak) { RAIdioAgentTests.picksTurn(RAIdioAgentTests.picks(2)) } },
                    listenBrainz: { nil }, listenBrainzUsername: { nil }, tasteDescription: { "" },
                    resolver: RAIdioAgentTests.FakeResolver(), playlists: RAIdioAgentTests.FakeWriter(),
                    spotifyNames: { names }, requestGuard: g)
    }

    static func recommendations(_ g: RAIdioRequestGuard) -> RecommendationAgent {
        RecommendationAgent(makeProvider: { LeakyProvider($0, leak: leak) { RecTestData.submit(RecTestData.picks(3)) } },
                            requestGuard: g, spotifyNames: { [] })
    }

    @Test func oneGuardBlocksAndAllowsAlikeForRAIdioAndRecommendations() async throws {
        let shared = RAIdioRequestGuard()
        // rAIdio learns a library album's name from Spotify; the request carrying it is blocked.
        await #expect(throws: RAIdioError.blockedSpotifyData) {
            _ = try await Self.raidio(shared, learns: [Self.leak]).propose(prompt: "rainy sunday", targetCount: 1)
        }
        // Recommendations never saw that name itself, yet the shared guard blocks it there too.
        await #expect(throws: RAIdioError.blockedSpotifyData) {
            _ = try await Self.recommendations(shared).recommend(profile: RecTestData.profile, exclude: [], count: 3)
        }
        // Control: a guard of its own would have let it through.
        let alone = try await Self.recommendations(RAIdioRequestGuard()).recommend(profile: RecTestData.profile,
                                                                                    exclude: [], count: 3)
        #expect(alone.count == 3)

        // The user typed the name themselves (allowed text): now it passes for both.
        shared.allow("I keep playing \(Self.leak)")
        let picks = try await Self.recommendations(shared).recommend(profile: RecTestData.profile, exclude: [], count: 3)
        #expect(picks.count == 3)
        let list = try await Self.raidio(shared, learns: [Self.leak]).propose(prompt: "rainy sunday", targetCount: 1)
        #expect(list.tracks.count == 1)
    }

    /// Each agent hands its provider exactly the guard it was built with.
    @Test func bothProvidersAreHandedTheSharedGuard() async throws {
        let shared = RAIdioRequestGuard()
        let seen = LockedBox<[ObjectIdentifier]>([])
        let raidio = RAIdioAgent(makeProvider: { checker in
            seen.mutate { $0.append(ObjectIdentifier(checker as AnyObject)) }
            return LeakyProvider(checker, leak: "") { RAIdioAgentTests.picksTurn(RAIdioAgentTests.picks(2)) }
        }, listenBrainz: { nil }, listenBrainzUsername: { nil }, tasteDescription: { "" },
           resolver: RAIdioAgentTests.FakeResolver(), playlists: RAIdioAgentTests.FakeWriter(),
           spotifyNames: { [] }, requestGuard: shared)
        let recs = RecommendationAgent(makeProvider: { checker in
            seen.mutate { $0.append(ObjectIdentifier(checker as AnyObject)) }
            return LeakyProvider(checker, leak: "") { RecTestData.submit(RecTestData.picks(3)) }
        }, requestGuard: shared, spotifyNames: { [] })
        _ = try await raidio.propose(prompt: "x", targetCount: 1)
        _ = try await recs.recommend(profile: RecTestData.profile, exclude: [], count: 3)
        #expect(seen.value == [ObjectIdentifier(shared), ObjectIdentifier(shared)])
    }
}
