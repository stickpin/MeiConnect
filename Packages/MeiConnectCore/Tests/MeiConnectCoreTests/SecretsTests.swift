import XCTest
@testable import MeiConnectCore

final class SecretsTests: XCTestCase {
    private func document() -> MeiDocument {
        var doc = MeiDocument(name: "Work", items: [Item(type: .ssh, name: "a", host: "h", settings: Settings(
            login: Credential(name: "", username: "u", secretRef: "login")))],
            awsKeys: [AWSKey(id: "k", name: "prod", accessKeyID: "AKID", secretRef: "aws")])
        doc.secrets = ["login": "hunter2", "aws": "topsecret"]
        doc.keepsSecrets = true
        return doc
    }

    func testSecretsAreOnlyInEncryptedFiles() throws {
        let doc = document()
        let plain = String(decoding: try doc.encoded(), as: UTF8.self) + String(decoding: try JSONEncoder().encode(doc), as: UTF8.self)
        XCTAssertFalse(plain.contains("hunter2") || plain.contains("topsecret") || plain.contains("keepsSecrets"))

        let key = try DocumentKey(newPassword: "pw", iterations: 1_000)
        let file = try EncryptedFile.seal(doc, with: key)
        XCTAssertTrue(String(decoding: file, as: UTF8.self).contains("meiconnect-encrypted/2"))
        XCTAssertFalse(String(decoding: file, as: UTF8.self).contains("hunter2"))
        XCTAssertEqual(try MeiDocument.decode(EncryptedFile.open(file, with: key)), doc)
        // The readable format line is protected too.
        let changed = Data(String(decoding: file, as: UTF8.self).replacingOccurrences(of: "encrypted/2", with: "encrypted/1").utf8)
        XCTAssertThrowsError(try EncryptedFile.open(changed, with: key))
        XCTAssertTrue(String(decoding: try EncryptedFile.seal(MeiDocument(name: "x"), with: key), as: UTF8.self).contains("meiconnect-encrypted/1"))
    }

    func testUnusedSecretsAreDropped() {
        var doc = document()
        doc.items = []
        doc.dropUnusedSecrets()
        XCTAssertEqual(doc.secrets, ["aws": "topsecret"])
    }

    /// Expected values from botocore's SigV4Auth, with a made-up key.
    func testSignature() {
        let request = AWSRequest(service: "ssm", region: "eu-central-1", headers: [
            "Content-Type": "application/x-amz-json-1.1", "X-Amz-Target": "AmazonSSM.StartSession"], body: Data(#"{"Target":"i-0abc"}"#.utf8))
        let date = ISO8601DateFormatter().date(from: "2026-12-14T18:30:05Z")!
        func signature(_ token: String?) -> String? {
            request.signed(with: AWSKeys(accessKeyID: "AKIDEXAMPLE", secret: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", sessionToken: token), at: date)
                .value(forHTTPHeaderField: "Authorization")
        }
        XCTAssertEqual(signature(nil), "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20261214/eu-central-1/ssm/aws4_request, SignedHeaders=content-type;host;x-amz-date;x-amz-target, Signature=1f5df11626e9c4fe7cddc2fd03007b6fda95ed52655bfb145f31562583ff1f0d")
        XCTAssertEqual(signature("TOKEN/abc+1="), "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20261214/eu-central-1/ssm/aws4_request, SignedHeaders=content-type;host;x-amz-date;x-amz-security-token;x-amz-target, Signature=27221f4d8b2207ac59958626a8a7f5e101a4881eb7ae0449eac5cab13c1d40d9")
        XCTAssertFalse(AWSRequest.isRegion("evil.com/#-1"))
        XCTAssertTrue(AWSRequest.isRegion("us-gov-west-1"))
    }

    func testTransferKeepsTheConnectionWorking() throws {
        let shared = Credential(id: "c", name: "Admin", username: "root", secretRef: "pw")
        let conn = Item(id: "i", type: .ssh, name: "web", host: "h")
        let folder = Item(id: "f", type: .folder, name: "AWS", settings: Settings(
            aws: AWSSettings(key: "k"), port: 2222, credential: "c", transport: Transport(kind: .ssm)), children: [conn])
        let source = MeiDocument(name: "Work", items: [folder], credentials: [shared, Credential(name: "unrelated")],
                                 awsKeys: [AWSKey(id: "k", name: "prod", accessKeyID: "AKID", secretRef: "aws", region: "eu-west-1")])
        let values = ["pw": "hunter2", "aws": "topsecret"]
        var target = MeiDocument(name: "Home", items: [Item(id: "t", type: .folder, name: "T", settings: Settings(port: 22))],
                                 credentials: [Credential(name: "Admin", username: "other")])
        let transfer = try XCTUnwrap(source.transfer(of: "i"))
        XCTAssertEqual(Set(transfer.secretRefs), ["pw", "aws"])
        let added = try XCTUnwrap(target.add(transfer, at: .into("t"), newIDs: false, secrets: values, known: { _ in nil }))

        XCTAssertEqual(added.id, "i")
        let settings = target.effectiveSettings(for: "i")
        let credential = try XCTUnwrap(target.credential(for: settings))
        XCTAssertEqual(credential.name, "Admin (Work)")
        XCTAssertEqual(added.secrets[credential.secretRef!], "hunter2")
        XCTAssertEqual(settings.port, 2222)
        XCTAssertEqual(settings.transport?.kind, .ssm)
        let key = try XCTUnwrap(target.awsKey(withID: settings.aws?.key))
        XCTAssertEqual(added.secrets[key.secretRef!], "topsecret")
        XCTAssertEqual(target.credentials.count, 2)

        // A second copy uses the credentials that are there now, and gets its own id.
        let again = try XCTUnwrap(target.add(transfer, at: .bottom, newIDs: true, secrets: values, known: { added.secrets[$0] }))
        XCTAssertNotEqual(again.id, "i")
        XCTAssertEqual(target.awsKeys.count, 1)
        XCTAssertEqual(target.credentials.count, 2)
    }

    func testTransferOfAFolderWithLogins() throws {
        let login = Credential(name: "", username: "u", secretRef: "l")
        let a = Item(id: "a", type: .ssh, name: "a", host: "a", settings: Settings(login: login))
        let b = Item(id: "b", type: .ssh, name: "b", host: "b", settings: Settings(login: login))
        let source = MeiDocument(name: "S", items: [Item(id: "f", type: .folder, name: "F", children: [a, b])])
        var target = source
        target.id = "other"
        let added = try XCTUnwrap(target.add(source.transfer(of: "f")!, at: .top, newIDs: false, secrets: ["l": "x"], known: { _ in nil }))
        XCTAssertEqual(Set(target.allConnections.map(\.id)).count, 4, "ids that are taken are renewed")
        XCTAssertEqual(added.secrets.count, 1, "connections that shared a password still do")
        // A missing secret keeps its name.
        let missing = try XCTUnwrap(target.add(source.transfer(of: "a")!, at: .top, newIDs: true, secrets: [:], known: { _ in nil }))
        XCTAssertEqual(target.item(withID: missing.id)?.settings.login?.secretRef, "l")
    }
}
