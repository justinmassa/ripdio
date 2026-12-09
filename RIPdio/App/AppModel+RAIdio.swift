import Foundation
import RIPdioKit

extension AppModel {
    /// rAIdio over the real services. The provider, model, key, ListenBrainz username and typed
    /// taste are read on each request, so changes in Settings apply without a relaunch. Spotify
    /// lookups share the discovery resolver (and its four-request limiter). `requestGuard` is the
    /// app's one guard, shared with Recommendations.
    static func liveRAIdio(api: SpotifyAPI, corpus: SpotifyNameCorpus, resolver: SpotifyResolver,
                           listenBrainz hub: ListenBrainzHub, requestGuard: RAIdioRequestGuard) -> RAIdioPanelModel {
        let keychain = KeychainStore(service: keychainService)
        let key: @Sendable (SecretKey) -> String? = { keychain.get($0) }
        let agent = RAIdioAgent(
            makeProvider: { checker in
                let s = Settings()
                return try LLMProviders.make(kind: s.aiProvider, model: s.aiModel,
                                             compatibleBaseURL: s.compatibleBaseURL, key: key, checker: checker)
            },
            listenBrainz: { hub.raidio },
            listenBrainzUsername: { Settings().listenBrainzUsername },
            tasteDescription: { Settings().tasteDescription },
            resolver: resolver,
            playlists: api,
            // Every name decoded from any Spotify response this session (library, search, albums,
            // playback): the guard blocks any that reach a request without also coming from the
            // user, ListenBrainz or the model.
            spotifyNames: { corpus.names },
            requestGuard: requestGuard,
            // Not signed in: no AI request (every Spotify lookup would fail).
            spotifySignedIn: { !(keychain.get(.spotifyRefreshToken) ?? "").isEmpty })
        return RAIdioPanelModel(agent: agent, hasKey: {
            isAIProviderSetUp(settings: Settings()) { keychain.get($0) }
        })
    }

    /// rAIdio has what it needs: a key for the chosen provider, or for an OpenAI-compatible server
    /// (Ollama, LM Studio; it may need no key) a saved base URL.
    nonisolated static func isAIProviderSetUp(settings: Settings, key: (SecretKey) -> String?) -> Bool {
        let kind = settings.aiProvider
        if kind == .compatible { return settings.compatibleBaseURL != nil }
        let k = key(LLMProviders.secretKey(for: kind)) ?? ""
        return !k.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// DEBUG `-RIPdioRAIdioLog`: prints each outbound AI request body (never a key: keys travel in
    /// headers) so a tester can confirm nothing from Spotify is sent.
    static var requestLog: (@Sendable (Data) -> Void)? {
        #if DEBUG
        guard CommandLine.arguments.contains("-RIPdioRAIdioLog") else { return nil }
        return { body in
            FileHandle.standardError.write(Data("rAIdio request: ".utf8) + body + Data("\n".utf8))
        }
        #else
        return nil
        #endif
    }
}
