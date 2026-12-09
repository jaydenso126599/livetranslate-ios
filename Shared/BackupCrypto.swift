import Foundation
import CryptoKit
import CommonCrypto

/// Passphrase encryption compatible with the Android app's BackupCrypto:
/// envelope JSON {"v":1,"kdf":"PBKDF2WithHmacSHA256","iterations":120000,
/// "salt":b64(16),"iv":b64(12),"ciphertext":b64(AES-256-GCM ct+tag16)}.
/// Plaintext payload JSON: {"assemblyai_key":...,"deepl_key":...,
/// "capture_mode":...}. Only ciphertext ever leaves the device.
enum BackupCrypto {
    static let iterations = 120_000

    struct Payload: Codable {
        var assemblyai_key: String
        var deepl_key: String
        var capture_mode: String?
    }

    private struct Envelope: Codable {
        var v: Int
        var kdf: String
        var iterations: Int
        var salt: String
        var iv: String
        var ciphertext: String
    }

    enum CryptoError: LocalizedError {
        case badFormat
        case wrongPassphrase
        var errorDescription: String? {
            switch self {
            case .badFormat: return "備份格式唔啱"
            case .wrongPassphrase: return "解密失敗，備份密碼可能唔啱"
            }
        }
    }

    private static func deriveKey(passphrase: String, salt: Data, iterations: Int) -> SymmetricKey {
        var derived = [UInt8](repeating: 0, count: 32)
        let passBytes = Array(passphrase.utf8)
        salt.withUnsafeBytes { saltPtr in
            _ = CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                passphrase, passBytes.count,
                saltPtr.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                UInt32(iterations),
                &derived, derived.count)
        }
        return SymmetricKey(data: Data(derived))
    }

    static func encrypt(payload: Payload, passphrase: String) throws -> String {
        let salt = randomData(16)
        let key = deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
        let plaintext = try JSONEncoder().encode(payload)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        // Android format: iv separate, ciphertext = ct + 16-byte tag.
        var ctAndTag = sealed.ciphertext
        ctAndTag.append(sealed.tag)
        let envelope = Envelope(
            v: 1, kdf: "PBKDF2WithHmacSHA256", iterations: iterations,
            salt: salt.base64EncodedString(),
            iv: Data(sealed.nonce).base64EncodedString(),
            ciphertext: ctAndTag.base64EncodedString())
        let data = try JSONEncoder().encode(envelope)
        return String(decoding: data, as: UTF8.self)
    }

    static func decrypt(envelopeJson: String, passphrase: String) throws -> Payload {
        guard let data = envelopeJson.data(using: .utf8),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              let salt = Data(base64Encoded: envelope.salt),
              let iv = Data(base64Encoded: envelope.iv),
              let ctAndTag = Data(base64Encoded: envelope.ciphertext),
              ctAndTag.count > 16 else {
            throw CryptoError.badFormat
        }
        let key = deriveKey(passphrase: passphrase, salt: salt,
                            iterations: envelope.iterations)
        let ciphertext = ctAndTag.dropLast(16)
        let tag = ctAndTag.suffix(16)
        do {
            let nonce = try AES.GCM.Nonce(data: iv)
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            let plaintext = try AES.GCM.open(box, using: key)
            return try JSONDecoder().decode(Payload.self, from: plaintext)
        } catch {
            throw CryptoError.wrongPassphrase
        }
    }

    private static func randomData(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }
}
