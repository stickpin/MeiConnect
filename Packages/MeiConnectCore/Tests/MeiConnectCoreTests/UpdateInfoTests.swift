import CryptoKit
import XCTest
@testable import MeiConnectCore

final class UpdateInfoTests: XCTestCase {
    private let key = Curve25519.Signing.PrivateKey()
    private var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }

    private func signed(_ change: (inout UpdateInfo) -> Void = { _ in }) throws -> UpdateInfo {
        var info = UpdateInfo(version: "1.1", file: "MeiConnect-1.1.zip", size: 3, sha256: "ab", minimumSystem: "14.0", notes: "One\nTwo")
        change(&info)
        info.signature = try key.signature(for: info.signedText).base64EncodedString()
        return info
    }

    func testReadsSignedInformation() throws {
        let info = try signed()
        XCTAssertEqual(try UpdateInfo.read(JSONEncoder().encode(info), publicKey: publicKey), info)
    }

    func testRefusesAnyChange() throws {
        let changes: [(inout UpdateInfo) -> Void] = [
            { $0.version = "9" }, { $0.file = "x.zip" }, { $0.size = 4 }, { $0.sha256 = "cd" },
            { $0.minimumSystem = "1" }, { $0.notes += "." }, { $0.signature = "" }
        ]
        for change in changes {
            var info = try signed()
            change(&info)
            XCTAssertThrowsError(try UpdateInfo.read(JSONEncoder().encode(info), publicKey: publicKey)) {
                XCTAssertEqual($0 as? UpdateError, .badSignature)
            }
        }
        let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        XCTAssertThrowsError(try UpdateInfo.read(JSONEncoder().encode(signed()), publicKey: other))
        XCTAssertThrowsError(try UpdateInfo.read(Data("<html>".utf8), publicKey: publicKey)) { XCTAssertEqual($0 as? UpdateError, .unreadable) }
    }

    func testRefusesPathsEvenWhenSigned() throws {
        for file in ["../x.zip", "a/b.zip", ".x", ""] {
            XCTAssertThrowsError(try UpdateInfo.read(JSONEncoder().encode(signed { $0.file = file }), publicKey: publicKey), file)
        }
    }

    func testChecksTheDownload() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("abc".utf8).write(to: url)
        let hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        XCTAssertNoThrow(try signed { $0.sha256 = hash }.check(url))
        XCTAssertThrowsError(try signed { $0.sha256 = hash; $0.size = 4 }.check(url))
        XCTAssertThrowsError(try signed().check(url))
    }

    func testVersions() {
        XCTAssertTrue(UpdateInfo.isVersion("1.10", newerThan: "1.9"))
        XCTAssertTrue(UpdateInfo.isVersion("1.0.1", newerThan: "1.0"))
        XCTAssertTrue(UpdateInfo.isVersion("2", newerThan: "1.9.9"))
        XCTAssertFalse(UpdateInfo.isVersion("1.0.0", newerThan: "1.0"))
        XCTAssertFalse(UpdateInfo.isVersion("0.9", newerThan: "1.0"))
    }
}
