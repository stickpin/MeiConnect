// Signs an update for MeiConnect. Used by scripts/release.sh.
//
//   swift scripts/sign-update.swift public-key
//       Prints the public key for App/Sources/Services/Updater.swift. Creates the key pair the first time.
//   swift scripts/sign-update.swift sign <version> <zip> <minimum macOS> <notes file> <latest.json>
//       Writes a signed latest.json for the zip file.
//
// The private key stays in the login Keychain as "MeiConnect update signing key" and is never printed.
// Without it, installed copies of MeiConnect accept no more updates: keep a backup.
import CryptoKit
import Foundation
import Security

let service = "MeiConnect update signing key"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("sign-update: \(message)\n".utf8))
    exit(1)
}

func storedKey() -> Curve25519.Signing.PrivateKey? {
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: "ed25519", kSecReturnData as String: true]
    var result: AnyObject?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let text = result as? Data, let raw = Data(base64Encoded: text),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
        fail("the signing key in the Keychain could not be read (\(status))")
    }
    return key
}

func newKey() -> Curve25519.Signing.PrivateKey {
    let key = Curve25519.Signing.PrivateKey()
    let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                               kSecAttrAccount as String: "ed25519", kSecAttrLabel as String: service,
                               kSecValueData as String: Data(key.rawRepresentation.base64EncodedString().utf8)]
    let status = SecItemAdd(item as CFDictionary, nil)
    guard status == errSecSuccess else { fail("the new signing key could not be stored (\(status))") }
    return key
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "public-key":
    print((storedKey() ?? newKey()).publicKey.rawRepresentation.base64EncodedString())
case "sign" where arguments.count == 6:
    guard let key = storedKey() else { fail("there is no signing key in the Keychain") }
    let version = arguments[1], zip = URL(fileURLWithPath: arguments[2]), minimum = arguments[3]
    guard let data = try? Data(contentsOf: zip), let notes = try? String(contentsOfFile: arguments[4], encoding: .utf8) else {
        fail("the zip file or the notes could not be read")
    }
    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    let text = notes.trimmingCharacters(in: .whitespacesAndNewlines)
    // The same text as UpdateInfo.signedText.
    let signed = ["meiconnect-update/1", version, zip.lastPathComponent, String(data.count), hash, minimum, text].joined(separator: "\n")
    guard let signature = try? key.signature(for: Data(signed.utf8)) else { fail("signing failed") }
    let info: [String: Any] = ["version": version, "file": zip.lastPathComponent, "size": data.count, "sha256": hash,
                               "minimumSystem": minimum, "notes": text, "signature": signature.base64EncodedString()]
    do {
        try JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            .write(to: URL(fileURLWithPath: arguments[5]))
    } catch { fail(error.localizedDescription) }
default:
    fail("see the top of scripts/sign-update.swift for how to use this")
}
