import Foundation
import RIPdioKit

/// The signed-in account: profile, library loads, sign-out.
extension AppModel {
    func loadProfile() async {
        if let me = try? await api.me() {
            userName = me.displayName ?? me.id
            userID = me.id
        }
        await libraryTask().value
    }

    /// After a sign-in: a fresh profile and a fresh library load. The cached first load may have
    /// run (and failed) before there was a token, so it is replaced: a load still running is
    /// cancelled and waited for first, so two loads never write the library at once.
    func reloadAfterSignIn() async {
        if let me = try? await api.me() {
            userName = me.displayName ?? me.id
            userID = me.id
        }
        if let old = libraryLoad {
            old.cancel()
            await old.value
        }
        let t = Task { await refreshLibrary() }
        libraryLoad = t
        await t.value
    }

    /// Returns once the first library load has finished (starting it if nothing has yet).
    func awaitLibrary() async {
        guard isSpotifyConfigured || isPreview else { return }
        await libraryTask().value
    }

    func libraryTask() -> Task<Void, Never> {
        if let libraryLoad { return libraryLoad }
        let t = Task { await refreshLibrary() }
        libraryLoad = t
        return t
    }

    /// Reloads Favorites and Playlists, then the sidebar's playlist list.
    func refreshLibrary() async {
        await library.refresh()
        syncSidebarPlaylists()
    }

    /// Reloads when Favorites or Playlists appears or the app comes forward, at most once a minute.
    func refreshLibraryIfStale() async {
        guard isSpotifyConfigured || isPreview else { return }
        await library.refreshIfStale(olderThan: .seconds(60))
        syncSidebarPlaylists()
    }

    func syncSidebarPlaylists() {
        playlists = library.playlists.map {
            SidebarPlaylist(id: $0.id, name: $0.name, editable: isEditable($0))
        }
    }

    /// The user's own playlists and collaborative ones can be changed; followed ones can't.
    func isEditable(_ p: Playlist) -> Bool {
        p.collaborative || (userID != nil && p.ownerID == userID)
    }

    func signOut() {
        guard let auth = tokens.auth else { return }
        Task { await auth.signOut() }
        forgetAccount()
    }

    /// Drops everything that belonged to the signed-in account (profile, library, sidebar
    /// playlists, the queue and play log on disk) and stops polling Spotify until the next
    /// sign-in (`spotifyDidConnect`).
    func forgetAccount() {
        coordinator.forgetAccount()
        libraryLoad?.cancel()
        libraryLoad = nil
        library.reset()
        discovery.reset()
        userName = nil
        userID = nil
        playlists = []
    }
}
