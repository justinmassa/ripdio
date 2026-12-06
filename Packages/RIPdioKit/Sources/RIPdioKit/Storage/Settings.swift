import Foundation

/// Light (classic Rdio, the default), dark, or follow macOS.
public enum AppearanceMode: String, CaseIterable, Sendable {
    case system, light, dark

    /// The DEBUG `-RIPdioAppearance dark|light|system` launch argument, for screenshots.
    public static func launchOverride(in arguments: [String]) -> AppearanceMode? {
        guard let i = arguments.firstIndex(of: "-RIPdioAppearance"), i + 1 < arguments.count else { return nil }
        return AppearanceMode(rawValue: arguments[i + 1])
    }
}

/// Non-secret preferences, UserDefaults-backed. Secrets belong in `KeychainStore`.
public struct Settings: @unchecked Sendable {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private enum Key {
        static let lastfmUsername = "lastfmUsername"
        static let listenBrainzUsername = "listenBrainzUsername"
        static let tasteDescription = "tasteDescription"
        static let aiProvider = "aiProvider"
        static let aiModel = "aiModel"
        static let compatibleBaseURL = "compatibleBaseURL"
        static let autoPlay = "autoPlay"
        static let adventurousness = "adventurousness"
        static let appearance = "appearance"
        static let raidioDisclosureAccepted = "raidioDisclosureAccepted"
        static let modernChrome = "modernChrome"
    }

    public var lastfmUsername: String? {
        get { defaults.string(forKey: Key.lastfmUsername) }
        set { defaults.set(newValue, forKey: Key.lastfmUsername) }
    }

    /// The person's ListenBrainz username. Their token is a secret and lives in `KeychainStore`.
    public var listenBrainzUsername: String? {
        get { defaults.string(forKey: Key.listenBrainzUsername) }
        set { defaults.set(newValue, forKey: Key.listenBrainzUsername) }
    }

    /// A few words about their taste, for rAIdio. Trimmed, and cut to 500 characters.
    public static let tasteDescriptionLimit = 500
    public var tasteDescription: String {
        get { defaults.string(forKey: Key.tasteDescription) ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(String(trimmed.prefix(Self.tasteDescriptionLimit)), forKey: Key.tasteDescription)
        }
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

    public var appearance: AppearanceMode {
        get { defaults.string(forKey: Key.appearance).flatMap(AppearanceMode.init(rawValue:)) ?? .light }
        set { defaults.set(newValue.rawValue, forKey: Key.appearance) }
    }

    /// True once the user has read rAIdio's first-use note about what goes to their AI provider.
    public var raidioDisclosureAccepted: Bool {
        get { defaults.bool(forKey: Key.raidioDisclosureAccepted) }
        set { defaults.set(newValue, forKey: Key.raidioDisclosureAccepted) }
    }

    /// The "Modern look": a glass toolbar in place of the classic 2014 one. Off by default.
    public var modernChrome: Bool {
        get { defaults.bool(forKey: Key.modernChrome) }
        set { defaults.set(newValue, forKey: Key.modernChrome) }
    }
}
