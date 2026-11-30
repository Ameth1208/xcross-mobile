import Foundation
import Security

/// Each item remains in the executing app's default keychain access group.
/// The self-renewal path preserves that signed identity, including XCR/XTL IDs.
enum XCrossSecureStore {
    private static let service = "com.xcross.mobile.signing.v1"

    static func read(_ name: String) throws -> Data? {
        var query = baseQuery(name)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw XCrossSigningError.keychain(status)
        }
        return data
    }

    static func write(_ data: Data, name: String) throws {
        let query = baseQuery(name)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            for (key, value) in attributes { item[key] = value }
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw XCrossSigningError.keychain(addStatus) }
        } else if status != errSecSuccess {
            throw XCrossSigningError.keychain(status)
        }
    }

    static func delete(_ name: String) throws {
        let status = SecItemDelete(baseQuery(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw XCrossSigningError.keychain(status)
        }
    }

    private static func baseQuery(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: name,
         kSecAttrSynchronizable as String: false]
    }
}
