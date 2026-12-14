import CryptoKit
import Foundation

/// `latest.json` on the update server: the newest version and the file to download for it.
/// The signature covers everything else in it, including the hash of the download.
public struct UpdateInfo: Codable, Hashable, Sendable {
    public static let fileName = "latest.json"

    public var version: String
    /// Name of the zip file, next to `latest.json`.
    public var file: String
    public var size: Int
    /// SHA-256 of the zip file, in hexadecimal.
    public var sha256: String
    public var minimumSystem: String
    public var notes: String
    /// Ed25519 signature of `signedText`, in Base64.
    public var signature: String

    public init(version: String, file: String, size: Int, sha256: String, minimumSystem: String, notes: String, signature: String = "") {
        self.version = version
        self.file = file
        self.size = size
        self.sha256 = sha256
        self.minimumSystem = minimumSystem
        self.notes = notes
        self.signature = signature
    }

    /// What is signed. The notes come last, because only they may hold line breaks.
    public var signedText: Data {
        Data(["meiconnect-update/1", version, file, String(size), sha256, minimumSystem, notes].joined(separator: "\n").utf8)
    }

    /// Reads `latest.json` and refuses anything not signed with the key that belongs to `publicKey` (Base64).
    public static func read(_ data: Data, publicKey: String) throws -> UpdateInfo {
        guard let info = try? JSONDecoder().decode(UpdateInfo.self, from: data) else { throw UpdateError.unreadable }
        guard let keyData = Data(base64Encoded: publicKey), let signature = Data(base64Encoded: info.signature),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              key.isValidSignature(signature, for: info.signedText) else { throw UpdateError.badSignature }
        let fields = [info.version, info.file, info.sha256, info.minimumSystem]
        guard !fields.contains(where: { $0.isEmpty || $0.contains(where: \.isNewline) }),
              !info.file.contains("/"), !info.file.hasPrefix("."), info.size > 0 else { throw UpdateError.unreadable }
        return info
    }

    /// Checks a finished download against the signed size and hash.
    public func check(_ download: URL) throws {
        let data = try Data(contentsOf: download, options: .mappedIfSafe)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard data.count == size, hash == sha256.lowercased() else { throw UpdateError.damagedDownload }
    }

    /// Compares version numbers part by part, so 1.10 is newer than 1.9, and 1.0 equals 1.0.0.
    public static func isVersion(_ a: String, newerThan b: String) -> Bool {
        func parts(_ version: String) -> [Int] { version.split(separator: ".").map { Int($0) ?? 0 } }
        let left = parts(a), right = parts(b)
        for index in 0..<max(left.count, right.count) {
            let l = index < left.count ? left[index] : 0, r = index < right.count ? right[index] : 0
            if l != r { return l > r }
        }
        return false
    }
}

public enum UpdateError: LocalizedError, Equatable {
    case notPublished
    case missingFile(String)
    case server(Int)
    case unreadable
    case badSignature
    case damagedDownload
    case wrongApp
    case notInstallable(String)

    public var errorDescription: String? {
        switch self {
        case .notPublished: return "The update server has no update information."
        case .missingFile(let file): return "\(file) is missing on the update server."
        case .server(let code): return "The update server answered with error \(code)."
        case .unreadable: return "The update information could not be read."
        case .badSignature: return "The update information is not signed by MeiConnect’s developer, so it was not used."
        case .damagedDownload: return "The download is incomplete or was changed, so it was not used."
        case .wrongApp: return "The download does not contain the expected version of MeiConnect, so it was not used."
        case .notInstallable(let reason): return reason
        }
    }
}
