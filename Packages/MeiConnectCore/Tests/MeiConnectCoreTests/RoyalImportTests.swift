import XCTest
@testable import MeiConnectCore

final class RoyalImportTests: XCTestCase {
    /// Invented; written the way Royal TSX writes its documents.
    private func object(_ type: String, _ id: String, parent: String, position: Int = 0, _ fields: [String: String]) -> String {
        var all = fields
        all["ID"] = id
        all["ParentID"] = parent
        all["PositionNr"] = String(position)
        return "<\(type)>" + all.map { "<\($0)>\($1)</\($0)>" }.joined() + "</\(type)>"
    }

    private func read(_ objects: String..., exists: @escaping @Sendable (String) -> Bool = { _ in true }) throws -> RoyalImport {
        let root = "<RoyalDocument><ID>d</ID><Name>Work</Name></RoyalDocument>"
        return try RoyalImport(Data("\u{FEFF}<?xml version=\"1.0\" encoding=\"utf-8\"?><RTSZDocument>\(root)\(objects.joined())</RTSZDocument>".utf8), exists: exists)
    }

    private let sshType = ["ConnectionType": "ssh;SSH"]

    func testFoldersKeepTheirNestingAndOrder() throws {
        let royal = try read(
            object("RoyalSSHConnection", "b", parent: "f", position: 2, ["Name": "b", "URI": "10.0.0.2"].merging(sshType) { $1 }),
            object("RoyalSSHConnection", "a", parent: "f", position: 1, ["Name": "a &amp; co", "URI": "10.0.0.1", "Port": "2222", "Description": "Web"].merging(sshType) { $1 }),
            object("RoyalFolder", "f", parent: "g", ["Name": "Inner"]),
            object("RoyalFolder", "g", parent: "d", ["Name": "Outer"]))
        XCTAssertEqual(royal.name, "Work")
        let inner = royal.items.first?.children?.first
        XCTAssertEqual(royal.items.map(\.name), ["Outer"])
        XCTAssertEqual(inner?.children?.map(\.name), ["a & co", "b"])
        XCTAssertEqual(inner?.children?.map(\.settings.port), [2222, nil])
        XCTAssertEqual(inner?.children?.first?.notes, "Web")
        XCTAssertEqual(royal.count(.ssh), 2)
        XCTAssertEqual(royal.count(.folder), 2)
    }

    func testTunnels() throws {
        let royal = try read(object("RoyalSSHConnection", "a", parent: "d", ["Name": "a", "URI": "h", "SSHForwardedPorts": "45001L=10.0.0.5:3389,9000R=localhost:80,1080D,bad"].merging(sshType) { $1 }))
        let forwards = royal.items[0].forwards ?? []
        XCTAssertEqual(forwards.map(\.sourcePort), [45001, 9000, 1080])
        XCTAssertEqual(forwards.map(\.location), [.local, .remote, .dynamic])
        XCTAssertEqual(forwards[0].destination, "10.0.0.5:3389")
        XCTAssertEqual(royal.remarks.count, 1)
        XCTAssertEqual(RoyalImport.forward("4L45001=h:1")?.ipProtocol, .ipv4)
    }

    func testLogins() throws {
        func ssh(_ id: String, _ fields: [String: String]) -> String {
            object("RoyalSSHConnection", id, parent: "d", position: Int(id)!, ["Name": id, "URI": "h", "CredentialFromParent": "False"].merging(sshType) { $1 }.merging(fields) { $1 })
        }
        let royal = try read(
            object("RoyalCredential", "c", parent: "d", ["Name": "Admin", "UserName": "CORP\\jdoe", "Password": "ENCRYPTED"]),
            ssh("1", ["CredentialMode": "3", "CredentialId": "c"]),
            ssh("2", ["CredentialMode": "4", "CredentialName": "Admin"]),
            ssh("3", ["CredentialMode": "2", "CredentialUsername": "ec2-user", "CredentialKeyFile": "/keys/x.pem"]),
            ssh("4", ["CredentialMode": "2", "CredentialUsername": "ec2-user", "CredentialKeyFile": "/keys/x.pem"]),
            ssh("5", ["CredentialMode": "2", "CredentialUsername": "root"]),
            ssh("6", ["CredentialMode": "2", "CredentialUsername": "root", "CredentialPassword": "ENCRYPTED"]),
            ssh("7", ["CredentialMode": "3", "CredentialId": "c", "CredentialFromParent": "True"]),
            ssh("8", ["CredentialMode": "3", "CredentialId": "gone"]))
        let admin = royal.credentials.first { $0.name == "Admin" }
        let names = royal.items.map { item in royal.credentials.first { $0.id == item.settings.credential }?.name }
        XCTAssertEqual(names, ["Admin", "Admin", nil, nil, nil, nil, nil, nil])
        XCTAssertEqual(royal.items.map { $0.settings.login?.username }, [nil, nil, "ec2-user", "ec2-user", "root", "root", nil, nil])
        XCTAssertEqual(royal.items[2].settings.login?.keyPath, "/keys/x.pem")
        XCTAssertEqual(admin?.username, "CORP\\jdoe")
        XCTAssertEqual(royal.credentials.count, 1)
        XCTAssertEqual(royal.needPassword, 2)
        XCTAssertFalse(String(decoding: try royal.document.encoded(), as: UTF8.self).contains("ENCRYPTED"))
    }

