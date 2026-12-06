import Foundation
import Security

public enum SecretKey: String, Sendable, CaseIterable {
    case spotifyClientID, spotifyRefreshToken, lastfmAPIKey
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
    static let account = "secrets"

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

    // MARK: Storage

    /// Per service, the decoded secrets once read.
    private static let cache = SecretsLock<[String: [String: String]]>([:])

    private func load(_ cache: inout [String: [String: String]]) -> [String: String] {
        if let hit = cache[service] { return hit }
        let secrets = readItem() ?? migrateLegacyItems()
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

    /// Builds before December 2026 kept one item per secret. Moves any into the single item once,
    /// then deletes them. With none found this is one cheap query and no prompt.
    private func migrateLegacyItems() -> [String: String] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecReturnAttributes as String: true,
                                kSecMatchLimit as String: kSecMatchLimitAll]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let rows = out as? [[String: Any]] else { return [:] }
        let names = Set(SecretKey.allCases.map(\.rawValue))
        let legacy = rows.compactMap { $0[kSecAttrAccount as String] as? String }.filter(names.contains)
        guard !legacy.isEmpty else { return [:] }
        var secrets: [String: String] = [:]
        for account in legacy {
            q = [kSecClass as String: kSecClassGenericPassword,
                 kSecAttrService as String: service,
                 kSecAttrAccount as String: account,
                 kSecReturnData as String: true,
                 kSecMatchLimit as String: kSecMatchLimitOne]
            var data: CFTypeRef?
            if SecItemCopyMatching(q as CFDictionary, &data) == errSecSuccess,
               let d = data as? Data, let value = String(data: d, encoding: .utf8) {
                secrets[account] = value
            }
        }
        guard (try? write(secrets)) != nil else { return secrets }
        for account in legacy {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: service,
                           kSecAttrAccount as String: account] as CFDictionary)
        }
        return secrets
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
