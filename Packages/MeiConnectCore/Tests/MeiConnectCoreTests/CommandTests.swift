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

    func testPortForwards() throws {
        let item = Item(type: .ssh, name: "jmp", host: "jmp.local", forwards: [
            PortForward(sourcePort: 45001, destination: "10.0.192.169:3389", ipProtocol: .ipv4),
            PortForward(sourcePort: 45002, destination: "10.0.160.32:3389"),
            PortForward(location: .remote, sourcePort: 9000, destination: "localhost:8080"),
            PortForward(location: .dynamic, sourcePort: 1080),
            PortForward(sourcePort: 45003, destination: "missing-port"),
            PortForward(sourcePort: 45004, destination: "[fd00::1]:22", ipProtocol: .ipv6)
        ])
        let args = try TerminalCommandBuilder.build(item: item, in: MeiDocument(name: "t", items: [item]), options: options).arguments
        let joined = args.joined(separator: " ")
        XCTAssertTrue(joined.contains("-L 127.0.0.1:45001:10.0.192.169:3389"))
        XCTAssertTrue(joined.contains("-L 45002:10.0.160.32:3389"))
        XCTAssertTrue(joined.contains("-R 9000:localhost:8080"))
        XCTAssertTrue(joined.contains("-D 1080"))
        XCTAssertTrue(joined.contains("-L [::1]:45004:[fd00::1]:22"))
        XCTAssertFalse(joined.contains("45003"), "incomplete forwards are skipped")
        XCTAssertEqual(args.last, "jmp.local")
    }

    func testSSHTunnelItemRunsWithoutShell() throws {
        let item = Item(type: .tunnel, name: "jmp", host: "35.0.0.1", tunnel: TunnelSpec(mode: .sshLocal), forwards: [
            PortForward(sourcePort: 45001, destination: "10.0.192.169:3389"),
            PortForward(sourcePort: 45002, destination: "10.0.160.32:3389")
        ])
        let commands = try TunnelCommandBuilder.build(item: item, in: MeiDocument(name: "t", items: [item]), options: options)
        XCTAssertEqual(commands.count, 1)
        let args = commands[0].arguments
        XCTAssertTrue(args.contains("-N"))
        XCTAssertEqual(args.filter { $0 == "-L" }.count, 2)
        XCTAssertEqual(commands[0].environment["SSH_ASKPASS_REQUIRE"], "force", "host-key prompts need askpass without a terminal")
    }

    func testSSMTunnelItemRunsOneSessionPerForward() throws {
        let item = Item(type: .tunnel, name: "db", settings: Settings(aws: AWSSettings(profile: "p", region: "eu-central-1"),
                                                                       transport: Transport(kind: .ssm, target: "i-1")),
                        tunnel: TunnelSpec(mode: .ssmRemoteHost), forwards: [
            PortForward(sourcePort: 15432, destination: "db.internal:5432"),
            PortForward(sourcePort: 8080, destination: "localhost:80")
        ])
        let commands = try TunnelCommandBuilder.build(item: item, in: MeiDocument(name: "t", items: [item]), options: options)
        XCTAssertEqual(commands.count, 2)
        let first = commands[0].arguments.joined(separator: " ")
        XCTAssertTrue(first.contains("--target i-1 --document-name AWS-StartPortForwardingSessionToRemoteHost"))
        XCTAssertTrue(first.contains("host=db.internal,portNumber=5432,localPortNumber=15432"))
        XCTAssertTrue(first.contains("--profile p --region eu-central-1"))
        XCTAssertTrue(commands[1].arguments.joined(separator: " ").contains("AWS-StartPortForwardingSession --parameters portNumber=80,localPortNumber=8080"))

        var remote = item
        remote.forwards = [PortForward(location: .remote, sourcePort: 9000, destination: "x:1")]
        XCTAssertThrowsError(try TunnelCommandBuilder.build(item: remote, in: MeiDocument(name: "t", items: [remote]), options: options))
    }

    func testLegacyTunnelBecomesForward() throws {
        let item = Item(type: .tunnel, name: "old", host: "h",
                        tunnel: TunnelSpec(mode: .sshLocal, localPort: 15432, remoteHost: "db", remotePort: 5432))
        XCTAssertEqual(item.effectiveForwards.first?.destination, "db:5432")
        let args = try TunnelCommandBuilder.build(item: item, in: MeiDocument(name: "t", items: [item]), options: options)[0].arguments
        XCTAssertTrue(args.joined(separator: " ").contains("-L 15432:db:5432"))
    }

    func testDoesNotAddKeysToAgent() throws {
        let item = Item(type: .ssh, name: "a", host: "h")
        let args = try TerminalCommandBuilder.build(item: item, in: MeiDocument(name: "t", items: [item]), options: options).arguments
        XCTAssertTrue(args.joined(separator: " ").contains("-o AddKeysToAgent=no"))
    }

    func testForwardDescriptions() throws {
        let parsed = PortForward.parse("45001:10.0.192.169:3389  # web-1 RDP\n45002:10.0.160.32:3389")
        XCTAssertEqual(parsed.forwards.map(\.description), ["web-1 RDP", nil])
        let data = try JSONEncoder().encode(parsed.forwards[0])
        XCTAssertEqual(try JSONDecoder().decode(PortForward.self, from: data).description, "web-1 RDP")
        let old = #"{"id":"a","location":"local","sourcePort":1,"destination":"h:2","ipProtocol":"auto"}"#
        XCTAssertNil(try JSONDecoder().decode(PortForward.self, from: Data(old.utf8)).description)
    }

    func testForwardsDisableControlMaster() throws {
        let opts = LaunchOptions(controlDirectory: "/tmp/cm")
        let plain = Item(type: .ssh, name: "a", host: "h")
        let withForward = Item(type: .ssh, name: "b", host: "h", forwards: [PortForward(sourcePort: 1, destination: "x:2")])
        let doc = MeiDocument(name: "t", items: [plain, withForward])
        XCTAssertTrue(try TerminalCommandBuilder.build(item: plain, in: doc, options: opts).arguments.contains("ControlMaster=auto"))
        XCTAssertFalse(try TerminalCommandBuilder.build(item: withForward, in: doc, options: opts).arguments.contains("ControlMaster=auto"))
    }

    func testParsePastedForwards() {
        let text = """
        45001:10.0.192.169:3389
        -L 45002:10.0.160.32:3389
        -L127.0.0.1:45003:10.0.224.32:3389
        -R 9000:localhost:8080
        -D 1080
        LocalForward 45004 172.23.16.118:3389
        # comment
        nonsense
        ssh -L 45005:172.16.23.205:3389 -L 45006:[fd00::1]:22 jump
        """
        let result = PortForward.parse(text)
        XCTAssertEqual(result.forwards.map(\.sourcePort), [45001, 45002, 45003, 9000, 1080, 45004, 45005, 45006])
        XCTAssertEqual(result.forwards[2].ipProtocol, .ipv4)
        XCTAssertEqual(result.forwards[3].location, .remote)
        XCTAssertEqual(result.forwards[4].location, .dynamic)
        XCTAssertEqual(result.forwards[5].destination, "172.23.16.118:3389")
        XCTAssertEqual(result.forwards[7].destination, "[fd00::1]:22")
        XCTAssertTrue(result.rejected.contains("nonsense"))
    }

    func testForwardsRoundTrip() throws {
        let item = Item(type: .ssh, name: "x", host: "h", forwards: [PortForward(sourcePort: 1, destination: "a:2")])
        let doc = MeiDocument(name: "t", items: [item])
        XCTAssertEqual(try MeiDocument.decode(doc.encoded()), doc)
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
        XCTAssertFalse(launcher.contains("$$"))
    }

    func testLauncherPidFileHoldsTheCommandsProcessID() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("a b.pid"), out = dir.appendingPathComponent("out")
        let script = dir.appendingPathComponent("run.sh")
        let command = TerminalCommand(executable: "/bin/sh", arguments: ["-c", "echo $$ > '\(out.path)'"])
        try ITerm2.launcherScript(for: command, title: "web", pidFile: pidFile.path)
            .write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let pid = try String(contentsOf: pidFile, encoding: .utf8)
        XCTAssertEqual(pid, try String(contentsOf: out, encoding: .utf8))
        XCTAssertEqual(Int32(pid.trimmingCharacters(in: .whitespacesAndNewlines)), process.processIdentifier)
    }
}
