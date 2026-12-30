import CryptoKit
import Foundation
import Security

/// What a notification says is locked at home with a secret only this iPhone has, because it travels through Apple.
/// The app makes the secret and gives it to the PC. The small Notify extension opens it, so both can read this keychain group.
nonisolated enum Sealed {
    struct Words: Decodable, Equatable { let title, body: String }

    private static var query: [CFString: Any] { [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "com.lucar.localai.notifications",
        kSecAttrAccount: "secret",
        kSecAttrAccessGroup: "YOURTEAMID.com.lucar.localai.shared",
    ] }

    static func secret() -> Data? {
        var result: CFTypeRef?
        SecItemCopyMatching(query.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 } as CFDictionary, &result)
        return result as? Data
    }

    static func secretOrNew() -> Data? {
        if let old = secret() { return old }
        let new = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let item = query.merging([kSecValueData: new, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess ? new : nil
    }

    static func forget() { SecItemDelete(query as CFDictionary) }

    static func open(_ text: String, with secret: Data) -> Words? {
        guard let data = Data(base64Encoded: text), let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: secret)) else { return nil }
        return try? JSONDecoder().decode(Words.self, from: plain)
    }
}
