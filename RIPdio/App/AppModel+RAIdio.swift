import Foundation
import RIPdioKit

extension AppModel {
    /// rAIdio over the real services. The provider, model, key and Last.fm details are read on
    /// each request, so changes in Settings apply without a relaunch. Spotify lookups share the
    /// discovery resolver (and its four-request limiter).
    static func liveRAIdio(api: SpotifyAPI, library: LibraryStore, resolver: SpotifyResolver) -> RAIdioPanelModel {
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
            // Every name the library loaded from Spotify: the guard blocks any that reach a request
            // without also coming from the user, Last.fm or the model.
            spotifyNames: {
                await MainActor.run {
                    var names = Set(library.playlists.map(\.name))
                    for a in library.albums { names.insert(a.name); names.formUnion(a.artists.map(\.name)) }
                    for t in library.tracks {
                        names.insert(t.name); names.formUnion(t.artists.map(\.name))
                        if let album = t.album?.name { names.insert(album) }
                    }
                    names.formUnion(library.artists.map(\.name))
                    return names
                }
            },
            requestGuard: RAIdioRequestGuard(observer: requestLog))
        return RAIdioPanelModel(agent: agent, hasKey: {
            let k = keychain.get(LLMProviders.secretKey(for: Settings().aiProvider)) ?? ""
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
