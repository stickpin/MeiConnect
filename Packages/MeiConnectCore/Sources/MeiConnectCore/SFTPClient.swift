import Darwin
import Foundation

/// A file or folder on the server.
public struct SFTPEntry: Hashable, Sendable, Identifiable {
    public var name: String
    public var path: String
    public var size: UInt64?
    public var modified: Date?
    /// Unix mode bits, file type included.
    public var permissions: UInt32?
    /// A folder, or a link to one.
    public var isDirectory: Bool
    public var isLink: Bool

    public var id: String { path }

    public init(name: String, path: String, size: UInt64? = nil, modified: Date? = nil, permissions: UInt32? = nil,
                isDirectory: Bool = false, isLink: Bool = false) {
        self.name = name
        self.path = path
        self.size = size
        self.modified = modified
        self.permissions = permissions
        self.isDirectory = isDirectory
        self.isLink = isLink
    }

    public var isHidden: Bool { name.hasPrefix(".") }

    /// Such as `drwxr-xr-x`.
    public var permissionsText: String {
        guard let mode = permissions else { return "" }
        let kind: Character
        switch mode & SFTPAttributes.typeMask {
        case SFTPAttributes.directory: kind = "d"
        case SFTPAttributes.link: kind = "l"
        default: kind = "-"
        }
        var text = String(kind)
        let letters: [Character] = ["r", "w", "x"]
        for shift in stride(from: 6, through: 0, by: -3) {
            for (index, letter) in letters.enumerated() {
                text.append(mode >> UInt32(shift + 2 - index) & 1 == 1 ? letter : "-")
            }
        }
        return text
    }
}

/// What the server tells about a file.
public struct SFTPAttributes: Hashable, Sendable {
    public var size: UInt64?
    public var permissions: UInt32?
    public var modified: Date?

    static let typeMask: UInt32 = 0o170000
    static let directory: UInt32 = 0o040000
    static let link: UInt32 = 0o120000

    public var isDirectory: Bool { permissions.map { $0 & Self.typeMask == Self.directory } ?? false }
    public var isLink: Bool { permissions.map { $0 & Self.typeMask == Self.link } ?? false }
}

/// A refusal or failure reported by the server, or a broken connection.
public struct SFTPError: Error, Equatable, LocalizedError, Sendable {
    public var code: UInt32
    public var message: String

    public static let noSuchFile: UInt32 = 2
    public static let permissionDenied: UInt32 = 3
    /// Not an SFTP status: the connection ended.
    public static let connectionLost: UInt32 = 1000

    public init(code: UInt32, message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? {
        switch code {
        case Self.noSuchFile: return "No such file or folder."
        case Self.permissionDenied: return "Permission denied."
        case Self.connectionLost: return message.isEmpty ? "The connection to the server ended." : message
        default: return message.isEmpty ? "The server reported an error (\(code))." : message
        }
    }
}

/// A client for SFTP version 3, the version OpenSSH speaks, over the pipes of an
/// `ssh -s host sftp` process (or of `sftp-server` itself).
///
/// Requests may overlap: each one waits for the reply with its own id, so a listing can
/// run while a file is being copied.
public final class SFTPClient: @unchecked Sendable {
    private let readFD: Int32
    private let writeFD: Int32
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var nextID: UInt32 = 1
    private var outstanding: Set<UInt32> = []
    private var waiting: [UInt32: CheckedContinuation<Reply, Error>] = [:]
    private var arrived: [UInt32: Reply] = [:]
    private var versionWaiter: CheckedContinuation<UInt32, Error>?
    private var closedError: SFTPError?

    /// Called once, on a background thread, when the connection ends.
    public var onClose: (@Sendable () -> Void)?

    /// How much one read or write request carries, and how many may be on their way.
    static let chunk = 32_768
    static let window = 64

    struct Reply {
        var type: UInt8
        var body: Data
    }

