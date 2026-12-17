import Foundation
@testable import MeiConnectCore
import XCTest

/// Runs against macOS's own sftp-server in a temporary folder: no network, no SSH.
final class SFTPClientTests: XCTestCase {
    private var server: Process!
    private var client: SFTPClient!
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sftp-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/libexec/sftp-server")
        server.currentDirectoryURL = folder
        let input = Pipe(), output = Pipe()
        server.standardInput = input
        server.standardOutput = output
        try server.run()
        client = SFTPClient(reading: output.fileHandleForReading, writing: input.fileHandleForWriting)
        try await client.start()
    }

    override func tearDown() {
        server.terminate()
        try? FileManager.default.removeItem(at: folder)
    }

    func testCopyListRenameRemove() async throws {
        let root = try await client.realPath(folder.path)
        XCTAssertEqual(SFTPClient.parent(of: root + "/a"), root)
        XCTAssertEqual(SFTPClient.parent(of: "/a"), "/")

        let original = Data((0..<700_001).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let local = folder.appendingPathComponent("local.bin")
        try original.write(to: local)
        try await client.makeDirectory(root + "/dir")
        var sent = 0
        let counter = NSLock()
        try await client.upload(local, to: root + "/dir/up.bin", permissions: 0o640) { n in counter.lock(); sent += n; counter.unlock() }
        XCTAssertEqual(sent, original.count)

        let entries = try await client.list(root + "/dir")
        XCTAssertEqual(entries.map(\.name), ["up.bin"])
        XCTAssertEqual(entries.first?.size, UInt64(original.count))
        XCTAssertEqual(entries.first?.permissionsText, "-rw-r-----")
        let top = try await client.list(root)
        XCTAssertEqual(top.first { $0.name == "dir" }?.isDirectory, true)
        XCTAssertEqual(top.first { $0.name == "dir" }?.permissionsText.first, "d")

        let back = folder.appendingPathComponent("back.bin")
        try await client.download(root + "/dir/up.bin", to: back)
        XCTAssertEqual(try Data(contentsOf: back), original)

        try await client.rename(root + "/dir/up.bin", to: root + "/dir/renamed.bin")
        let missing = try await client.existing(root + "/dir/up.bin")
        XCTAssertNil(missing)
        do {
            try await client.download(root + "/nothing", to: folder.appendingPathComponent("x"))
            XCTFail("no error")
        } catch let error as SFTPError {
            XCTAssertEqual(error.code, SFTPError.noSuchFile)
        }

        try await client.makeDirectory(root + "/dir/inner")
        try await client.upload(local, to: root + "/dir/inner/a.bin")
        try await client.removeTree(root + "/dir")
        let gone = try await client.existing(root + "/dir")
        XCTAssertNil(gone)
    }

    func testCancelledDownloadStops() async throws {
        let local = folder.appendingPathComponent("big.bin")
        try Data(count: 3_000_000).write(to: local)
        do {
            try await client.download(local.path, to: folder.appendingPathComponent("copy.bin"), isCancelled: { true })
            XCTFail("not cancelled")
        } catch is CancellationError {}
        // The connection still works afterwards.
        let entries = try await client.list(folder.path)
        XCTAssertTrue(entries.contains { $0.name == "big.bin" })
    }

    func testKeepBothNames() {
        let taken: Set<String> = ["a 2.txt"]
        XCTAssertEqual(keepBothName("a.txt") { taken.contains($0) }, "a 3.txt")
        XCTAssertEqual(keepBothName("folder") { _ in false }, "folder 2")
        XCTAssertEqual(keepBothName(".env") { _ in false }, ".env 2")
        XCTAssertEqual(keepBothName("x.tar.gz") { _ in false }, "x.tar 2.gz")
    }

    /// A new folder in a folder whose name has spaces: a file of the same name inside it does not exist yet.
    func testSameNamedChildInFolderWithSpaces() async throws {
        let root = try await client.realPath(folder.path)
        let target = SFTPClient.join(root + "/untitled folder 2", "AdGuardHome")
        try await client.makeDirectory(root + "/untitled folder 2")
        let before = try await client.existing(target)
        XCTAssertNil(before)
        try await client.makeDirectory(target)
        let child = try await client.existing(SFTPClient.join(target, "AdGuardHome"))
        XCTAssertNil(child)
        let made = try await client.existing(target)
        XCTAssertEqual(made?.isDirectory, true)
    }
}
