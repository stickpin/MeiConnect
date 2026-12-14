import XCTest
@testable import MeiConnectCore

final class DocumentTests: XCTestCase {
    func makeDocument() -> (MeiDocument, folderID: String, childID: String) {
        let child = Item(type: .ssh, name: "web", host: "web.local", settings: Settings(user: "deploy"))
        let folder = Item(type: .folder, name: "AWS", settings: Settings(
            aws: AWSSettings(profile: "prod", region: "eu-west-1"), user: "ec2-user", port: 2222), children: [child])
        let doc = MeiDocument(name: "Test", settings: Settings(aws: AWSSettings(region: "us-east-1")), items: [folder])
        return (doc, folder.id, child.id)
    }

    func testEffectiveSettingsInheritFromFoldersAndDocument() {
        let (doc, _, childID) = makeDocument()
        let s = doc.effectiveSettings(for: childID)
        XCTAssertEqual(s.user, "deploy")            // own value wins
        XCTAssertEqual(s.port, 2222)                // from folder
        XCTAssertEqual(s.aws?.profile, "prod")      // from folder
        XCTAssertEqual(s.aws?.region, "eu-west-1")  // folder overrides document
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

        XCTAssertTrue(doc.move(id: new.id, to: .bottom))
        XCTAssertEqual(doc.path(to: new.id)?.count, 1)

        XCTAssertFalse(doc.move(id: folderID, to: .into(folderID)), "a folder cannot move into itself")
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

    /// Early files named the terminal app to use.
    func testOldTerminalSettingIsIgnored() throws {
        let doc = try MeiDocument.decode(Data(#"{"format":"meiconnect/1","name":"T","settings":{"terminal":"iterm2","user":"me"},"items":[{"id":"1","type":"ssh","name":"a","settings":{"terminal":"builtin"}}]}"#.utf8))
        XCTAssertEqual(doc.effectiveSettings(for: "1").user, "me")
        XCTAssertFalse(String(decoding: try doc.encoded(), as: UTF8.self).contains("terminal"))
    }

    /// Loading and saving alone must never look like a change, also for early files.
    func testLoadingAndSavingChangesNothing() throws {
        let json = #"""
        {"format":"meiconnect/1","id":"d","name":"T","settings":{"aws":{},"terminal":"iterm2"},"items":[
          {"id":"f","type":"folder","name":"F","children":[
            {"id":"t","type":"tunnel","name":"T","tunnel":{"mode":"ssm-port","localPort":1,"remoteHost":"h","remotePort":2}},
            {"id":"r","type":"rdp","name":"R","host":"h","rdp":{"clipboard":false,"folders":["/a"]}}]},
          {"id":"e","type":"folder","name":"E"}],
         "credentials":[{"id":"c","name":"C","kind":"ssh-key","secretRef":"s","keyPath":"k"}]}
        """#
        let loaded = try MeiDocument.decode(Data(json.utf8))
        let again = try MeiDocument.decode(loaded.encoded())
        XCTAssertEqual(again, loaded)
        XCTAssertEqual(try again.encoded(), try loaded.encoded())
    }

    func testMovingAnItemToWhereItIsKeepsItsPlace() {
        let a = Item(id: "a", type: .ssh, name: "a"), b = Item(id: "b", type: .ssh, name: "b")
        let before = MeiDocument(name: "T", items: [Item(id: "f", type: .folder, name: "F", children: [a, b]), Item(id: "x", type: .ssh, name: "x"), Item(id: "y", type: .ssh, name: "y")])
        var doc = before
        XCTAssertFalse(doc.move(id: "a", to: .into("f")))
        XCTAssertFalse(doc.move(id: "x", to: .after("x")))
        XCTAssertEqual(doc, before)
        XCTAssertTrue(doc.move(id: "a", to: .bottom))
        XCTAssertEqual(doc.items.map(\.id), ["f", "x", "y", "a"])
    }

    func testEmptyAWSFieldsLeaveNoTrace() {
        var settings = Settings()
        settings.awsProfile = nil
        XCTAssertNil(settings.aws)
        settings.awsRegion = "eu-west-1"
        XCTAssertEqual(settings.aws, AWSSettings(region: "eu-west-1"))
        settings.awsRegion = nil
        XCTAssertTrue(settings.isEmpty)
    }
}