    enum Kind {
        static let initialize: UInt8 = 1, version: UInt8 = 2, open: UInt8 = 3, close: UInt8 = 4, read: UInt8 = 5,
                   write: UInt8 = 6, lstat: UInt8 = 7, opendir: UInt8 = 11, readdir: UInt8 = 12,
                   remove: UInt8 = 13, mkdir: UInt8 = 14, rmdir: UInt8 = 15, realpath: UInt8 = 16, stat: UInt8 = 17,
                   rename: UInt8 = 18
        static let status: UInt8 = 101, handle: UInt8 = 102, data: UInt8 = 103, name: UInt8 = 104, attrs: UInt8 = 105
    }

    /// - Parameters:
    ///   - reading: what the server writes, such as the process's standard output.
    ///   - writing: where requests go, such as its standard input.
    public init(reading: FileHandle, writing: FileHandle) {
        readFD = reading.fileDescriptor
        writeFD = writing.fileDescriptor
        // A server that is gone must not end MeiConnect with SIGPIPE.
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
    }

    /// Says hello to the server. Throws when the connection ends first.
    public func start() async throws {
        let thread = Thread { [self] in readLoop() }
        thread.name = "SFTP reader"
        thread.start()
        let version: UInt32 = try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let closedError {
                lock.unlock()
                return continuation.resume(throwing: closedError)
            }
            versionWaiter = continuation
            lock.unlock()
            var packet = Packet()
            packet.u8(Kind.initialize)
            packet.u32(3)
            do {
                try send(packet)
            } catch {
                lock.lock()
                let waiter = versionWaiter
                versionWaiter = nil
                lock.unlock()
                waiter?.resume(throwing: error)
            }
        }
        if version < 3 { throw SFTPError(code: 4, message: "The server speaks SFTP version \(version), which is too old.") }
    }

    // MARK: - Files and folders

    /// The absolute form of a path; "." is the home folder.
    public func realPath(_ path: String) async throws -> String {
        let reply = try await request(Kind.realpath) { $0.string(path) }
        var reader = try expect(reply, Kind.name)
        guard try reader.u32() > 0 else { throw SFTPError(code: 4, message: "The server did not resolve \(path).") }
        return try reader.string()
    }

    /// Follows links.
    public func stat(_ path: String) async throws -> SFTPAttributes {
        let reply = try await request(Kind.stat) { $0.string(path) }
        var reader = try expect(reply, Kind.attrs)
        return try reader.attributes()
    }

    /// Does not follow links.
    public func lstat(_ path: String) async throws -> SFTPAttributes {
        let reply = try await request(Kind.lstat) { $0.string(path) }
        var reader = try expect(reply, Kind.attrs)
        return try reader.attributes()
    }

    /// The attributes, or nil when nothing has that name.
    public func existing(_ path: String) async throws -> SFTPAttributes? {
        do {
            return try await lstat(path)
        } catch let error as SFTPError where error.code == SFTPError.noSuchFile {
            return nil
        }
    }

    /// The folder's contents, without "." and "..". Links to folders count as folders.
    public func list(_ path: String) async throws -> [SFTPEntry] {
        let handle = try await openHandle(Kind.opendir) { $0.string(path) }
        var entries: [SFTPEntry] = []
        do {
            while true {
                let reply = try await request(Kind.readdir) { $0.data(handle) }
                if reply.type == Kind.status, try Self.status(reply) == 1 { break } // end of folder
                var reader = try expect(reply, Kind.name)
                let count = try reader.u32()
                for _ in 0..<count {
                    let name = try reader.string()
                    _ = try reader.string() // the long form, as ls -l shows it
                    let attributes = try reader.attributes()
                    guard name != ".", name != ".." else { continue }
                    entries.append(SFTPEntry(name: name, path: Self.join(path, name), size: attributes.size,
                                             modified: attributes.modified, permissions: attributes.permissions,
                                             isDirectory: attributes.isDirectory, isLink: attributes.isLink))
                }
            }
        } catch {
            try? await closeHandle(handle)
            throw error
        }
        try await closeHandle(handle)
        for index in entries.indices where entries[index].isLink {
            if let target = try? await stat(entries[index].path) {
                entries[index].isDirectory = target.isDirectory
                if !target.isDirectory { entries[index].size = target.size }
            }
        }
        return entries
    }

