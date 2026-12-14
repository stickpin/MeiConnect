import XCTest
@testable import MeiConnectCore

final class RDPPlanTests: XCTestCase {
    private func plan(_ original: Item, credential: Credential? = nil) throws -> RDPPlan {
        var doc = MeiDocument(name: "Test", awsKeys: [AWSKey(id: "k", name: "prod", accessKeyID: "AKID", secretRef: "s", region: "eu-west-1")])
        var item = original
        if let credential {
            doc.credentials = [credential]
            item.settings.credential = credential.id
        }
        doc.items = [item]
        return try RDPPlan.build(item: item, in: doc, localPort: 50001,
                                 options: LaunchOptions(sshPath: "/usr/bin/ssh", ssmExecutable: "/mei", askpassExecutable: "/askpass"))
    }

    func testDirect() throws {
        var item = Item(type: .rdp, name: "dc01", host: "10.0.0.10")
        item.settings.user = #"CORP\admin"#
        let plan = try plan(item, credential: Credential(name: "win", username: "other", secretRef: "ref"))
        XCTAssertEqual(plan.connectHost, "10.0.0.10")
        XCTAssertEqual(plan.connectPort, 3389)
        XCTAssertNil(plan.helper)
        XCTAssertEqual(plan.username, #"CORP\admin"#)
        XCTAssertEqual(plan.passwordRef, "ref")
    }

    func testSSMToAnotherHost() throws {
        var item = Item(type: .rdp, name: "admin", host: "172.16.0.5")
        item.settings.transport = Transport(kind: .ssm, target: "i-0abc", ssmMode: .ssh)
        item.settings.aws = AWSSettings(key: "k", region: "eu-central-1")
        let plan = try plan(item)
        XCTAssertEqual(plan.connectHost, "127.0.0.1")
        XCTAssertEqual(plan.connectPort, 50001)
        XCTAssertEqual(plan.serverName, "172.16.0.5")
        XCTAssertEqual(plan.helper?.arguments, [
            "--ssm-session", "--region", "eu-central-1", "--target", "i-0abc",
            "--document", "AWS-StartPortForwardingSessionToRemoteHost", "--parameter", "host=172.16.0.5",
            "--parameter", "localPortNumber=50001", "--parameter", "portNumber=3389"])
    }

    func testSSMToTheInstanceItself() throws {
        var item = Item(type: .rdp, name: "admin")
        item.settings.transport = Transport(kind: .ssm, target: "i-0abc")
        item.settings.port = 3390
        item.settings.awsKey = "k"
        let plan = try plan(item)
        XCTAssertEqual(plan.serverName, "i-0abc")
        XCTAssertEqual(plan.helper.map { Array($0.arguments.suffix(5)) }, [
            "AWS-StartPortForwardingSession", "--parameter", "localPortNumber=50001", "--parameter", "portNumber=3390"])
    }

    func testSSHJump() throws {
        var item = Item(type: .rdp, name: "dc01", host: "10.0.0.10")
        item.settings.transport = Transport(kind: .sshJump, jumpHost: "first, me@bastion:2222")
        let plan = try plan(item, credential: Credential(name: "win", secretRef: "ref", keyPath: "~/.ssh/jump", passphraseRef: "phrase"))
        let helper = try XCTUnwrap(plan.helper)
        XCTAssertEqual(helper.executable, "/usr/bin/ssh")
        XCTAssertTrue(helper.arguments.contains("127.0.0.1:50001:10.0.0.10:3389"))
        XCTAssertEqual(Array(helper.arguments.suffix(7)),
                       ["-J", "first", "-i", "~/.ssh/jump", "-o", "IdentitiesOnly=yes", "ssh://me@bastion:2222"])
        XCTAssertEqual(helper.environment[askpassPassphraseRefKey], "phrase")
        // The Windows password must never be offered to the jump host.
        XCTAssertFalse(helper.environment.values.contains("ref"))
    }

    func testMissingParts() {
        var item = Item(type: .rdp, name: "x")
        XCTAssertThrowsError(try plan(item))
        item.settings.transport = Transport(kind: .ssm)
        XCTAssertThrowsError(try plan(item))
        item.host = "10.0.0.1"
        item.settings.transport = Transport(kind: .sshJump)
        XCTAssertThrowsError(try plan(item))
        XCTAssertThrowsError(try plan(Item(type: .ssh, name: "s", host: "h")))
    }

    func testSplitUser() {
        XCTAssertEqual(RDPPlan.splitUser(#"CORP\jo"#).domain, "CORP")
        XCTAssertEqual(RDPPlan.splitUser(#"CORP\jo"#).user, "jo")
        XCTAssertNil(RDPPlan.splitUser(#"\jo"#).domain)
        XCTAssertNil(RDPPlan.splitUser("jo@corp.local").domain)
        XCTAssertEqual(RDPPlan.splitUser("jo@corp.local").user, "jo@corp.local")
    }

    func testSharedFolders() throws {
        var item = Item(type: .rdp, name: "dc01", host: "10.0.0.10")
        XCTAssertNil(try plan(item).clipboard)
        XCTAssertEqual(try plan(item).folders, [])
        item.rdp = RDPOptions(clipboard: false, folders: ["/Volumes/Archive/Work/RDP", "/Users/me/rdp", "/Volumes/Archive/Work/RDP",
                                                          "/tmp/My Files", "relative", "/"])
        let result = try plan(item)
        XCTAssertEqual(result.clipboard, false)
        XCTAssertEqual(result.folders.map(\.name), ["RDP", "rdp_2", "My_Files", "Mac"])
        XCTAssertEqual(result.folders.first?.path, "/Volumes/Archive/Work/RDP")
    }

    func testOptionsSurviveSaving() throws {
        var doc = MeiDocument(name: "T")
        doc.items = [Item(type: .rdp, name: "a", host: "h", rdp: RDPOptions(clipboard: true, folders: ["/x"])),
                     Item(type: .rdp, name: "b", host: "h", rdp: RDPOptions())]
        let data = try doc.encoded()
        XCTAssertEqual(String(decoding: data, as: UTF8.self).components(separatedBy: "\"rdp\" :").count, 2)
        XCTAssertEqual(try MeiDocument.decode(data).items[0].rdp, RDPOptions(clipboard: true, folders: ["/x"]))
    }
}
