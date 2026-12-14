import CryptoKit
import Foundation
import LocalAuthentication
import MeiConnectCore

/// Keeps document keys so that a fingerprint can unlock them.
///
/// Each key is encrypted for its own Secure Enclave key, which only works after Touch ID and
/// never leaves this Mac. The files here are useless without that fingerprint. Adding or
/// removing a fingerprint in System Settings makes them invalid, and the password is needed again.
enum TouchID {
    private struct Stored: Codable {
        /// The Secure Enclave's own encrypted form of its key.
        var enclaveKey: Data
        var publicKey: Data
        var sealedKey: Data
    }

    static var isAvailable: Bool {
        SecureEnclave.isAvailable
            && LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    static func hasKey(for derivation: KeyDerivation) -> Bool {
        FileManager.default.fileExists(atPath: file(for: derivation).path)
    }

    static func save(_ key: DocumentKey) throws {
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           [.privateKeyUsage, .biometryCurrentSet], &error) else {
            throw error!.takeRetainedValue()
        }
        try save(key, access: access)
    }

    static func save(_ key: DocumentKey, access: SecAccessControl) throws {
        let enclaveKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        let oneTimeKey = P256.KeyAgreement.PrivateKey()
        let wrapping = wrappingKey(try oneTimeKey.sharedSecretFromKeyAgreement(with: enclaveKey.publicKey), key.derivation)
        let sealed = try ChaChaPoly.seal(key.rawBytes, using: wrapping)
        let stored = Stored(enclaveKey: enclaveKey.dataRepresentation, publicKey: oneTimeKey.publicKey.rawRepresentation,
                            sealedKey: sealed.combined)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let url = file(for: key.derivation)
        try JSONEncoder().encode(stored).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Asks for the fingerprint and returns the key. Blocks meanwhile, so call it off the main thread.
    static func read(_ derivation: KeyDerivation, context: LAContext) throws -> DocumentKey {
        let stored = try JSONDecoder().decode(Stored.self, from: Data(contentsOf: file(for: derivation)))
        let enclaveKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: stored.enclaveKey,
                                                                        authenticationContext: context)
        let publicKey = try P256.KeyAgreement.PublicKey(rawRepresentation: stored.publicKey)
        let wrapping = wrappingKey(try enclaveKey.sharedSecretFromKeyAgreement(with: publicKey), derivation)
        let bytes = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: stored.sealedKey), using: wrapping)
        return DocumentKey(bytes: bytes, derivation: derivation)
    }

    static func delete(_ derivation: KeyDerivation) {
        try? FileManager.default.removeItem(at: file(for: derivation))
    }

    /// True when the user closed the question, rather than something being wrong.
    static func wasCancelled(_ error: Error) -> Bool {
        let codes: [LAError.Code] = [.userCancel, .systemCancel, .appCancel, .userFallback]
        var current: NSError? = error as NSError
        while let error = current {
            if error.domain == LAError.errorDomain, codes.contains(where: { $0.rawValue == error.code }) { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    private static func wrappingKey(_ secret: SharedSecret, _ derivation: KeyDerivation) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: derivation.salt,
                                       sharedInfo: Data("MeiConnect document key".utf8), outputByteCount: 32)
    }

    private static var directory: URL { AppModel.supportDirectory.appendingPathComponent("TouchID", isDirectory: true) }

    private static func file(for derivation: KeyDerivation) -> URL {
        directory.appendingPathComponent("\(derivation.id).json")
    }
}
