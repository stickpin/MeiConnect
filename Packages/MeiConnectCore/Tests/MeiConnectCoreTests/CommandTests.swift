import XCTest
@testable import MeiConnectCore

final class CommandTests: XCTestCase {
    let options = LaunchOptions(sshPath: "/usr/bin/ssh", awsPath: "aws", controlDirectory: nil, askpassExecutable: "/Apps/MeiConnect", extraPath: ["/opt/homebrew/bin"])

    func testDirectSSH() throws {
        let item = Item(type: .ssh, name: "web", host: "web.local", settings: Settings(user: "deploy", port: 2200))
        let doc = MeiDocument(name: "t", items: [item])
        let cmd = try TerminalCommandBuilder.build(item: item, in: doc, options: options)
        XCTAssertEqual(cmd.executable, "/usr/bin/ssh")
        XCTAssertEqual(Array(cmd.arguments.suffix(3)), ["-p", "2200", "deploy@web.local"])
        XCTAssertTrue(cmd.environment.isEmpty)
        XCTAssertTrue(cmd.pathPrefix.isEmpty)
    }

    func testJumpHostAndKeyCredential() throws {
        let key = Credential(name: "k", username: "admin", keyPath: "~/.ssh/k", passphraseRef: "ref-1")
        let item = Item(type: .ssh, name: "app", host: "10.0.0.2", settings: Settings(
            credential: key.id, transport: Transport(kind: .sshJump, jumpHost: "admin@bastion")))
        let doc = MeiDocument(name: "t", items: [item], credentials: [key])
        let cmd = try TerminalCommandBuilder.build(item: item, in: doc, options: options)
        XCTAssertTrue(cmd.arguments.contains("-J"))
        XCTAssertEqual(cmd.arguments[cmd.arguments.firstIndex(of: "-i")! + 1], "~/.ssh/k")
        XCTAssertEqual(cmd.arguments.last, "admin@10.0.0.2")
        XCTAssertEqual(cmd.environment["SSH_ASKPASS"], "/Apps/MeiConnect")
        XCTAssertEqual(cmd.environment[askpassPassphraseRefKey], "ref-1")
        XCTAssertNil(cmd.environment[askpassSecretRefKey])
    }

    func testPasswordAndKeyTogether() throws {
        let cred = Credential(name: "both", username: "ubuntu", secretRef: "pw", keyPath: "~/.ssh/k", passphraseRef: "pp")
        let item = Item(type: .ssh, name: "h", host: "h.local", settings: Settings(credential: cred.id))
        let cmd = try TerminalCommandBuilder.build(item: item, in: MeiDocument(name: "t", items: [item], credentials: [cred]), options: options)
        XCTAssertTrue(cmd.arguments.contains("-i"))
        XCTAssertFalse(cmd.arguments.contains { $0.hasPrefix("PreferredAuthentications") }, "key must stay allowed")
        XCTAssertEqual(cmd.environment[askpassSecretRefKey], "pw")
        XCTAssertEqual(cmd.environment[askpassPassphraseRefKey], "pp")
        XCTAssertEqual(cmd.arguments.last, "ubuntu@h.local")
    }

    func testPasswordOnlyPrefersPasswordAuth() throws {
        let cred = Credential(name: "pw", username: "u", secretRef: "pw")
        let item = Item(type: .ssh, name: "h", host: "h", settings: Settings(credential: cred.id))
        let cmd = try TerminalCommandBuilder.build(item: item, in: MeiDocument(name: "t", items: [item], credentials: [cred]), options: options)
        XCTAssertFalse(cmd.arguments.contains("-i"))
        XCTAssertTrue(cmd.arguments.contains("PreferredAuthentications=keyboard-interactive,password"))
    }

    func testSSHOverSSMUsesProxyCommandWithInheritedProfile() throws {
        let item = Item(type: .ssh, name: "i", settings: Settings(transport: Transport(kind: .ssm, target: "i-0abc", ssmMode: .ssh)))
        let folder = Item(type: .folder, name: "AWS", settings: Settings(aws: AWSSettings(profile: "prod sso", region: "eu-west-1"), user: "ec2-user"), children: [item])
        let doc = MeiDocument(name: "t", items: [folder])
        let cmd = try TerminalCommandBuilder.build(item: item, in: doc, options: options)
        let proxy = cmd.arguments.first { $0.hasPrefix("ProxyCommand=") }
        XCTAssertEqual(proxy, "ProxyCommand=aws ssm start-session --target %h --document-name AWS-StartSSHSession --parameters portNumber=%p --profile 'prod sso' --region eu-west-1")
        XCTAssertEqual(cmd.arguments.last, "ec2-user@i-0abc")
        XCTAssertEqual(cmd.pathPrefix, ["/opt/homebrew/bin"])
    }

    func testSSMShell() throws {
        let item = Item(type: .ssh, name: "i", settings: Settings(aws: AWSSettings(profile: "p"), transport: Transport(kind: .ssm, target: "i-0abc", ssmMode: .shell)))
        let cmd = try TerminalCommandBuilder.build(item: item, in: MeiDocument(name: "t", items: [item]), options: options)
        XCTAssertEqual(cmd.executable, "aws")
        XCTAssertEqual(cmd.arguments, ["ssm", "start-session", "--target", "i-0abc", "--profile", "p"])
    }

    func testErrors() {
        let noHost = Item(type: .ssh, name: "x")
        XCTAssertThrowsError(try TerminalCommandBuilder.build(item: noHost, in: MeiDocument(name: "t", items: [noHost]))) {
            XCTAssertEqual($0 as? CommandError, .missingHost)
        }
        let rdp = Item(type: .rdp, name: "r", host: "h")
        XCTAssertThrowsError(try TerminalCommandBuilder.build(item: rdp, in: MeiDocument(name: "t", items: [rdp])))
    }

    func testShellQuoting() {
        XCTAssertEqual(ShellQuote.quote("plain-word_1.2"), "plain-word_1.2")
        XCTAssertEqual(ShellQuote.quote("two words"), "'two words'")
        XCTAssertEqual(ShellQuote.quote("it's"), "'it'\\''s'")
        XCTAssertEqual(ShellQuote.quote(""), "''")
    }

    func testShellLineAndProcessEnvironment() {
        let cmd = TerminalCommand(executable: "/usr/bin/ssh", arguments: ["a b"], environment: ["K": "v v"], pathPrefix: ["/opt/x"])
        XCTAssertEqual(cmd.shellLine, "env PATH=/opt/x:\"$PATH\" 'K=v v' /usr/bin/ssh 'a b'")
        XCTAssertEqual(cmd.processEnvironment(base: ["PATH": "/usr/bin"])["PATH"], "/opt/x:/usr/bin")
    }

    func testITerm2Script() {
        let script = ITerm2.appleScript(runningScriptAt: "/tmp/a b.sh", title: "web \"1\"")
        XCTAssertTrue(script.contains("tell application id \"com.googlecode.iterm2\""))
        XCTAssertTrue(script.contains("command \"'/tmp/a b.sh'\""))
        XCTAssertTrue(script.contains("set name to \"web \\\"1\\\"\""))
        let launcher = ITerm2.launcherScript(for: TerminalCommand(executable: "/usr/bin/ssh", arguments: ["h"]), title: "web")
        XCTAssertTrue(launcher.hasPrefix("#!/bin/sh"))
        XCTAssertTrue(launcher.contains("exec /usr/bin/ssh h"))
    }
}
