import Foundation
import Security

/// Keychain-based secure storage for credentials (replaces EncryptedSharedPreferences)
enum SecureStorage {

    private static let service = "com.kave.stockmanager"
    private static let accountKey = "app_key"
    private static let accountSecret = "app_secret"
    private static let accountName = "user_name"
    private static let accountBaseURL = "api_base_url"

    // MARK: - Save

    static func saveCredentials(key: String, secret: String, name: String) {
        saveString(key, account: accountKey, value: key)
        saveString(key, account: accountSecret, value: secret)
        saveString(key, account: accountName, value: name)
    }

    // MARK: - Read

    static func getAppKey() -> String? {
        return getString(account: accountKey)
    }

    static func getAppSecret() -> String? {
        return getString(account: accountSecret)
    }

    static func getUserName() -> String {
        return getString(account: accountName) ?? ""
    }

    // MARK: - API 地址

    static func getBaseURL() -> String? {
        return getString(account: accountBaseURL)
    }

    static func saveBaseURL(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            deleteString(account: accountBaseURL)
        } else {
            saveString(service, account: accountBaseURL, value: trimmed)
        }
    }

    // MARK: - Clear

    static func clearCredentials() {
        deleteString(account: accountKey)
        deleteString(account: accountSecret)
        deleteString(account: accountName)
    }

    // MARK: - Keychain Operations

    private static func saveString(_ service: String, account: String, value: String) {
        let data = value.data(using: .utf8)!
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        // Delete existing item first
        SecItemDelete(query as CFDictionary)

        let addDict: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data
        ]

        SecItemAdd(addDict as CFDictionary, nil)
    }

    private static func getString(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }

        return String(data: data, encoding: .utf8)
    }

    private static func deleteString(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
