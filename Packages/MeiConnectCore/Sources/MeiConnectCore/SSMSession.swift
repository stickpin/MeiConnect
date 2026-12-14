import CryptoKit
import Foundation

/// Environment keys for MeiConnect's `--ssm-session` mode. The secret itself is never among them.
public let awsKeyIDKey = "MEICONNECT_AWS_KEY_ID"
public let awsSecretRefKey = "MEICONNECT_AWS_SECRET_REF"

/// An AWS SSM session: what `StartSession` is asked for. Travels to the helper as its arguments.
public struct SSMSession: Hashable, Sendable {
    public static let argument = "--ssm-session"

    public var target: String
    /// The SSM document to run; nil opens a shell.
    public var documentName: String?
    public var parameters: [String: String]

    public init(target: String, documentName: String? = nil, parameters: [String: String] = [:]) {
        self.target = target
        self.documentName = documentName
        self.parameters = parameters
    }

    /// A session that listens on `localPort` on this Mac and reaches `host:port` from the target
    /// instance; a local host name means the instance itself.
    static func portForward(target: String, host: String, port: String, localPort: Int) -> SSMSession {
        var session = SSMSession(target: target, documentName: "AWS-StartPortForwardingSession",
                                 parameters: ["portNumber": port, "localPortNumber": String(localPort)])
        if !["localhost", "127.0.0.1", "::1"].contains(host.lowercased()) {
            session.documentName = "AWS-StartPortForwardingSessionToRemoteHost"
            session.parameters["host"] = host
        }
        return session
    }

    /// The helper process that runs this session with a document's AWS key.
    func command(document: MeiDocument, aws: AWSSettings?, options: LaunchOptions) throws -> TerminalCommand {
        guard let key = document.awsKey(withID: aws?.key), let secretRef = key.secretRef, !key.accessKeyID.isEmpty else {
            throw CommandError.missingAWSKey
        }
        let region = [aws?.region, key.region].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        guard let region else { throw CommandError.missingAWSRegion }
        var args = [Self.argument, "--region", region, "--target", target]
        if let documentName { args += ["--document", documentName] }
        for name in parameters.keys.sorted() { args += ["--parameter", "\(name)=\(parameters[name]!)"] }
        return TerminalCommand(executable: options.ssmExecutable, arguments: args,
                               environment: [awsKeyIDKey: key.accessKeyID, awsSecretRefKey: secretRef])
    }

    /// Reads the arguments that `command` makes. Nil when they are something else.
    public static func parse(_ arguments: [String]) -> (session: SSMSession, region: String)? {
        guard arguments.first == argument, arguments.count % 2 == 1 else { return nil }
        var session = SSMSession(target: "")
        var region = ""
        for index in stride(from: 1, to: arguments.count, by: 2) {
            let value = arguments[index + 1]
            switch arguments[index] {
            case "--region": region = value
            case "--target": session.target = value
            case "--document": session.documentName = value
            case "--parameter":
                guard let equals = value.firstIndex(of: "=") else { return nil }
                session.parameters[String(value[..<equals])] = String(value[value.index(after: equals)...])
            default: return nil
            }
        }
        return session.target.isEmpty || !AWSRequest.isRegion(region) ? nil : (session, region)
    }

    /// The body of the `StartSession` call, which the Session Manager plugin gets too.
    public var requestBody: Data {
        get throws {
            var body: [String: Any] = ["Target": target]
            if let documentName { body["DocumentName"] = documentName }
            if !parameters.isEmpty { body["Parameters"] = parameters.mapValues { [$0] } }
            return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        }
    }
}

public struct AWSKeys: Sendable {
    public var accessKeyID: String
    public var secret: String
    public var sessionToken: String?

    public init(accessKeyID: String, secret: String, sessionToken: String? = nil) {
        self.accessKeyID = accessKeyID
        self.secret = secret
        self.sessionToken = sessionToken
    }
}

/// A POST to an AWS service, signed with Signature Version 4.
public struct AWSRequest: Sendable {
    public var service: String
    public var region: String
    public var headers: [String: String]
    public var body: Data

    public init(service: String, region: String, headers: [String: String], body: Data) {
        self.service = service
        self.region = region
        self.headers = headers
        self.body = body
    }

    /// The region becomes part of a host name, so it must be nothing but a region.
    public static func isRegion(_ text: String) -> Bool {
        text.range(of: "^[a-z]{2,}(-[a-z]+)+-[0-9]+$", options: .regularExpression) != nil
    }

    public var host: String { "\(service).\(region).amazonaws.com" + (region.hasPrefix("cn-") ? ".cn" : "") }

    public func signed(with keys: AWSKeys, at date: Date = Date()) -> URLRequest {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let time = formatter.string(from: date)
        let day = String(time.prefix(8))

        var all = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }) { $1 }
        all["host"] = host
        all["x-amz-date"] = time
        all["x-amz-security-token"] = keys.sessionToken
        let names = all.keys.sorted()
        let signedNames = names.joined(separator: ";")
        let canonical = (["POST", "/", ""] + names.map { "\($0):\(all[$0]!)" } + ["", signedNames, Self.hex(SHA256.hash(data: body))])
            .joined(separator: "\n")
        let scope = "\(day)/\(region)/\(service)/aws4_request"
        let toSign = ["AWS4-HMAC-SHA256", time, scope, Self.hex(SHA256.hash(data: Data(canonical.utf8)))].joined(separator: "\n")
        var key = SymmetricKey(data: Data("AWS4\(keys.secret)".utf8))
        for part in [day, region, service, "aws4_request"] {
            key = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(part.utf8), using: key)))
        }
        let signature = Self.hex(HMAC<SHA256>.authenticationCode(for: Data(toSign.utf8), using: key))

        var request = URLRequest(url: URL(string: "https://\(host)/")!)
        request.httpMethod = "POST"
        request.httpBody = body
        for name in names where name != "host" { request.setValue(all[name], forHTTPHeaderField: name) }
        request.setValue("AWS4-HMAC-SHA256 Credential=\(keys.accessKeyID)/\(scope), SignedHeaders=\(signedNames), Signature=\(signature)",
                         forHTTPHeaderField: "Authorization")
        return request
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
