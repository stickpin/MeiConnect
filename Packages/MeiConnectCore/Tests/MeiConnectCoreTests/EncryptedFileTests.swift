import XCTest
@testable import MeiConnectCore

final class EncryptedFileTests: XCTestCase {
    private func sealed(_ password: String = "Grüße 1") throws -> (MeiDocument, Data) {
        let doc = MeiDocument(name: "T", items: [Item(type: .ssh, name: "secret-host", host: "10.9.8.7")])
        return (doc, try EncryptedFile.seal(doc.encoded(), with: DocumentKey(newPassword: password, iterations: 1_000)))
    }

    func testRoundTrip() throws {
        let (doc, data) = try sealed()
        XCTAssertTrue(EncryptedFile.isEncrypted(data))
        XCTAssertFalse(EncryptedFile.isEncrypted(try doc.encoded()))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("secret-host") || text.contains("10.9.8.7"))
        // The same password, typed with separate accents.
        let key = try DocumentKey(password: "Grüße 1".decomposedStringWithCanonicalMapping, derivation: EncryptedFile.derivation(of: data))
        XCTAssertEqual(try MeiDocument.decode(EncryptedFile.open(data, with: key)), doc)
    }

    func testWrongPassword() throws {
        let (_, data) = try sealed()
        for wrong in ["", "Grüße 2"] {
            let key = try DocumentKey(password: wrong, derivation: EncryptedFile.derivation(of: data))
            XCTAssertThrowsError(try EncryptedFile.open(data, with: key)) { XCTAssertEqual($0 as? EncryptedFileError, .wrongPassword) }
        }
    }

    func testChangedFiles() throws {
        let (_, data) = try sealed()
        func change(_ edit: (inout [String: Any]) -> Void) throws -> Data {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            edit(&json)
            return try JSONSerialization.data(withJSONObject: json)
        }
        let newer = try change { $0["format"] = "meiconnect-encrypted/9" }
        XCTAssertTrue(EncryptedFile.isEncrypted(newer))
        XCTAssertThrowsError(try EncryptedFile.derivation(of: newer)) { XCTAssertEqual($0 as? EncryptedFileError, .newerVersion) }
        let endless = try change { $0["kdf"] = ["name": "PBKDF2-HMAC-SHA256", "iterations": 4_000_000_000, "salt": Data(count: 32).base64EncodedString()] }
        XCTAssertThrowsError(try EncryptedFile.derivation(of: endless)) { XCTAssertEqual($0 as? EncryptedFileError, .damaged) }
        let cut = try change { $0["data"] = "" }
        let key = try DocumentKey(password: "Grüße 1", derivation: EncryptedFile.derivation(of: data))
        XCTAssertThrowsError(try EncryptedFile.open(cut, with: key))
    }

    /// The published PBKDF2-HMAC-SHA256 test vector.
    func testKnownVector() throws {
        let key = try DocumentKey(password: "password", derivation: KeyDerivation(salt: Data("salt".utf8), iterations: 4096))
        XCTAssertEqual(key.rawBytes.map { String(format: "%02x", $0) }.joined(),
                       "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a")
    }

    func testEveryKeyAndFileDiffers() throws {
        let a = try DocumentKey(newPassword: "x", iterations: 1_000), b = try DocumentKey(newPassword: "x", iterations: 1_000)
        XCTAssertNotEqual(a, b)
        XCTAssertNotEqual(a.derivation.id, b.derivation.id)
        XCTAssertNotEqual(try EncryptedFile.seal(Data("1".utf8), with: a), try EncryptedFile.seal(Data("1".utf8), with: a))
    }
}
