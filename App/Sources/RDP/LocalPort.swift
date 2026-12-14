import Darwin
import Foundation

/// Ports on 127.0.0.1 for helpers that forward a connection.
enum LocalPort {
    /// A port nothing uses right now, chosen by the system.
    static func free() -> Int? {
        bound(to: 0)
    }

    /// True once something listens on `port`. Tries to take the port rather than connecting
    /// to it, since a test connection would be forwarded all the way to the server.
    static func isTaken(_ port: Int) -> Bool {
        bound(to: port) == nil
    }

    private static func bound(to port: Int) -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        addr.sin_len = UInt8(length)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                guard Darwin.bind(fd, $0, length) == 0, getsockname(fd, $0, &length) == 0 else { return false }
                return true
            }
        } ? Int(UInt16(bigEndian: addr.sin_port)) : nil
    }
}