    func testRemoteDesktop() throws {
        let royal = try read(
            object("RoyalRDSConnection", "a", parent: "d", ["Name": "a", "URI": "localhost", "RDPPort": "45001", "RedirectClipboard": "True", "RedirectDrives": "True", "Drives": "/a/RDP;/gone"]),
            object("RoyalRDSConnection", "b", parent: "d", position: 1, ["Name": "b", "URI": "h", "RDPPort": "3389", "RedirectClipboard": "False", "RedirectDrives": "False", "Drives": "/a/RDP"]),
            exists: { $0 == "/a/RDP" })
        XCTAssertEqual(royal.items[0].settings.port, 45001)
        XCTAssertEqual(royal.items[0].rdp, RDPOptions(folders: ["/a/RDP"]))
        XCTAssertNil(royal.items[1].settings.port)
        XCTAssertEqual(royal.items[1].rdp, RDPOptions(clipboard: false))
        XCTAssertEqual(royal.remarks, ["Shared folders that are not on this Mac were left out: /gone"])
    }

    func testCustomCommands() throws {
        func custom(_ id: Int, _ command: String) -> String {
            object("RoyalSSHConnection", "\(id)", parent: "d", position: id, ["Name": command, "ConnectionType": "custom;Custom Commands", "CustomCommandOSX": command])
        }
        let royal = try read(custom(1, "/usr/bin/ssh web_1"), custom(2, "ssh -p 2222 -J bastion me@host -L 1:h:2"),
                             custom(3, "/usr/bin/top"), custom(4, "ssh host uptime"), custom(5, "ssh host; reboot"), custom(6, "ssh -F x host"))
        XCTAssertEqual(royal.items.map(\.host), ["web_1", "host"])
        XCTAssertEqual(royal.items[1].settings, Settings(user: "me", port: 2222, transport: Transport(kind: .sshJump, jumpHost: "bastion")))
        XCTAssertEqual(royal.items[1].forwards?.count, 1)
        XCTAssertEqual(royal.skipped.count, 4)
    }

    func testNamesFromTheSSHConfigurationKeepTheirLogin() throws {
        func custom(_ id: Int, key: String) -> String {
            object("RoyalSSHConnection", "\(id)", parent: "d", position: id, [
                "Name": "\(id)", "ConnectionType": "custom;Custom Commands", "CustomCommandOSX": "ssh web", "CredentialMode": "2",
                "CredentialFromParent": "False", "CredentialUsername": "me", "CredentialKeyFile": key])
        }
        let royal = try read(custom(1, key: "/keys/here"), custom(2, key: "/keys/gone"), exists: { $0 == "/keys/here" })
        XCTAssertEqual(royal.items.map { $0.settings.login?.keyPath }, ["/keys/here", nil])
        XCTAssertEqual(royal.credentials, [])
        XCTAssertEqual(royal.remarks, [])
    }

    func testLeavesOutTrashAndUnsupportedKinds() throws {
        let royal = try read(
            object("RoyalTrash", "t", parent: "d", [:]),
            object("RoyalFolder", "tf", parent: "t", ["Name": "old"]),
            object("RoyalSSHConnection", "x", parent: "tf", ["Name": "x", "URI": "h"].merging(sshType) { $1 }),
            object("RoyalTeamViewerConnection", "v", parent: "d", ["Name": "tv"]),
            object("RoyalSSHConnection", "s", parent: "d", ["Name": "serial", "ConnectionType": "serial;Serial"]),
            object("RoyalFileTransferConnection", "f", parent: "d", ["Name": "files", "URI": "h", "Port": "22"]))
        XCTAssertEqual(royal.items.map(\.type), [.sftp])
        XCTAssertEqual(royal.trashCount, 2)
        XCTAssertEqual(Set(royal.skipped.map(\.name)), ["tv", "serial"])
    }

    func testRefusesOtherFiles() {
        for text in ["", "{}", "<html></html>", "<RTSZDocument>AAAA</RTSZDocument>"] {
            XCTAssertThrowsError(try RoyalImport(Data(text.utf8)))
        }
    }

    func testAddingToADocument() throws {
        let royal = try read(object("RoyalCredential", "c", parent: "d", ["Name": "Admin"]))
        var document = MeiDocument(name: "Mine", items: [Item(type: .ssh, name: "x")], credentials: [Credential(name: "Admin")])
        document.add(royal, folderName: "Work")
        XCTAssertEqual(document.items.map(\.name), ["x", "Work"])
        XCTAssertEqual(document.credentials.map(\.name), ["Admin", "Admin (Royal TSX)"])
    }
}
