import Foundation
import Security

/// This personal key never enters UserDefaults, iCloud Keychain, the history or a bundled file.
enum DeepSeekKeychain {
    private static var item: [String: Any] {
        let service = (Bundle.main.bundleIdentifier ?? "Duologue") + ".deepseek"
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "personal",
            kSecAttrSynchronizable as String: false
        ]
    }

    static func hasKey() -> Bool {
        var query = item
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    // Check only local syntax. An account/credit check would itself be a network request.
    static func normalized(_ input: String) throws -> String {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~+/=")
        guard !key.isEmpty, key.unicodeScalars.allSatisfy(allowed.contains) else {
            throw DeepSeekFailure.invalidKey
        }
        return key
    }

    static func store(_ input: String) throws {
        let key = try normalized(input)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(item as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let value = item.merging(attributes) { _, new in new }
            status = SecItemAdd(value as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw DeepSeekFailure.keychain }
    }

    static func load() throws -> String {
        var query = item
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { throw DeepSeekFailure.missingKey }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else {
            throw DeepSeekFailure.keychain
        }
        return try normalized(key)
    }

    static func remove() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw DeepSeekFailure.keychain
        }
    }
}
