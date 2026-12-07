import Foundation
import Security

/// Minimal keychain wrapper for storing the Immich API key.
enum KeychainStore {
    private static let service = "com.local.ImmichCull"

    /// Unit tests run in an `xctest` process with XCTest loaded, and get an
    /// in-memory store instead of the login keychain. Reading the real one
    /// there showed a keychain-access prompt for every rebuilt test bundle,
    /// which hung the run, and tests have no business with the user's API key.
    /// (UI tests drive the app as a separate process, so they're unaffected.)
    private static let isUnitTest = NSClassFromString("XCTestCase") != nil
    private static let testLock = NSLock()
    nonisolated(unsafe) private static var testStore: [String: String] = [:]

    static func string(for key: String) -> String? {
        if isUnitTest {
            return testLock.withLock { testStore[key] }
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String, for key: String) {
        if isUnitTest {
            testLock.withLock { testStore[key] = value.isEmpty ? nil : value }
            return
        }
        guard !value.isEmpty, let data = value.data(using: .utf8) else {
            delete(key)
            return
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            SecItemAdd(attributes as CFDictionary, nil)
        }
    }

    static func delete(_ key: String) {
        if isUnitTest {
            testLock.withLock { testStore[key] = nil }
            return
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}
