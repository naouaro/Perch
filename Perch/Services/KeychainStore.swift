import Foundation
import Security

/// Minimal Keychain wrapper for the two kinds of secret this app holds: Slack
/// workspace tokens and the Anthropic API key. Nothing secret is ever written
/// to the SwiftData store or to `UserDefaults`.
enum KeychainStore {
    /// Keychain account key for the Anthropic API key.
    static let anthropicKeyAccount = "anthropic.api-key"

    private static var service: String {
        (Bundle.main.bundleIdentifier ?? "Perch") + ".secrets"
    }

    /// Secrets already fetched this launch.
    ///
    /// Under an ad-hoc signature every rebuild is a new code identity, so the
    /// Keychain ACL no longer matches and macOS re-prompts on *each* read.
    /// Caching turns "a prompt per secret per refresh" into "a prompt per
    /// secret per launch". Signing with a stable identity removes it entirely.
    /// Tradeoff, considered: cached secrets live in process memory until quit —
    /// accepted, since any code in-process could read the Keychain anyway.
    private static var cache: [String: String] = [:]
    private static let cacheLock = NSLock()

    private static func cached(_ account: String) -> String? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return cache[account]
    }

    private static func remember(_ value: String?, for account: String) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        cache[account] = value
    }

    enum KeychainError: LocalizedError {
        case unexpectedStatus(OSStatus)

        var errorDescription: String? {
            switch self {
            case .unexpectedStatus(let status):
                let message = SecCopyErrorMessageString(status, nil) as String?
                return "Keychain error \(status)" + (message.map { ": \($0)" } ?? "")
            }
        }
    }

    /// Insert or replace the secret stored under `account`.
    static func save(_ value: String, account: String) throws {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let update: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)

        if updateStatus == errSecSuccess {
            remember(value, for: account)
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(updateStatus)
        }

        var insert = query
        insert[kSecValueData as String] = data
        // Nothing here is needed before the user unlocks, and nothing should
        // migrate to another device via backup.
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(insert as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.unexpectedStatus(addStatus)
        }
        remember(value, for: account)
    }

    static func read(account: String) -> String? {
        if let hit = cached(account) { return hit }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty
        else { return nil }
        remember(value, for: account)
        return value
    }

    @discardableResult
    static func delete(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        remember(nil, for: account)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    static func has(account: String) -> Bool { read(account: account) != nil }
}
