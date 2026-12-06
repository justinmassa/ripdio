import Foundation
import Testing
@testable import RIPdioKit

@Suite struct KeychainStoreTests {
    @Test func roundTrip() throws {
        let store = KeychainStore(service: "app.ripdio.tests.\(UUID().uuidString)")
        defer { store.deleteItem() }
        #expect(store.get(.spotifyClientID) == nil)
        try store.set("secret-1", for: .spotifyClientID)
        #expect(store.get(.spotifyClientID) == "secret-1")
        try store.set("secret-2", for: .spotifyClientID)
        #expect(store.get(.spotifyClientID) == "secret-2")
        store.remove(.spotifyClientID)
        #expect(store.get(.spotifyClientID) == nil)
    }

    /// deleteItem removes the Keychain item itself, not just a field, and forgets the cached copy,
    /// so the next read goes back to the Keychain and finds nothing.
    @Test func deleteItemRemovesTheItem() throws {
        let store = KeychainStore(service: "app.ripdio.tests.\(UUID().uuidString)")
        defer { store.deleteItem() }
        try store.set("secret", for: .spotifyClientID)
        store.deleteItem()
        #expect(store.get(.spotifyClientID) == nil)
    }
}

@Suite struct ListenBrainzSecretTests {
    @Test func tokenRoundTrips() throws {
        let store = KeychainStore(service: "app.ripdio.tests.\(UUID().uuidString)")
        defer { store.deleteItem() }
        #expect(store.get(.listenBrainzToken) == nil)
        try store.set("tok-1", for: .listenBrainzToken)
        #expect(store.get(.listenBrainzToken) == "tok-1")
        store.remove(.listenBrainzToken)
        #expect(store.get(.listenBrainzToken) == nil)
    }

    @Test func removeRawDeletesLegacyEntry() throws {
        let store = KeychainStore(service: "app.ripdio.tests.\(UUID().uuidString)")
        defer { store.deleteItem() }
        try store.set("keep-me", for: .spotifyClientID)
        try store.setRaw("old-key", for: "listenBrainzToken")
        #expect(store.get(.listenBrainzToken) == "old-key")
        store.removeRaw("listenBrainzToken")
        #expect(store.get(.listenBrainzToken) == nil)
        #expect(store.get(.spotifyClientID) == "keep-me")
        // Survives a fresh read of the single item (not just the in-memory copy).
        store.removeRaw("listenBrainzToken")
        #expect(store.get(.spotifyClientID) == "keep-me")
    }
}

@Suite struct SettingsTests {
    @Test func tasteCappedAt500() {
        let name = "ripdio.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        var s = Settings(defaults: d)
        #expect(s.tasteDescription == "")
        s.tasteDescription = "  " + String(repeating: "a", count: 600) + "  "
        #expect(s.tasteDescription.count == 500)
        #expect(Settings(defaults: d).tasteDescription == String(repeating: "a", count: 500))
        s.tasteDescription = "  jazz and synths \n"
        #expect(s.tasteDescription == "jazz and synths")
    }

    @Test func usernameStoredInDefaults() {
        let name = "ripdio.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        var s = Settings(defaults: d)
        #expect(s.listenBrainzUsername == nil)
        s.listenBrainzUsername = "rob"
        #expect(d.string(forKey: "listenBrainzUsername") == "rob")
        #expect(Settings(defaults: d).listenBrainzUsername == "rob")
    }

    @Test func defaultsAndPersistence() {
        let name = "ripdio.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        var s = Settings(defaults: d)
        #expect(s.autoPlay == true)
        #expect(s.adventurousness == 0.5)
        #expect(s.aiProvider == .anthropic)
        #expect(s.aiModel == "")
        #expect(s.compatibleBaseURL == nil)
        s.aiProvider = .gemini
        s.autoPlay = false
        s.compatibleBaseURL = URL(string: "http://localhost:1234/v1")
        let s2 = Settings(defaults: d)
        #expect(s2.aiProvider == .gemini)
        #expect(s2.autoPlay == false)
        #expect(s2.compatibleBaseURL?.absoluteString == "http://localhost:1234/v1")
    }

    @Test func appearanceDefaultsToLightAndPersists() {
        let name = "ripdio.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        var s = Settings(defaults: d)
        #expect(s.appearance == .light)
        s.appearance = .dark
        #expect(Settings(defaults: d).appearance == .dark)
        s.appearance = .system
        #expect(Settings(defaults: d).appearance == .system)
        d.set("purple", forKey: "appearance")
        #expect(Settings(defaults: d).appearance == .light)
    }

    @Test func modernChromeDefaultsOffAndPersists() {
        let name = "ripdio.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        var s = Settings(defaults: d)
        #expect(s.modernChrome == false)
        s.modernChrome = true
        #expect(Settings(defaults: d).modernChrome == true)
    }

    @Test func appearanceLaunchOverride() {
        #expect(AppearanceMode.launchOverride(in: ["RIPdio", "-RIPdioAppearance", "dark"]) == .dark)
        #expect(AppearanceMode.launchOverride(in: ["RIPdio", "-RIPdioAppearance", "light"]) == .light)
        #expect(AppearanceMode.launchOverride(in: ["RIPdio", "-RIPdioAppearance"]) == nil)
        #expect(AppearanceMode.launchOverride(in: ["RIPdio", "-RIPdioAppearance", "neon"]) == nil)
        #expect(AppearanceMode.launchOverride(in: ["RIPdio"]) == nil)
    }
}
