import Foundation

/// One-time removal of what the Last.fm version of the app left behind: the API key in the
/// Keychain item, the saved username, and cached Last.fm results. Runs once (a flag in
/// UserDefaults), leaves everything else alone, and never throws: a file that won't delete is
/// harmless.
///
/// The raw strings below ("lastfmAPIKey", "lastfmUsername", "lastfm-listeners.json") name things an
/// old install may still hold. The app no longer has a type or key for them, so they stay as literals.
/// This file and its test are the only places the old service is named.
public enum LegacyCleanup {
    static let doneKey = "legacyLastFMCleanupDone"

    public static func run(keychain: KeychainStore, defaults: UserDefaults, cacheDirectory: URL) {
        guard !defaults.bool(forKey: doneKey) else { return }
        keychain.removeRaw("lastfmAPIKey")
        defaults.removeObject(forKey: "lastfmUsername")

        let fm = FileManager.default
        try? fm.removeItem(at: cacheDirectory.appendingPathComponent("lastfm-listeners.json"))

        let discovery = cacheDirectory.appendingPathComponent("discovery")
        let exact: Set<String> = ["trending-everyone.json", "recommendations.json", "tags.json"]
        let names = (try? fm.contentsOfDirectory(atPath: discovery.path)) ?? []
        for name in names where exact.contains(name) || (name.hasPrefix("tag-") && name.hasSuffix(".json")) {
            try? fm.removeItem(at: discovery.appendingPathComponent(name))
        }
        defaults.set(true, forKey: doneKey)
    }
}
