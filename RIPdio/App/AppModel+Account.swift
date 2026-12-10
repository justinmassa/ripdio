import Foundation
import RIPdioKit

/// The signed-in account: profile, library loads, sign-out.
extension AppModel {
    func loadProfile() async {
        await refreshProfile()
        await libraryTask().value
    }

    /// The account name and ID, remembered between launches so a failed /me (Spotify's daily
    /// limit, no connection) never shows "Not signed in" to someone who is signed in.
    func refreshProfile(_ known: SpotifyUser? = nil) async {
        let defaults = UserDefaults.standard
        var me = known
        if me == nil { me = try? await api.me() }
        if let me {
            userName = me.displayName ?? me.id
            userID = me.id
            defaults.set(userName, forKey: "profileName")
            defaults.set(me.id, forKey: "profileID")
        } else if userName == nil, isSignedIn {
            userName = defaults.string(forKey: "profileName")
            userID = defaults.string(forKey: "profileID")
        }
    }

    /// After a sign-in: a fresh profile and a fresh library load. The cached first load may have
    /// run (and failed) before there was a token, so it is replaced: a load still running is
    /// cancelled and waited for first, so two loads never write the library at once.
    func reloadAfterSignIn(profile: SpotifyUser? = nil) async {
        await refreshProfile(profile)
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
        guard (isSpotifyConfigured && isSignedIn) || isPreview else { return }
        await libraryTask().value
    }

    func libraryTask() -> Task<Void, Never> {
        if let libraryLoad { return libraryLoad }
        let t = Task { await refreshLibrary() }
        libraryLoad = t
        return t
    }

    /// Shows the library saved on disk for this account (no request), then asks Spotify what
    /// changed and updates the sidebar's playlist list. The account comes from the profile, or the
    /// one remembered from the last launch when the first load starts before /me answers.
    func refreshLibrary() async {
        // Whose library this would be isn't known yet: nothing is read or saved (library I3).
        guard !accountUnconfirmed else { return }
        restoreLibrary()
        await library.refresh()
        syncSidebarPlaylists()
    }

    /// Names the account to the library: before its first load this shows the copy on disk; after
    /// a load that ran before the account was known, it lets later syncs be saved.
    private func restoreLibrary() {
        guard let id = userID ?? UserDefaults.standard.string(forKey: "profileID") else { return }
        library.restore(userID: id)
        syncSidebarPlaylists()
    }

    /// Syncs when Favorites or Playlists appears or the app comes forward, at most every 3 hours.
    /// A sync asks only for what changed, but each one still counts against Spotify's daily limit.
    func refreshLibraryIfStale() async {
        // Signed out: a refresh could only fail into a "Sign in" strip at every activation.
        guard (isSpotifyConfigured && isSignedIn) || isPreview, !accountUnconfirmed else { return }
        restoreLibrary()
        await library.refreshIfStale(olderThan: .seconds(3 * 60 * 60))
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
        isSignedIn = false
        forgetAccount()
    }

    /// Drops everything that belonged to the signed-in account (profile, library, sidebar
    /// playlists, the queue and play log on disk, the Recommendations feed and the ListenBrainz
    /// taste profile) and stops polling Spotify until the next sign-in (`spotifyDidConnect`).
    func forgetAccount() {
        UserDefaults.standard.removeObject(forKey: Self.unconfirmedAccountKey)
        coordinator.forgetAccount()
        artistPages.removeAll()
        libraryLoad?.cancel()
        libraryLoad = nil
        library.reset()
        // Deletes the feed's file and clears the feed (`RecommendationFeed.clear()`).
        discovery.reset()
        // The preview never touches the real cache directory.
        if !isPreview {
            let taste = SpotifyResolver.defaultCacheDirectory.appendingPathComponent(TasteProfileBuilder.fileName)
            try? FileManager.default.removeItem(at: taste)
        }
        userName = nil
        UserDefaults.standard.removeObject(forKey: "profileName")
        UserDefaults.standard.removeObject(forKey: "profileID")
        userID = nil
        playlists = []
    }
}
