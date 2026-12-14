import XCTest
@testable import MeiConnectCore

final class LoginTests: XCTestCase {
    private let saved = Credential(id: "c", name: "Admin", username: "admin", secretRef: "cred-c-password")

    private func document(folder: Settings = Settings(), item: Settings, type: ItemType = .ssh) -> (MeiDocument, Item) {
        let item = Item(type: type, name: "web", host: "h", settings: item)
        let folder = Item(type: .folder, name: "f", settings: folder, children: [item])
        return (MeiDocument(name: "T", settings: Settings(user: "default"), items: [folder], credentials: [saved]), item)
    }

    private func login(_ user: String?, _ ref: String? = nil, key: String? = nil) -> Credential {
        Credential(id: "l", name: "", username: user, secretRef: ref, keyPath: key)
    }

    func testSSHUsesTheConnectionsOwnLogin() throws {
        let (document, item) = document(folder: Settings(credential: "c"), item: Settings(login: login("root", "login-l-password")))
        let command = try TerminalCommandBuilder.build(item: item, in: document, options: LaunchOptions(askpassExecutable: "/askpass"))
        XCTAssertEqual(command.arguments.last, "root@h")
        XCTAssertEqual(command.environment[askpassSecretRefKey], "login-l-password")
    }

    func testRemoteDesktopUsesTheConnectionsOwnLogin() throws {
        let (document, item) = document(item: Settings(login: login("CORP\\jdoe", "r")), type: .rdp)
        let plan = try RDPPlan.build(item: item, in: document, localPort: 1)
        XCTAssertEqual(plan.username, "CORP\\jdoe")
        XCTAssertEqual(plan.passwordRef, "r")
    }

    func testFolderLoginIsInherited() throws {
        let (document, item) = document(folder: Settings(login: login("root", "r", key: "/k")), item: Settings())
        let command = try TerminalCommandBuilder.build(item: item, in: document)
        XCTAssertEqual(command.arguments.last, "root@h")
        XCTAssertTrue(command.arguments.contains("/k"))
    }

    func testALoginReplacesTheInheritedOneAsAWhole() {
        let folder = Settings(user: "folder", login: login("root", "r"))
        XCTAssertNil(Settings(credential: "c").merged(over: folder).login)
        XCTAssertNil(Settings(login: login("me")).merged(over: Settings(credential: "c")).credential)
        // An empty login means: do not use the folder's password.
        let empty = Settings(login: login(nil)).merged(over: folder)
        XCTAssertNil(empty.login?.secretRef)
        XCTAssertEqual(empty.user, "folder")
        XCTAssertNil(Settings(login: login("me")).merged(over: folder).user)
    }

    func testMovingSingleUseCredentials() throws {
        func item(_ id: String, _ type: ItemType = .ssh, _ credential: String?, user: String? = nil, _ children: [Item]? = nil) -> Item {
            Item(id: id, type: type, name: id, host: "h", settings: Settings(user: user, credential: credential), children: children)
        }
        let credentials = ["one", "two", "folder", "all", "unused", "user"].map { Credential(id: $0, name: $0, username: "u-\($0)", secretRef: "s-\($0)") }
        var document = MeiDocument(name: "T", settings: Settings(credential: "all"), items: [
            item("f", .folder, "folder", [item("a", .ssh, "one"), item("b", .ssh, "two")]), item("c", .ssh, "two"), item("d", .ssh, "all"), item("e", .ssh, "user", user: "me")
        ], credentials: credentials)
        let before = Set(document.secretRefs)
        XCTAssertEqual(document.singleUseCredentials.map(\.id), ["one", "user"])
        document.moveSingleUseCredentials()
        XCTAssertEqual(document.credentials.map(\.id), ["two", "folder", "all", "unused"])
        XCTAssertEqual(document.item(withID: "a")?.settings, Settings(login: Credential(id: "one", name: "", username: "u-one", secretRef: "s-one")))
        XCTAssertEqual(document.item(withID: "e")?.settings.login?.username, "me")
        XCTAssertEqual(document.item(withID: "b")?.settings.credential, "two")
        XCTAssertEqual(Set(document.secretRefs), before)
        XCTAssertEqual(try MeiDocument.decode(document.encoded()), document)
    }
}
