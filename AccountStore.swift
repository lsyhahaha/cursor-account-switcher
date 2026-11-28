import Foundation
import Security

enum AccountStore {
    private static var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.duorou.cursor-account-switcher",
            kSecAttrAccount as String: "browser-accounts-v1",
            kSecAttrSynchronizable as String: false
        ]
    }

    static func load() throws -> [BrowserLogin.Account] {
        var query = item
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let data = result as? Data else { throw KeychainError(status: errSecDecode) }
        return try JSONDecoder().decode([BrowserLogin.Account].self, from: data)
    }

    static func save(_ accounts: [BrowserLogin.Account]) throws {
        // Keeping the list in one item makes an account update atomic.
        let data = try JSONEncoder().encode(accounts)
        let attributes = [kSecValueData as String: data]
        let status = SecItemUpdate(item as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainError(status: status) }

        var newItem = item
        newItem[kSecValueData as String] = data
        let addStatus = SecItemAdd(newItem as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            let updateStatus = SecItemUpdate(item as CFDictionary, attributes as CFDictionary)
            guard updateStatus == errSecSuccess else { throw KeychainError(status: updateStatus) }
        } else if addStatus != errSecSuccess {
            throw KeychainError(status: addStatus)
        }
    }

    private struct KeychainError: LocalizedError {
        let status: OSStatus

        var errorDescription: String? {
            "无法访问账号钥匙串（macOS 错误 \(status)）。"
        }
    }
}
