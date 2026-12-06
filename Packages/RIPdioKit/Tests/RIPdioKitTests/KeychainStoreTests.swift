import Foundation
import Testing
@testable import RIPdioKit

@Suite struct KeychainStoreTests {
    @Test func roundTrip() throws {
        let store = KeychainStore(service: "app.ripdio.tests.\(UUID().uuidString)")
        #expect(store.get(.lastfmAPIKey) == nil)
        try store.set("secret-1", for: .lastfmAPIKey)
        #expect(store.get(.lastfmAPIKey) == "secret-1")
        try store.set("secret-2", for: .lastfmAPIKey)
        #expect(store.get(.lastfmAPIKey) == "secret-2")
        store.remove(.lastfmAPIKey)
        #expect(store.get(.lastfmAPIKey) == nil)
    }
}

@Suite struct SettingsTests {
    @Test func defaultsAndPersistence() {
        let name = "ripdio.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        var s = Settings(defaults: d)
        #expect(s.autoPlay == true)
        #expect(s.adventurousness == 0.5)
        #expect(s.aiProvider == .anthropic)
        #expect(s.aiModel == "")
        #expect(s.lastfmUsername == nil)
        #expect(s.compatibleBaseURL == nil)
        s.aiProvider = .gemini
        s.lastfmUsername = "bob"
        s.autoPlay = false
        s.compatibleBaseURL = URL(string: "http://localhost:1234/v1")
        let s2 = Settings(defaults: d)
        #expect(s2.aiProvider == .gemini)
        #expect(s2.lastfmUsername == "bob")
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