    public func makeDirectory(_ path: String) async throws {
        try expectOK(await request(Kind.mkdir) { $0.string(path); $0.u32(0) })
    }

    public func removeFile(_ path: String) async throws {
        try expectOK(await request(Kind.remove) { $0.string(path) })
    }

    public func removeDirectory(_ path: String) async throws {
        try expectOK(await request(Kind.rmdir) { $0.string(path) })
    }

    /// Fails when something already has the new name.
    public func rename(_ path: String, to newPath: String) async throws {
        try expectOK(await request(Kind.rename) { $0.string(path); $0.string(newPath) })
    }

    /// Removes a file, a link, or a folder with everything in it.
    public func removeTree(_ path: String) async throws {
        let attributes = try await lstat(path)
        guard attributes.isDirectory else { return try await removeFile(path) }
        for entry in try await list(path) {
            if entry.isDirectory, !entry.isLink {
                try await removeTree(entry.path)
            } else {
                try await removeFile(entry.path)
            }
        }
        try await removeDirectory(path)
    }

    // MARK: - Copying

    /// Copies a server file into a local file, which is created or replaced.
    /// - Parameters:
    ///   - progress: called with the number of bytes that just arrived.
    ///   - isCancelled: checked between chunks; a cancelled copy throws `CancellationError`.
    public func download(_ path: String, to url: URL, progress: @escaping @Sendable (Int) -> Void = { _ in },
                         isCancelled: @escaping @Sendable () -> Bool = { false }) async throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        let handle = try await openHandle(Kind.open) { $0.string(path); $0.u32(1); $0.u32(0) } // read
        do {
            var queue: [(id: UInt32, offset: UInt64, length: Int)] = []
            var next: UInt64 = 0
            var atEnd = false
            while true {
                while !atEnd, queue.count < Self.window {
                    let offset = next
                    queue.append((try sendRequest(Kind.read) { $0.data(handle); $0.u64(offset); $0.u32(UInt32(Self.chunk)) },
                                  offset, Self.chunk))
                    next += UInt64(Self.chunk)
                }
                guard !queue.isEmpty else { break }
                let part = queue.removeFirst()
                let reply = try await reply(part.id)
                if isCancelled() { throw CancellationError() }
                if reply.type == Kind.status, try Self.status(reply) == 1 {
                    atEnd = true
                    continue
                }
                var reader = try expect(reply, Kind.data)
                let data = try reader.data()
                try file.seek(toOffset: part.offset)
                try file.write(contentsOf: data)
                progress(data.count)
                // The server may send less than asked for without being at the end: ask for the rest first.
                if !data.isEmpty, data.count < part.length {
                    let offset = part.offset + UInt64(data.count), length = part.length - data.count
                    queue.insert((try sendRequest(Kind.read) { $0.data(handle); $0.u64(offset); $0.u32(UInt32(length)) },
                                  offset, length), at: 0)
                }
            }
        } catch {
            try? await closeHandle(handle)
            throw error
        }
        try await closeHandle(handle)
    }

    /// Copies a local file to the server, replacing what has that name.
    /// - Parameter permissions: for a new file, such as 0o644.
    public func upload(_ url: URL, to path: String, permissions: UInt32 = 0o644,
                       progress: @escaping @Sendable (Int) -> Void = { _ in },
                       isCancelled: @escaping @Sendable () -> Bool = { false }) async throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        // Write, create, truncate; with the permissions for a new file.
        let handle = try await openHandle(Kind.open) {
            $0.string(path); $0.u32(0x02 | 0x08 | 0x10); $0.u32(0x04); $0.u32(permissions & 0o7777)
        }
        do {
            var queue: [UInt32] = []
            var offset: UInt64 = 0
            var atEnd = false
            while true {
                while !atEnd, queue.count < Self.window {
                    let data = try file.read(upToCount: Self.chunk) ?? Data()
                    if data.isEmpty {
                        atEnd = true
                        break
                    }
                    let at = offset
                    queue.append(try sendRequest(Kind.write) { $0.data(handle); $0.u64(at); $0.data(data) })
                    offset += UInt64(data.count)
                    progress(data.count)
                }
                guard !queue.isEmpty else { break }
                try expectOK(await reply(queue.removeFirst()))
                if isCancelled() { throw CancellationError() }
            }
        } catch {
            try? await closeHandle(handle)
            throw error
        }
        try await closeHandle(handle)
    }

    // MARK: - Requests

    private func openHandle(_ kind: UInt8, _ fill: (inout Packet) -> Void) async throws -> Data {
        var reader = try expect(await request(kind, fill), Kind.handle)
        return try reader.data()
    }

    private func closeHandle(_ handle: Data) async throws {
        try expectOK(await request(Kind.close) { $0.data(handle) })
    }

    private func request(_ kind: UInt8, _ fill: (inout Packet) -> Void) async throws -> Reply {
        try await reply(sendRequest(kind, fill))
    }

    /// Sends a request without waiting; `reply(_:)` gets the answer.
    private func sendRequest(_ kind: UInt8, _ fill: (inout Packet) -> Void) throws -> UInt32 {
        lock.lock()
        if let closedError {
            lock.unlock()
            throw closedError
        }
        let id = nextID
        nextID &+= 1
        outstanding.insert(id)
        lock.unlock()
        var packet = Packet()
        packet.u8(kind)
        packet.u32(id)
        fill(&packet)
        do {
            try send(packet)
        } catch {
            lock.lock()
            outstanding.remove(id)
            lock.unlock()
            throw error
        }
        return id
    }

    private func reply(_ id: UInt32) async throws -> Reply {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let reply = arrived.removeValue(forKey: id) {
                outstanding.remove(id)
                lock.unlock()
                return continuation.resume(returning: reply)
            }
            if let closedError {
                outstanding.remove(id)
                lock.unlock()
                return continuation.resume(throwing: closedError)
            }
            waiting[id] = continuation
            lock.unlock()
        }
    }

    private func send(_ packet: Packet) throws {
        var bytes = Data()
        var length = UInt32(packet.bytes.count).bigEndian
        bytes.append(Data(bytes: &length, count: 4))
        bytes.append(packet.bytes)
        writeLock.lock()
        defer { writeLock.unlock() }
        try bytes.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let count = Darwin.write(writeFD, buffer.baseAddress! + sent, buffer.count - sent)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw SFTPError(code: SFTPError.connectionLost, message: "")
                }
                sent += count
            }
        }
    }

    private func readLoop() {
        while let length = readExactly(4).map({ $0.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }),
              length > 0, length < 1 << 24, let body = readExactly(Int(length)) {
            let type = body[body.startIndex]
            if type == Kind.version {
                var reader = Reader(body.dropFirst())
                let version = (try? reader.u32()) ?? 0
                lock.lock()
                let waiter = versionWaiter
                versionWaiter = nil
                lock.unlock()
                waiter?.resume(returning: version)
                continue
            }
            guard body.count >= 5 else { break }
            let id = body.dropFirst().prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            let reply = Reply(type: type, body: Data(body.dropFirst(5)))
            lock.lock()
            if let continuation = waiting.removeValue(forKey: id) {
                outstanding.remove(id)
                lock.unlock()
                continuation.resume(returning: reply)
            } else {
                if outstanding.contains(id) { arrived[id] = reply }
                lock.unlock()
            }
        }
        let error = SFTPError(code: SFTPError.connectionLost, message: "")
        lock.lock()
        closedError = error
        let continuations = Array(waiting.values)
        waiting = [:]
        let waiter = versionWaiter
        versionWaiter = nil
        lock.unlock()
        continuations.forEach { $0.resume(throwing: error) }
        waiter?.resume(throwing: error)
        onClose?()
    }

    private func readExactly(_ count: Int) -> Data? {
        var data = Data(count: count)
        var got = 0
        let ok = data.withUnsafeMutableBytes { buffer -> Bool in
            while got < count {
                let n = Darwin.read(readFD, buffer.baseAddress! + got, count - got)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { return false }
                got += n
            }
            return true
        }
        return ok ? data : nil
    }

    // MARK: - Replies

    private func expect(_ reply: Reply, _ type: UInt8) throws -> Reader {
        if reply.type == type { return Reader(reply.body) }
        if reply.type == Kind.status { try Self.throwStatus(reply) }
        throw SFTPError(code: 4, message: "The server sent an unexpected reply.")
    }

    private func expectOK(_ reply: Reply) throws {
        guard reply.type == Kind.status else { throw SFTPError(code: 4, message: "The server sent an unexpected reply.") }
        if try Self.status(reply) != 0 { try Self.throwStatus(reply) }
    }

    private static func status(_ reply: Reply) throws -> UInt32 {
        var reader = Reader(reply.body)
        return try reader.u32()
    }

    private static func throwStatus(_ reply: Reply) throws -> Never {
        var reader = Reader(reply.body)
        let code = try reader.u32()
        let message = (try? reader.string()) ?? ""
        throw SFTPError(code: code, message: message)
    }

    /// A path inside a folder.
    public static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    /// The folder that holds a path; "/" for the top.
    public static func parent(of path: String) -> String {
        guard let slash = path.dropLast(path.count > 1 && path.hasSuffix("/") ? 1 : 0).lastIndex(of: "/") else { return "/" }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }
}

