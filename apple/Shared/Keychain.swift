import Foundation
import OSLog
import Security

/// This device's key is a password, so it lives in the Keychain, on this device only.
nonisolated enum Keychain {
    // On the Mac this is the login keychain, which only opens this item for this app.
    // (The iPhone-style keychain there needs a provisioning profile.)
    private static var service: String {
        #if DEBUG
        // -keychain NAME keeps a test away from the real key.
        if let test = UserDefaults.standard.string(forKey: "keychain") { return "com.lucar.localai.test." + test }
        #endif
        #if SANDBOXED
        return "com.lucar.localai.access-key.testflight" // its own, or macOS asks to share the other Mac version's key
        #else
        return "com.lucar.localai.access-key"
        #endif
    }
    private static var query: [CFString: Any] { [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: service,
        kSecAttrAccount: "server",
    ] }

    private static let log = Logger(subsystem: "com.lucar.localai", category: "keychain") // status codes only, never the key

    static func read() -> String {
        var result: CFTypeRef?
        let search = query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            if status != errSecItemNotFound { log.error("Can't read this device's key: \(status)") }
            return ""
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func save(_ key: String) -> Bool {
        SecItemDelete(query as CFDictionary)
        if key.isEmpty { return true }
        let item = query.merging([
            kSecValueData: Data(key.utf8),
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { $1 }
        let status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess { log.error("Can't save this device's key: \(status)") }
        return status == errSecSuccess
    }
}
