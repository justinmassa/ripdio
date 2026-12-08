import Foundation

/// Whether RIPdio is in mini player mode (remembered across quits) and whether the mini player
/// floats over other apps. UserDefaults-backed; the app passes `.standard`, tests a private suite.
/// `@unchecked`: UserDefaults is thread-safe but not marked Sendable (same as `Settings`).
public struct MiniPlayerModeStore: @unchecked Sendable {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    private enum Key {
        static let isMini = "miniPlayerOpen"
        static let floats = "miniPlayerFloats"
    }

    /// True while the strip is showing in place of the big window. Off by default.
    public var isMini: Bool {
        get { defaults.bool(forKey: Key.isMini) }
        nonmutating set { defaults.set(newValue, forKey: Key.isMini) }
    }

    /// The strip stays on top of other windows. On by default.
    public var floats: Bool {
        get { defaults.object(forKey: Key.floats) as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: Key.floats) }
    }
}
