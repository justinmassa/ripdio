import Foundation

/// Non-secret preferences, UserDefaults-backed. Secrets belong in `KeychainStore`.
public struct Settings: @unchecked Sendable {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private enum Key {
        static let lastfmUsername = "lastfmUsername"
        static let aiProvider = "aiProvider"
        static let aiModel = "aiModel"
        static let compatibleBaseURL = "compatibleBaseURL"
        static let autoPlay = "autoPlay"
        static let adventurousness = "adventurousness"
    }

    public var lastfmUsername: String? {
        get { defaults.string(forKey: Key.lastfmUsername) }
        set { defaults.set(newValue, forKey: Key.lastfmUsername) }
    }

    public var aiProvider: AIProviderKind {
        get { defaults.string(forKey: Key.aiProvider).flatMap(AIProviderKind.init(rawValue:)) ?? .anthropic }
        set { defaults.set(newValue.rawValue, forKey: Key.aiProvider) }
    }

    public var aiModel: String {
        get { defaults.string(forKey: Key.aiModel) ?? "" }
        set { defaults.set(newValue, forKey: Key.aiModel) }
    }

    public var compatibleBaseURL: URL? {
        get { defaults.string(forKey: Key.compatibleBaseURL).flatMap(URL.init(string:)) }
        set { defaults.set(newValue?.absoluteString, forKey: Key.compatibleBaseURL) }
    }

    public var autoPlay: Bool {
        get { defaults.object(forKey: Key.autoPlay) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.autoPlay) }
    }

    public var adventurousness: Double {
        get { defaults.object(forKey: Key.adventurousness) as? Double ?? 0.5 }
        set { defaults.set(newValue, forKey: Key.adventurousness) }
    }
}
