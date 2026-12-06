import Foundation
import RIPdioKit

extension AppModel {
    /// rAIdio over the real services. The provider, model, key and Last.fm details are read on
    /// each request, so changes in Settings apply without a relaunch. Spotify lookups share the
    /// discovery resolver (and its four-request limiter).
    static func liveRAIdio(api: SpotifyAPI, corpus: SpotifyNameCorpus, resolver: SpotifyResolver) -> RAIdioPanelModel {
        let keychain = KeychainStore(service: keychainService)
        let key: @Sendable (SecretKey) -> String? = { keychain.get($0) }
        let agent = RAIdioAgent(
            makeProvider: { checker in
                let s = Settings()
                return try LLMProviders.make(kind: s.aiProvider, model: s.aiModel,
                                             compatibleBaseURL: s.compatibleBaseURL, key: key, checker: checker)
            },
            lastFM: {
                guard let k = keychain.get(.lastfmAPIKey), !k.isEmpty else { return nil }
                return LastFM(apiKey: k)
            },
            lastfmUsername: { Settings().lastfmUsername },
            resolver: resolver,
            playlists: api,
            // Every name decoded from any Spotify response this session (library, search, albums,
            // playback): the guard blocks any that reach a request without also coming from the
            // user, Last.fm or the model.
            spotifyNames: { corpus.names },
            requestGuard: RAIdioRequestGuard(observer: requestLog))
        return RAIdioPanelModel(agent: agent, hasKey: {
            let kind = Settings().aiProvider
            // A compatible server (Ollama, LM Studio) may need no key.
            if kind == .compatible { return true }
            let k = keychain.get(LLMProviders.secretKey(for: kind)) ?? ""
            return !k.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })
    }

    /// DEBUG `-RIPdioRAIdioLog`: prints each outbound AI request body (never a key: keys travel in
    /// headers) so a tester can confirm nothing from Spotify is sent.
    private static var requestLog: (@Sendable (Data) -> Void)? {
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
