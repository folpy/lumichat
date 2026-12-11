import Foundation
import Security

/// Ukládání API klíčů. Klíče nikdy nepatří do UserDefaults ani do prostého souboru.
public protocol APIKeyStoring: Sendable {
    func apiKey(for provider: ProviderKind) -> String?
    func setApiKey(_ key: String?, for provider: ProviderKind) throws
}

public struct KeychainAPIKeyStore: APIKeyStoring {
    public let service: String
    /// Starý název služby před přejmenováním aplikace – klíč se při prvním čtení přesune do nového umístění.
    public let legacyService: String?
    public init(service: String = "dev.lumichat.app", legacyService: String? = "cz.localaichat.app") {
        self.service = service
        self.legacyService = legacyService
    }

    public func apiKey(for provider: ProviderKind) -> String? {
        if let key = read(service: service, provider: provider) {
            return key
        }
        if let legacyService, let legacyKey = read(service: legacyService, provider: provider) {
            // Tichá migrace: zkopíruj do nového umístění a smaž staré.
            try? write(legacyKey, service: service, provider: provider)
            try? delete(service: legacyService, provider: provider)
            return legacyKey
        }
        return nil
    }

    public func setApiKey(_ key: String?, for provider: ProviderKind) throws {
        if let key, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try write(key, service: service, provider: provider)
            if let legacyService {
                try? delete(service: legacyService, provider: provider)
            }
        } else {
            try delete(service: service, provider: provider)
            if let legacyService {
                try? delete(service: legacyService, provider: provider)
            }
        }
    }

    private func read(service: String, provider: ProviderKind) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let string = String(data: data, encoding: .utf8), !string.isEmpty else { return nil }
        return string
    }

    private func write(_ key: String, service: String, provider: ProviderKind) throws {
        guard let data = key.data(using: .utf8) else { return }
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.keychainAccount,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError(status: addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw KeychainError(status: updateStatus)
        }
    }

    private func delete(service: String, provider: ProviderKind) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.keychainAccount,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }
}

public struct KeychainError: Error, LocalizedError {
    public var status: OSStatus
    public var errorDescription: String? {
        "Chyba Keychain (kód \(status))."
    }
}

/// Jednoduchá in-memory implementace pro testy a náhledy.
public final class InMemoryAPIKeyStore: APIKeyStoring, @unchecked Sendable {
    private var keys: [ProviderKind: String] = [:]
    private let lock = NSLock()
    public init() {}
    public func apiKey(for provider: ProviderKind) -> String? {
        lock.lock(); defer { lock.unlock() }
        return keys[provider]
    }
    public func setApiKey(_ key: String?, for provider: ProviderKind) throws {
        lock.lock(); defer { lock.unlock() }
        keys[provider] = key
    }
}
