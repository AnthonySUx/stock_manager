import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Client-side key derivation for account sign-in (#208, docs/app/accounts.md).
///
/// PBKDF2-HMAC-SHA256(password as typed, UTF-8, no normalization) → 32-byte master key,
/// then HKDF-SHA256 with a zero salt: `stock-manager auth` → auth_key (sent to the server),
/// `stock-manager enc` → encryption key (kept on the device, unused for now).
/// Reference: stock_manager/api/auth_kdf.py.
enum AuthKeys {
    static let saltBytes = 16
    static let keyBytes = 32
    static let defaultIterations = 600_000

    struct Derived: Equatable {
        let authKey: Data
        let encryptionKey: Data
        var authKeyText: String { Base64URL.encode(authKey) }
    }

    enum Failure: Error { case badSalt, derivation }

    static func derive(password: String, salt: Data, iterations: Int) throws -> Derived {
        guard salt.count == saltBytes else { throw Failure.badSalt }
        let passwordBytes = Array(password.utf8)
        var master = [UInt8](repeating: 0, count: keyBytes)
        let status = salt.withUnsafeBytes { saltPtr in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                passwordBytes.map { CChar(bitPattern: $0) }, passwordBytes.count,
                saltPtr.bindMemory(to: UInt8.self).baseAddress, salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                &master, keyBytes)
        }
        guard status == kCCSuccess else { throw Failure.derivation }
        let input = SymmetricKey(data: master)
        func expand(_ info: String) -> Data {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: input, info: Data(info.utf8), outputByteCount: keyBytes)
                .withUnsafeBytes { Data($0) }
        }
        return Derived(authKey: expand("stock-manager auth"), encryptionKey: expand("stock-manager enc"))
    }

    /// Derivation takes a noticeable moment at 600,000 iterations: keep it off the main thread.
    static func deriveInBackground(password: String, salt: Data, iterations: Int) async throws -> Derived {
        try await Task.detached(priority: .userInitiated) {
            try derive(password: password, salt: salt, iterations: iterations)
        }.value
    }

    static func randomSalt() -> Data {
        var bytes = [UInt8](repeating: 0, count: saltBytes)
        if SecRandomCopyBytes(kSecRandomDefault, saltBytes, &bytes) != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            bytes = (0..<saltBytes).map { _ in UInt8.random(in: .min ... .max, using: &rng) }
        }
        return Data(bytes)
    }
}

/// Unpadded base64url, as the server expects for salts, keys and session tokens.
enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: String) -> Data? {
        guard text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        s += String(repeating: "=", count: (4 - s.count % 4) % 4)
        return Data(base64Encoded: s)
    }
}
