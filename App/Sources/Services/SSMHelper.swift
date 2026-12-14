import Foundation
import MeiConnectCore

/// MeiConnect's own binary starts AWS SSM sessions too, with `--ssm-session`: it asks AWS for the
/// session, and Amazon's Session Manager plugin inside the app then carries the data.
/// `ssh` runs it as its `ProxyCommand`; tunnels and shells run it directly.
enum SSMHelper {
    private static let responseKey = "AWS_SSM_START_SESSION_RESPONSE"
    private static var plugin: pid_t = 0

    /// Returns an exit code when this process was started for an SSM session, nil otherwise.
    static func runIfRequested() -> Int32? {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.first == SSMSession.argument else { return nil }
        guard let (session, region) = SSMSession.parse(arguments) else { return fail("The AWS SSM session has a wrong region or target.") }
        let path = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/session-manager-plugin").path
        guard FileManager.default.isExecutableFile(atPath: path) else {
            return fail("The Session Manager plugin is missing in this copy of MeiConnect. Install MeiConnect again.")
        }
        let env = ProcessInfo.processInfo.environment
        guard let id = env[awsKeyIDKey], let ref = env[awsSecretRefKey] else { return fail("The connection has no AWS access key.") }
        guard let secret = SecretServer.read(ref) else {
            return fail("The Secret Access Key is not stored on this Mac. Enter it under Credentials.")
        }
        return run(session, region: region, keys: AWSKeys(accessKeyID: id, secret: secret), path: path)
    }

