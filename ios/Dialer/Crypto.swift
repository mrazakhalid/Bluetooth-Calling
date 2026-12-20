import Foundation
import CryptoKit
import Security

/// Same primitives as the Android app's Crypto.kt (see docs/PROTOCOL.md).
enum DCrypto {
    static func random(_ n: Int) -> Data {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return Data(b)
    }

    static func hmac(_ key: Data, _ parts: Data...) -> Data {
        var h = HMAC<SHA256>(key: SymmetricKey(data: key))
        for p in parts { h.update(data: p) }
        return Data(h.finalize())
    }

    static func sha256(_ parts: Data...) -> Data {
        var h = SHA256()
        for p in parts { h.update(data: p) }
        return Data(h.finalize())
    }

    /// Constant-time compare.
    static func same(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var d: UInt8 = 0
        for (x, y) in zip(a, b) { d |= x ^ y }
        return d == 0
    }

    static func pairingKey(secret: Data, hostPub: Data, ctrlPub: Data) -> Data {
        sha256(Data("BTCR-key-v1".utf8), secret, hostPub, ctrlPub)
    }

    /// 6-digit code shown on both phones, formatted "123 456".
    static func pairingCode(secret: Data, hostPub: Data, ctrlPub: Data) -> String {
        let h = [UInt8](sha256(Data("BTCR-code-v1".utf8), secret, hostPub, ctrlPub))
        let raw = (UInt32(h[0]) << 24) | (UInt32(h[1]) << 16) | (UInt32(h[2]) << 8) | UInt32(h[3])
        let v = Int(raw & 0x7fff_ffff) % 1_000_000
        return String(format: "%03d %03d", v / 1000, v % 1000)
    }
}

extension Data {
    var b64: String { base64EncodedString() }
}

func unb64(_ v: Any?) throws -> Data {
    guard let s = v as? String, let d = Data(base64Encoded: s) else { throw LinkError("Bad data from the SIM phone") }
    return d
}

struct LinkError: Error {
    let message: String
    /// true: try again automatically (connection problems); false: wait for the user (pairing problems).
    let retry: Bool
    init(_ message: String, retry: Bool = false) {
        self.message = message
        self.retry = retry
    }
}

/// The long-term pairing key, kept in the Keychain on this iPhone only.
enum KeyStore {
    private static let service = "com.btcallrelay.dialer"
    private static let account = "pairing-key"

    private static var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func load() -> Data? {
        var q = base
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    static func save(_ key: Data) {
        delete()
        var q = base
        q[kSecValueData as String] = key
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }

    static func delete() {
        SecItemDelete(base as CFDictionary)
    }
}