/// "name 2.txt", "name 3.txt", … the first that `isTaken` lets through, like Finder's "Keep Both".
public func keepBothName(_ name: String, isTaken: (String) -> Bool) -> String {
    let ext = (name as NSString).pathExtension
    let isDotFile = name.hasPrefix(".") && !name.dropFirst().contains(".")
    let stem = ext.isEmpty || isDotFile ? name : (name as NSString).deletingPathExtension
    var number = 2
    while true {
        let candidate = ext.isEmpty || isDotFile ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
        if !isTaken(candidate) { return candidate }
        number += 1
    }
}

struct Packet {
    var bytes = Data()

    mutating func u8(_ value: UInt8) { bytes.append(value) }

    mutating func u32(_ value: UInt32) {
        var big = value.bigEndian
        bytes.append(Data(bytes: &big, count: 4))
    }

    mutating func u64(_ value: UInt64) {
        var big = value.bigEndian
        bytes.append(Data(bytes: &big, count: 8))
    }

    mutating func data(_ value: Data) {
        u32(UInt32(value.count))
        bytes.append(value)
    }

    mutating func string(_ value: String) { data(Data(value.utf8)) }
}

struct Reader {
    private var bytes: Data

    init(_ bytes: Data) { self.bytes = Data(bytes) }

