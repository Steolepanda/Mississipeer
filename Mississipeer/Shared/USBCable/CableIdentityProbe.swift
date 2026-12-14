#if os(macOS)
import Darwin
import Foundation

/// Learns which Syncthing device answers at an address over a cable (DEC-0037).
///
/// It runs `TLS13CertificateProbe` over a TCP socket: the peer's certificate,
/// checked against its CertificateVerify signature, gives the device ID the way
/// Syncthing derives it. No session is established and no data is exchanged. The
/// result only decides which device a cable belongs to; the real connection still
/// goes through Syncthing's own check.
enum CableIdentityProbe {
    /// Connect, read and write timeout for one probe.
    static let timeout: TimeInterval = 5

    static func deviceID(host: String, port: Int) async -> String? {
        await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(returning: blockingDeviceID(host: host, port: port))
            }
        }
    }

    static func blockingDeviceID(host: String, port: Int) -> String? {
        guard let socket = TCPProbeSocket(host: host, port: port, timeout: timeout) else { return nil }
        defer { socket.close() }
        guard let certificate = try? TLS13CertificateProbe().peerCertificate(over: socket) else { return nil }
        return SyncthingDeviceIDDerivation.deviceID(certificateDER: certificate)
    }
}

/// An IPv4 TCP socket with connect, read and write timeouts.
final class TCPProbeSocket: TLSProbeTransport {
    private let fd: Int32

    init?(host: String, port: Int, timeout: TimeInterval) {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(clamping: port).bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return nil }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        USBMuxSocket.prepare(fd, blocking: false)
        let started = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if started != 0 {
            var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            var failure: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard errno == EINPROGRESS,
                  poll(&descriptor, 1, Int32(timeout * 1000)) == 1,
                  getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &length) == 0, failure == 0 else {
                Darwin.close(fd)
                return nil
            }
        }
        USBMuxSocket.prepare(fd, blocking: true)
        var interval = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &interval, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &interval, socklen_t(MemoryLayout<timeval>.size))
        self.fd = fd
    }

    func write(_ bytes: [UInt8]) throws {
        guard USBMuxSocket.writeAll(fd, bytes, count: bytes.count) else { throw POSIXError(.EPIPE) }
    }

    func read(exactly count: Int) throws -> [UInt8] {
        guard let data = USBMuxSocket.readExactly(fd, count) else { throw POSIXError(.ETIMEDOUT) }
        return [UInt8](data)
    }

    func close() {
        Darwin.close(fd)
    }
}

/// Whether this Mac has a Thunderbolt Bridge network up: a `bridge` interface with
/// a self-assigned 169.254.x.x address, which macOS creates when another Mac is
/// attached by a Thunderbolt or USB4 cable.
enum ThunderboltBridgeInterface {
    static func isUp() -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return false }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0,
                  String(cString: entry.pointee.ifa_name).hasPrefix("bridge"),
                  let address = entry.pointee.ifa_addr,
                  address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let ipv4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let bytes = withUnsafeBytes(of: ipv4) { Array($0) }
            if bytes[0] == 169 && bytes[1] == 254 { return true }
        }
        return false
    }
}
#endif
