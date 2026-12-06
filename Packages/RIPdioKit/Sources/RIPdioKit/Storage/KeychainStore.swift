import Foundation
import Security

public enum SecretKey: String, Sendable, CaseIterable {
    case spotifyClientID, spotifyRefreshToken, listenBrainzToken
    case aiKeyAnthropic, aiKeyOpenAI, aiKeyGemini, aiKeyCompatible
}

public struct KeychainError: Error, Equatable, Sendable {
    public let status: OSStatus
}

/// Generic-password Keychain wrapper. Secrets live only here, never in UserDefaults or files.
///
/// All secrets share ONE Keychain item (a small JSON dictionary), read once per launch and then
/// served from memory. macOS asks the person to approve each item an app reads, and asks again
/// whenever the app's signature changes (every unsigned rebuild); separate items read on every
/// call turned that into a stream of password prompts. One item read once means at most one.
public struct KeychainStore: Sendable {
    public let service: String
    /// "secrets" (ad-hoc builds) and "secrets-v2" (self-signed builds) belong to development
    /// signatures no later build can match, so reading them prompts for the Mac's password every
    /// time. "secrets-v3" is created by builds signed with a developer team; macOS trusts every
    /// later build from the same team, so it never prompts. The old items are never read.
    static let account = "secrets-v3"

    public init(service: String) {
        self.service = service
    }

    public func get(_ key: SecretKey) -> String? {
        Self.cache.withLock { cache in load(&cache)[key.rawValue] }
    }

    public func set(_ value: String, for key: SecretKey) throws {
        try Self.cache.withLock { cache in
            var secrets = load(&cache)
            secrets[key.rawValue] = value
            try write(secrets)
            cache[service] = secrets
        }
    }

    public func remove(_ key: SecretKey) {
        Self.cache.withLock { cache in
            var secrets = load(&cache)
            guard secrets.removeValue(forKey: key.rawValue) != nil else { return }
            if (try? write(secrets)) != nil { cache[service] = secrets }
        }
    }

    /// Removes an entry by its raw name, for secrets this build no longer has a `SecretKey` for.
    /// There is still just the one Keychain item: this drops the name from it and rewrites it.
    public func removeRaw(_ rawKey: String) {
        Self.cache.withLock { cache in
            var secrets = load(&cache)
            guard secrets.removeValue(forKey: rawKey) != nil else { return }
            if (try? write(secrets)) != nil { cache[service] = secrets }
        }
    }

    /// Reads an entry by raw name (tests use it to check a legacy entry is gone).
    func getRaw(_ rawKey: String) -> String? {
        Self.cache.withLock { cache in load(&cache)[rawKey] }
    }

    /// Writes an entry by raw name (tests use it to plant a legacy entry).
    func setRaw(_ value: String, for rawKey: String) throws {
        try Self.cache.withLock { cache in
            var secrets = load(&cache)
            secrets[rawKey] = value
            try write(secrets)
            cache[service] = secrets
        }
    }

    /// Deletes this service's one Keychain item and forgets the in-memory copy. Tests call it in a
    /// `defer` so a run leaves nothing behind in the login Keychain.
    func deleteItem() {
        Self.cache.withLock { cache in
            _ = SecItemDelete(itemQuery as CFDictionary)
            cache.removeValue(forKey: service)
        }
    }

    // MARK: Storage

    /// Per service, the decoded secrets once read.
    private static let cache = SecretsLock<[String: [String: String]]>([:])

    private func load(_ cache: inout [String: [String: String]]) -> [String: String] {
        if let hit = cache[service] { return hit }
        let secrets = readItem() ?? [:]
        cache[service] = secrets
        return secrets
    }

    private var itemQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: Self.account]
    }

    private func readItem() -> [String: String]? {
        var q = itemQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private func write(_ secrets: [String: String]) throws {
        let data = try JSONEncoder().encode(secrets)
        let status = SecItemUpdate(itemQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainError(status: status) }
        var add = itemQuery
        add[kSecValueData as String] = data
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus) }
    }
}

/// A tiny lock-protected box (Synchronization.Mutex needs macOS 15; we support 14).
final class SecretsLock<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock(); defer { lock.unlock() }
        return try body(&value)
    }
}
