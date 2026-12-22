import Foundation
import Security

/// Where the Google session is kept: on this phone only, encrypted by the system.
enum Keychain {
    private static let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "aeri", kSecAttrAccount: "google session"]

    static var session: String? {
        get {
            var q = query
            q[kSecReturnData] = true
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        set {
            guard let newValue else {
                SecItemDelete(query as CFDictionary)
                return
            }
            // Readable while locked: music plays, and Google replaces cookies, then too.
            let values: [CFString: Any] = [kSecValueData: Data(newValue.utf8), kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
            if SecItemUpdate(query as CFDictionary, values as CFDictionary) == errSecItemNotFound {
                SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil)
            }
        }
    }
}
