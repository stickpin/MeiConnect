import XCTest
@testable import MeiConnectCore

final class DocumentTests: XCTestCase {
    func makeDocument() -> (MeiDocument, folderID: String, childID: String) {
        let child = Item(type: .ssh, name: "web", host: "web.local", settings: Settings(user: "deploy"))
        let folder = Item(type: .folder, name: "AWS", settings: Settings(
            aws: AWSSettings(profile: "prod", region: "eu-west-1"), user: "ec2-user", port: 2222), children: [child])
        let doc = MeiDocument(name: "Test", settings: Settings(aws: AWSSettings(region: "us-east-1"), terminal: .iterm2), items: [folder])
        return (doc, folder.id, child.id)
    }

    func testEffectiveSettingsInheritFromFoldersAndDocument() {
        let (doc, _, childID) = makeDocument()
        let s = doc.effectiveSettings(for: childID)
        XCTAssertEqual(s.user, "deploy")            // own value wins
        XCTAssertEqual(s.port, 2222)                // from folder
        XCTAssertEqual(s.aws?.profile, "prod")      // from folder
        XCTAssertEqual(s.aws?.region, "eu-west-1")  // folder overrides document
        XCTAssertEqual(s.terminal, .iterm2)         // from document
    }

    func testInheritedSettingsExcludeOwnValues() {
        let (doc, _, childID) = makeDocument()
        XCTAssertEqual(doc.inheritedSettings(for: childID).user, "ec2-user")
    }

    func testRoundTripKeepsTree() throws {
        let (doc, _, childID) = makeDocument()
        let decoded = try MeiDocument.decode(doc.encoded())
        XCTAssertEqual(decoded, doc)
        XCTAssertEqual(decoded.item(withID: childID)?.name, "web")
    }

    func testRejectsForeignFormat() {
        let json = #"{"format":"royal/1","name":"x","items":[]}"#.data(using: .utf8)!
        XCTAssertThrowsError(try MeiDocument.decode(json))
    }

    func testDecodesMinimalFile() throws {
        let json = #"{"format":"meiconnect/1","name":"x","items":[{"id":"a","type":"folder","name":"F"}]}"#.data(using: .utf8)!
        let doc = try MeiDocument.decode(json)
        XCTAssertEqual(doc.items.first?.children, [])
        XCTAssertEqual(doc.credentials, [])
    }

    func testInsertUpdateMoveRemove() {
        var (doc, folderID, childID) = makeDocument()
        let new = Item(type: .rdp, name: "dc", host: "dc.local")
        XCTAssertTrue(doc.insert(new, into: folderID))
        XCTAssertEqual(doc.path(to: new.id)?.count, 2)

        var renamed = doc.item(withID: childID)!
        renamed.name = "web-renamed"
        XCTAssertTrue(doc.update(renamed))
        XCTAssertEqual(doc.item(withID: childID)?.name, "web-renamed")

        XCTAssertTrue(doc.move(id: new.id, into: nil))
        XCTAssertEqual(doc.path(to: new.id)?.count, 1)

        XCTAssertFalse(doc.move(id: folderID, into: folderID), "a folder cannot move into itself")
        XCTAssertNotNil(doc.item(withID: folderID))

        XCTAssertEqual(doc.remove(id: childID)?.name, "web-renamed")
        XCTAssertNil(doc.item(withID: childID))
    }

    func testUpdatingFolderKeepsChildren() {
        var (doc, folderID, childID) = makeDocument()
        var folder = doc.item(withID: folderID)!
        folder.children = nil
        folder.name = "Renamed"
        doc.update(folder)
        XCTAssertNotNil(doc.item(withID: childID))
    }

    func testOldKeyCredentialMovesSecretToPassphrase() throws {
        let json = #"{"format":"meiconnect/1","name":"x","items":[],"credentials":[{"id":"c","name":"k","kind":"ssh-key","keyPath":"~/.ssh/k","secretRef":"s"}]}"#
        let cred = try MeiDocument.decode(json.data(using: .utf8)!).credentials[0]
        XCTAssertEqual(cred.passphraseRef, "s")
        XCTAssertNil(cred.secretRef)
        let old = #"{"format":"meiconnect/1","name":"x","items":[],"credentials":[{"id":"c","name":"p","kind":"password","secretRef":"s"}]}"#
        XCTAssertEqual(try MeiDocument.decode(old.data(using: .utf8)!).credentials[0].secretRef, "s")
    }

    func testSampleDocumentIsValid() throws {
        let sample = MeiDocument.sample()
        XCTAssertFalse(sample.allConnections.isEmpty)
        XCTAssertEqual(try MeiDocument.decode(sample.encoded()), sample)
    }
}
