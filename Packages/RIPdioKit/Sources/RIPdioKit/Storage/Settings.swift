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
        static let resumeURI = "resumeTrackURI"
        static let resumeMs = "resumePositionMs"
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
        set {
            // The old shared model belongs to the provider chosen before this change.
            migrateSharedAIModel()
            defaults.set(newValue.rawValue, forKey: Key.aiProvider)
        }
    }

    /// The model typed for the chosen provider (empty: the provider's default). Each provider keeps
    /// its own, so switching providers never sends one provider's model name to another.
    public var aiModel: String {
        get { aiModel(for: aiProvider) }
        set { setAIModel(newValue, for: aiProvider) }
    }

    public func aiModel(for kind: AIProviderKind) -> String {
        migrateSharedAIModel()
        return defaults.string(forKey: Key.aiModel + "." + kind.rawValue) ?? ""
    }

    public mutating func setAIModel(_ model: String, for kind: AIProviderKind) {
        migrateSharedAIModel()
        defaults.set(model, forKey: Key.aiModel + "." + kind.rawValue)
    }

    /// Before 2026-12-08 one model value served every provider: it moves to the provider chosen
    /// then (the one it was used with), once.
    private func migrateSharedAIModel() {
        guard let legacy = defaults.string(forKey: Key.aiModel) else { return }
        defaults.removeObject(forKey: Key.aiModel)
        let key = Key.aiModel + "." + aiProvider.rawValue
        if !legacy.isEmpty, defaults.string(forKey: key) == nil { defaults.set(legacy, forKey: key) }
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

    /// The queue's song and where it was when RIPdio last quit, so Play after a relaunch carries on
    /// from there (F05). Nil when RIPdio's own song wasn't the one in Spotify at quit.
    public var resumePoint: (uri: String, ms: Int)? {
        get {
            guard let uri = defaults.string(forKey: Key.resumeURI) else { return nil }
            return (uri, defaults.integer(forKey: Key.resumeMs))
        }
        set {
            defaults.set(newValue?.uri, forKey: Key.resumeURI)
            if let ms = newValue?.ms { defaults.set(ms, forKey: Key.resumeMs) } else { defaults.removeObject(forKey: Key.resumeMs) }
        }
    }
}
