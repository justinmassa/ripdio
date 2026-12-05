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
public struct KeychainStore: Sendable {
    public let service: String

    public init(service: String) {
        self.service = service
    }

    private func baseQuery(_ key: SecretKey) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key.rawValue]
    }

    public func set(_ value: String, for key: SecretKey) throws {
        let data = Data(value.utf8)
        let status = SecItemUpdate(baseQuery(key) as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainError(status: status) }
        var add = baseQuery(key)
        add[kSecValueData as String] = data
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus) }
    }

    public func get(_ key: SecretKey) -> String? {
        var q = baseQuery(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func remove(_ key: SecretKey) {
        SecItemDelete(baseQuery(key) as CFDictionary)
    }
}
