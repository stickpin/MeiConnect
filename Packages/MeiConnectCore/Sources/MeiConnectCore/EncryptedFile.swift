import CommonCrypto
import CryptoKit
import Foundation

/// The key of an encrypted document, with what is needed to derive it from the password again.
public struct DocumentKey: Hashable, Sendable {
    /// Each guess of the password costs this many rounds (OWASP's advice for PBKDF2-SHA256).
    public static let defaultIterations = 600_000

    public let derivation: KeyDerivation
    let bytes: Data

    /// Derives the key for a new password. Takes a moment, so call it off the main thread.
    public init(newPassword: String, iterations: Int = DocumentKey.defaultIterations) throws {
        let salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try self.init(password: newPassword, derivation: KeyDerivation(salt: salt, iterations: iterations))
    }

    /// Derives the key of an existing file. It may be wrong: only opening the file tells.
    public init(password: String, derivation: KeyDerivation) throws {
        // The same password must work however the keyboard composes "ü".
        let password = Array(password.precomposedStringWithCanonicalMapping.utf8)
        var key = Data(count: kCCKeySizeAES256)
        let status = key.withUnsafeMutableBytes { out in
            password.withUnsafeBytes { pass in
                derivation.salt.withUnsafeBytes { salt in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2), pass.baseAddress?.assumingMemoryBound(to: CChar.self), pass.count,
                        salt.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(derivation.iterations),
                        out.baseAddress?.assumingMemoryBound(to: UInt8.self), out.count)
                }
            }
        }
        guard status == kCCSuccess else { throw EncryptedFileError.damaged }
        self.init(bytes: key, derivation: derivation)
    }

    /// A key that was kept somewhere safe, such as behind Touch ID.
    public init(bytes: Data, derivation: KeyDerivation) {
        self.bytes = bytes
        self.derivation = derivation
    }

    public var rawBytes: Data { bytes }
}

/// How a file's key comes from its password. Stored readable in the file.
public struct KeyDerivation: Hashable, Sendable {
    public let salt: Data
    public let iterations: Int

    public init(salt: Data, iterations: Int) {
        self.salt = salt
        self.iterations = iterations
    }

    /// Names this key without revealing it. It changes with every new password.
    public var id: String {
        SHA256.hash(data: salt).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

public enum EncryptedFileError: Error, Equatable, LocalizedError {
    case wrongPassword
    case damaged
    case newerVersion

    public var errorDescription: String? {
        switch self {
        case .wrongPassword: return "The password is not correct."
        case .damaged: return "The encrypted file is damaged."
        case .newerVersion: return "The file was encrypted by a newer version of MeiConnect."
        }
    }
}

/// An encrypted `.meiconnect` file: JSON with a readable header and the document inside,
/// encrypted with AES-256-GCM. The header is authenticated together with the content.
public enum EncryptedFile {
    public static let formatID = "meiconnect-encrypted/1"
    /// The same, for content that MeiConnect before 1.1 would lose when it saves: passwords and AWS keys.
    public static let secretsFormatID = "meiconnect-encrypted/2"
    private static let formatPrefix = "meiconnect-encrypted/"
    private static let kdfName = "PBKDF2-HMAC-SHA256"
    private static let cipherName = "AES-256-GCM"
    /// Outside this range the file is not ours; a huge number would only freeze the app.
    private static let allowedIterations = 1_000...10_000_000

    private struct Envelope: Codable {
        struct KDF: Codable { var name: String; var iterations: Int; var salt: Data }
        var format: String
        var kdf: KDF
        var cipher: String
        var data: Data
    }

    private struct Probe: Decodable { var format: String }

    public static func isEncrypted(_ data: Data) -> Bool {
        (try? JSONDecoder().decode(Probe.self, from: data))?.format.hasPrefix(formatPrefix) ?? false
    }

    public static func derivation(of data: Data) throws -> KeyDerivation {
        let envelope = try envelope(data)
        return KeyDerivation(salt: envelope.kdf.salt, iterations: envelope.kdf.iterations)
    }

    public static func seal(_ document: MeiDocument, with key: DocumentKey) throws -> Data {
        let needsNew = !document.secrets.isEmpty || document.keepsSecrets || !document.awsKeys.isEmpty
        return try seal(document.encoded(withSecrets: true), with: key, format: needsNew ? secretsFormatID : formatID)
    }

    public static func seal(_ content: Data, with key: DocumentKey, format: String = formatID) throws -> Data {
        let box = try AES.GCM.seal(content, using: SymmetricKey(data: key.bytes), authenticating: header(key.derivation, format))
        guard let combined = box.combined else { throw EncryptedFileError.damaged }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Envelope(
            format: format,
            kdf: .init(name: kdfName, iterations: key.derivation.iterations, salt: key.derivation.salt),
            cipher: cipherName, data: combined))
    }

    public static func open(_ data: Data, with key: DocumentKey) throws -> Data {
        let envelope = try envelope(data)
        let derivation = KeyDerivation(salt: envelope.kdf.salt, iterations: envelope.kdf.iterations)
        guard let box = try? AES.GCM.SealedBox(combined: envelope.data) else { throw EncryptedFileError.damaged }
        do {
            return try AES.GCM.open(box, using: SymmetricKey(data: key.bytes), authenticating: header(derivation, envelope.format))
        } catch {
            // GCM cannot tell a wrong key from changed content.
            throw EncryptedFileError.wrongPassword
        }
    }

    private static func envelope(_ data: Data) throws -> Envelope {
        guard let probe = try? JSONDecoder().decode(Probe.self, from: data), probe.format.hasPrefix(formatPrefix) else {
            throw EncryptedFileError.damaged
        }
        guard [formatID, secretsFormatID].contains(probe.format) else { throw EncryptedFileError.newerVersion }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.kdf.name == kdfName, envelope.cipher == cipherName,
              envelope.kdf.salt.count >= 16, allowedIterations.contains(envelope.kdf.iterations)
        else { throw EncryptedFileError.damaged }
        return envelope
    }

    private static func header(_ derivation: KeyDerivation, _ format: String) -> Data {
        Data("\(format)|\(kdfName)|\(derivation.iterations)|\(derivation.salt.base64EncodedString())|\(cipherName)".utf8)
    }
}