    private static func run(_ session: SSMSession, region: String, keys: AWSKeys, path: String) -> Int32 {
        guard let body = try? session.requestBody else { return fail("The AWS SSM session could not be described.") }
        // The plugin needs keys of its own to reconnect and for encrypted sessions. It gets temporary
        // ones, so that the real secret is never in another program's environment.
        var temporary: AWSKeys?
        let asked = DispatchGroup()
        DispatchQueue.global().async(group: asked) { temporary = temporaryKeys(keys, region: region) }

        let answer: [String: Any]
        switch call("StartSession", body, region: region, keys: keys) {
        case .success(let json): answer = json
        case .failure(let problem): return fail(problem.text)
        }
        guard let id = answer["SessionId"] as? String, let token = answer["TokenValue"] as? String, let url = answer["StreamUrl"] as? String,
              let response = try? JSONSerialization.data(withJSONObject: ["SessionId": id, "TokenValue": token, "StreamUrl": url])
        else { return fail("AWS gave an answer that MeiConnect does not understand.") }
        asked.wait()

        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("MEICONNECT_") && !$0.key.hasPrefix("AWS_") && !$0.key.hasPrefix("SSH_ASKPASS") }
        env[responseKey] = String(decoding: response, as: UTF8.self)
        // Nothing from ~/.aws.
        env["AWS_CONFIG_FILE"] = "/dev/null"
        env["AWS_SHARED_CREDENTIALS_FILE"] = "/dev/null"
        env["AWS_REGION"] = region
        if let temporary {
            env["AWS_ACCESS_KEY_ID"] = temporary.accessKeyID
            env["AWS_SECRET_ACCESS_KEY"] = temporary.secret
            env["AWS_SESSION_TOKEN"] = temporary.sessionToken
        }
        let host = AWSRequest(service: "ssm", region: region, headers: [:], body: Data()).host
        let status = runPlugin(path, [responseKey, region, "StartSession", "", String(decoding: body, as: UTF8.self), "https://\(host)"], env,
                               sshPort: session.documentName == "AWS-StartSSHSession" ? session.parameters["portNumber"] ?? "22" : nil)
        // Usually the session is over by now. If not, for example after a tunnel was stopped, AWS would keep it for 20 minutes.
        if let end = try? JSONSerialization.data(withJSONObject: ["SessionId": id]) {
            _ = call("TerminateSession", end, region: region, keys: keys, timeout: 5)
        }
        return status
    }

    // MARK: - The plugin

    /// Runs the plugin in this terminal and waits for it. Ctrl-C and the like are the plugin's business.
    /// - Parameter sshPort: set when `ssh` reads the plugin's output. It would hide the plugin's messages,
    ///   so they are repeated where the user sees them if no SSH server answers.
    static func runPlugin(_ path: String, _ arguments: [String], _ env: [String: String], sshPort: String?) -> Int32 {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t()
        sigfillset(&defaults)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var files: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&files)
        defer { posix_spawn_file_actions_destroy(&files) }
        (0...2).forEach { _ = posix_spawn_file_actions_addinherit_np(&files, $0) }
        var output: [Int32] = [-1, -1]
        if sshPort != nil {
            guard pipe(&output) == 0 else { return fail("The AWS SSM session could not be connected to ssh.") }
            posix_spawn_file_actions_adddup2(&files, output[1], 1)
        }

        for ignored in [SIGINT, SIGQUIT, SIGTSTP] { signal(ignored, SIG_IGN) }
        var argv = ([path] + arguments).map { strdup($0) } + [nil]
        var envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        let error = posix_spawn(&plugin, path, &files, &attributes, &argv, &envp)
        if sshPort != nil { close(output[1]) }
        guard error == 0 else { return fail("The Session Manager plugin did not start: \(String(cString: strerror(error)))") }
        for ending in [SIGTERM, SIGHUP] { signal(ending) { _ in if SSMHelper.plugin > 0 { kill(SSMHelper.plugin, SIGTERM) } } }

        if let sshPort, let messages = passOn(output[0]) {
            let text = messages.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            _ = fail((["The AWS SSM session ended before an SSH server answered on port \(sshPort) of the instance."] + text
                + ["Check that SSH runs there on this port, or set SSM mode to “Session Manager shell”, which needs no SSH."]).joined(separator: "\r\n[MeiConnect] "))
        }

        var status: Int32 = 0
        while waitpid(plugin, &status, 0) < 0, errno == EINTR {}
        plugin = 0
        let signalled = status & 0x7f
        return signalled == 0 ? (status >> 8) & 0xff : 128 + signalled
    }

    /// Copies the plugin's output to ssh until it ends.
    /// - Returns: what came instead, when there was no greeting of an SSH server.
    private static func passOn(_ input: Int32) -> String? {
        signal(SIGPIPE, SIG_IGN)
        defer { close(input) }
        var start: Data? = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = read(input, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            if start != nil {
                start!.append(contentsOf: buffer[..<count])
                if start!.range(of: Data("SSH-".utf8)) != nil || start!.count > 16_384 { start = nil }
            }
            var sent = 0
            while sent < count {
                let written = buffer[sent..<count].withUnsafeBytes { write(1, $0.baseAddress, $0.count) }
                if written < 0, errno == EINTR { continue }
                guard written > 0 else {
                    // ssh is gone.
                    if plugin > 0 { kill(plugin, SIGTERM) }
                    return nil
                }
                sent += written
            }
        }
        return start.map { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: - AWS

    private struct Problem: Error { var text: String }

    private static func call(_ action: String, _ body: Data, region: String, keys: AWSKeys, timeout: TimeInterval = 20) -> Result<[String: Any], Problem> {
        let request = AWSRequest(service: "ssm", region: region, headers: [
            "Content-Type": "application/x-amz-json-1.1", "X-Amz-Target": "AmazonSSM.\(action)"], body: body)
        return send(request.signed(with: keys), timeout: timeout)
    }

    private static func temporaryKeys(_ keys: AWSKeys, region: String) -> AWSKeys? {
        let request = AWSRequest(service: "sts", region: region, headers: [
            "Content-Type": "application/x-www-form-urlencoded; charset=utf-8", "Accept": "application/json"],
            body: Data("Action=GetSessionToken&Version=2011-06-15".utf8))
        guard case .success(let json) = send(request.signed(with: keys), timeout: 8),
              let response = json["GetSessionTokenResponse"] as? [String: Any], let result = response["GetSessionTokenResult"] as? [String: Any],
              let found = result["Credentials"] as? [String: Any], let id = found["AccessKeyId"] as? String,
              let secret = found["SecretAccessKey"] as? String, let token = found["SessionToken"] as? String else { return nil }
        return AWSKeys(accessKeyID: id, secret: secret, sessionToken: token)
    }

    private static func send(_ request: URLRequest, timeout: TimeInterval) -> Result<[String: Any], Problem> {
        var request = request
        request.timeoutInterval = timeout
        var result: Result<[String: Any], Problem> = .failure(Problem(text: "AWS did not answer."))
        let done = DispatchSemaphore(value: 0)
        let session = URLSession(configuration: .ephemeral)
        session.dataTask(with: request) { data, response, error in
            defer { done.signal() }
            guard let data, let response = response as? HTTPURLResponse else {
                result = .failure(Problem(text: "AWS could not be reached: \(error?.localizedDescription ?? "no answer")"))
                return
            }
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            result = response.statusCode == 200 ? .success(json) : .failure(Problem(text: describe(json, status: response.statusCode)))
        }.resume()
        done.wait()
        return result
    }

    private static func describe(_ json: [String: Any], status: Int) -> String {
        let type = (json["__type"] as? String)?.split(separator: "#").last.map(String.init) ?? "HTTP \(status)"
        let message = (json["message"] ?? json["Message"]) as? String ?? ""
        // AWS can refuse an unknown key without giving a reason.
        if status == 403, json.isEmpty { return "AWS refused the access key. Check the Access Key ID and the Secret Access Key under Credentials." }
        let hint: String
        switch type {
        case "UnrecognizedClientException", "InvalidSignatureException", "InvalidClientTokenId":
            hint = " Check the Access Key ID and the Secret Access Key under Credentials."
        case "TargetNotConnected": hint = " Check the target instance and the region, and that the instance is running."
        default: hint = ""
        }
        return "AWS: \(message.isEmpty ? type : "\(message) (\(type))")\(hint)"
    }

    private static func fail(_ text: String) -> Int32 {
        FileHandle.standardError.write(Data("[MeiConnect] \(text)\r\n".utf8))
        return 1
    }
}
