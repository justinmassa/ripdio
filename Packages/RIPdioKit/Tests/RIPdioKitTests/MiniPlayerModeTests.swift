import Foundation
import Testing
@testable import RIPdioKit

@Suite struct MiniPlayerModeTests {
    private func suite() -> (UserDefaults, () -> Void) {
        let name = "ripdio.tests.mini.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        return (d, { d.removePersistentDomain(forName: name) })
    }

    @Test func defaultsToNotMiniAndFloating() {
        let (d, done) = suite()
        defer { done() }
        let store = MiniPlayerModeStore(defaults: d)
        #expect(store.isMini == false)
        #expect(store.floats == true)
    }

    @Test func rememberedAcrossInstances() {
        let (d, done) = suite()
        defer { done() }
        MiniPlayerModeStore(defaults: d).isMini = true
        #expect(MiniPlayerModeStore(defaults: d).isMini == true)
        #expect(d.bool(forKey: "miniPlayerOpen") == true)
    }

    @Test func floatsSwitchPersists() {
        let (d, done) = suite()
        defer { done() }
        MiniPlayerModeStore(defaults: d).floats = false
        #expect(MiniPlayerModeStore(defaults: d).floats == false)
        #expect(d.object(forKey: "miniPlayerFloats") as? Bool == false)
    }
}
