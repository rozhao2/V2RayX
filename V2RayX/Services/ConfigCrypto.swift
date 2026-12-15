import CommonCrypto
import CryptoKit
import Foundation

public enum ConfigCryptoError: LocalizedError {
    case emptyPassword
    case invalidCiphertext
    case decryptionFailed

    public var errorDescription: String? {
        switch self {
        case .emptyPassword: return "Password must not be empty."
        case .invalidCiphertext: return "Encrypted payload format is invalid."
        case .decryptionFailed: return "Incorrect password or corrupted encrypted data."
        }
    }
}

public struct ConfigCrypto: Sendable {
    private static let envelopePrefix = "v2gcm:"
    private static let saltLength = 16
    private static let hkdfInfo = Data("V2RayX.ConfigCrypto.v2".utf8)

    public static func encrypt(_ plaintext: Data, password: String) throws -> String {
        guard !password.isEmpty else {
            throw ConfigCryptoError.emptyPassword
        }

        var saltBytes = [UInt8](repeating: 0, count: saltLength)
        for i in 0..<saltLength {
            saltBytes[i] = UInt8.random(in: 0...255)
        }
        let salt = Data(saltBytes)
        let key = deriveKey(password: password, salt: salt)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw ConfigCryptoError.invalidCiphertext
        }

        var payload = Data()
        payload.append(salt)
        payload.append(combined)
        return envelopePrefix + payload.base64EncodedString()
    }

    public static func decrypt(_ encoded: String, password: String) throws -> Data {
        guard !password.isEmpty else {
            throw ConfigCryptoError.emptyPassword
        }

        if encoded.hasPrefix(envelopePrefix) {
            let b64 = String(encoded.dropFirst(envelopePrefix.count))
            guard let payload = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                  payload.count > saltLength else {
                throw ConfigCryptoError.invalidCiphertext
            }
            let salt = payload.prefix(saltLength)
            let combined = payload.dropFirst(saltLength)
            let key = deriveKey(password: password, salt: salt)
            do {
                let box = try AES.GCM.SealedBox(combined: combined)
                return try AES.GCM.open(box, using: key)
            } catch {
                throw ConfigCryptoError.decryptionFailed
            }
        }

        return try decryptLegacyAES256ECB(base64: encoded, password: password)
    }

    private static func deriveKey(password: String, salt: Data) -> SymmetricKey {
        let inputKey = SymmetricKey(data: Data(password.utf8))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: inputKey,
            salt: salt,
            info: hkdfInfo,
            outputByteCount: 32
        )
    }

    /// Supports decrypting legacy V2RayX 1.x AES-256-ECB payloads for migration.
    public static func decryptLegacyAES256ECB(base64: String, password: String) throws -> Data {
        guard let cipherData = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else {
            throw ConfigCryptoError.invalidCiphertext
        }
        let paddedKey = password.padding(toLength: kCCKeySizeAES256, withPad: "-", startingAt: 0)
        guard let keyData = paddedKey.data(using: .utf8), keyData.count >= kCCKeySizeAES256 else {
            throw ConfigCryptoError.decryptionFailed
        }

        let bufferSize = cipherData.count + kCCBlockSizeAES128
        var outBuffer = [UInt8](repeating: 0, count: bufferSize)
        var numBytesDecrypted = 0

        let status: CCCryptorStatus = keyData.withUnsafeBytes { keyPtr in
            cipherData.withUnsafeBytes { dataPtr in
                CCCrypt(
                    CCOperation(kCCDecrypt),
                    CCAlgorithm(kCCAlgorithmAES),
                    CCOptions(kCCOptionPKCS7Padding | kCCOptionECBMode),
                    keyPtr.baseAddress,
                    kCCKeySizeAES256,
                    nil,
                    dataPtr.baseAddress,
                    cipherData.count,
                    &outBuffer,
                    bufferSize,
                    &numBytesDecrypted
                )
            }
        }

        guard status == kCCSuccess else {
            throw ConfigCryptoError.decryptionFailed
        }
        return Data(outBuffer.prefix(numBytesDecrypted))
    }
}