    private mutating func take(_ count: Int) throws -> Data {
        guard count >= 0, bytes.count >= count else { throw SFTPError(code: 4, message: "The server sent a damaged reply.") }
        let part = bytes.prefix(count)
        bytes = bytes.dropFirst(count)
        return Data(part)
    }

    mutating func u32() throws -> UInt32 { try take(4).reduce(0) { $0 << 8 | UInt32($1) } }
    mutating func u64() throws -> UInt64 { try take(8).reduce(0) { $0 << 8 | UInt64($1) } }
    mutating func data() throws -> Data { try take(Int(u32())) }
    /// File names are bytes; invalid UTF-8 is shown with replacement characters.
    mutating func string() throws -> String { String(decoding: try data(), as: UTF8.self) }

    mutating func attributes() throws -> SFTPAttributes {
        let flags = try u32()
        var attributes = SFTPAttributes()
        if flags & 0x1 != 0 { attributes.size = try u64() }
        if flags & 0x2 != 0 { _ = try u32(); _ = try u32() } // owner and group ids
        if flags & 0x4 != 0 { attributes.permissions = try u32() }
        if flags & 0x8 != 0 {
            _ = try u32() // access time
            attributes.modified = Date(timeIntervalSince1970: TimeInterval(try u32()))
        }
        if flags & 0x8000_0000 != 0 {
            for _ in 0..<(try u32()) { _ = try data(); _ = try data() }
        }
        return attributes
    }
}
