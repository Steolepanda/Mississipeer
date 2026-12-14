#if os(macOS)
import Darwin
import Foundation
import PeerSyncKit

/// Syncs with an iPhone or iPad over a USB cable, with no network (DEC-0037).
///
/// iPhone and iPad run Syncthing in the app and listen on TCP port 22000 (the
/// engine's default; iOS starts it with port probing off). macOS's `usbmuxd`
/// can open a TCP connection to a port on a trusted device over the cable. For
/// each attached device this bridge listens on a loopback port and forwards every
/// connection to the device's port 22000, then gives that loopback address to the
/// helper's own daemon as an extra address for the device. The daemon dials it,
/// and Syncthing's usual TLS and device-ID checks run end to end through the
/// tunnel, so the cable adds a path without adding trust.
///
/// Only the helper that supervises the daemon runs a bridge. It never touches a
/// standalone Syncthing (DEC-0004): it writes only to the daemon it was handed.
actor USBCableBridge {
    /// iOS Syncthing's listening port. The Go bridge loads its configuration with
    /// port probing skipped, so a new iOS configuration always says `default`,
    /// which is TCP 22000.
    static let deviceSyncPort: UInt16 = 22000

    typealias Identify = @Sendable (_ host: String, _ port: Int) async -> String?

    private let socketPath: String
    private let devicePort: UInt16
    private let retryDelay: TimeInterval
    private let identify: Identify
    private let thunderboltBridgeIsUp: @Sendable () -> Bool
    private var listener: USBMuxListener?
    private var forwarders: [Int: USBCableForwarder] = [:]
    /// USB serial number → the Syncthing device ID last verified through it.
    private var identities: [String: String] = [:]
    /// True until a pass has confirmed no device carries cable state. Starts true
    /// so addresses and restrictions left by an earlier helper run are removed.
    private var mayHaveCableState = true

    init(
        socketPath: String = USBMuxProtocol.socketPath,
        devicePort: UInt16 = USBCableBridge.deviceSyncPort,
        retryDelay: TimeInterval = 5,
        identify: @escaping Identify = { await CableIdentityProbe.deviceID(host: $0, port: $1) },
        thunderboltBridgeIsUp: @escaping @Sendable () -> Bool = { ThunderboltBridgeInterface.isUp() }
    ) {
        self.socketPath = socketPath
        self.devicePort = devicePort
        self.retryDelay = retryDelay
        self.identify = identify
        self.thunderboltBridgeIsUp = thunderboltBridgeIsUp
    }

    /// Starts watching for cabled devices. Calling it again does nothing.
    func start() {
        guard listener == nil else { return }
        let (stream, continuation) = AsyncStream<USBMuxListener.Event>.makeStream()
        let listener = USBMuxListener(socketPath: socketPath, retryDelay: retryDelay, events: continuation)
        self.listener = listener
        listener.start()
        Task { [weak self] in
            for await event in stream {
                guard let self else { return }
                await self.handle(event)
            }
        }
    }

    func stop() {
        listener?.stop()
        listener = nil
        for forwarder in forwarders.values { forwarder.close() }
        forwarders.removeAll()
    }

    func routes() -> [USBCableRoute] {
        forwarders.values
            .map { USBCableRoute(serialNumber: $0.serialNumber, localPort: $0.localPort) }
            .sorted { $0.localPort < $1.localPort }
    }

    /// Gives every verified cable priority over every other network, and lifts
    /// that when the cable goes. Called from the helper's supervision loop; with
    /// no cable and nothing to clean up it makes no REST call.
    func reconcile(rest: any ShareEnrollmentREST) async {
        let current = routes()
        let bridgeUp = thunderboltBridgeIsUp()
        guard !current.isEmpty || bridgeUp || mayHaveCableState else { return }
        do {
            let status = try await Self.object(rest, "rest/system/status")
            guard let localID = status["myID"] as? String else { return }
            let devices = try await Self.array(rest, "rest/config/devices").compactMap { raw -> USBCableConfiguredDevice? in
                guard let id = raw["deviceID"] as? String else { return nil }
                return USBCableConfiguredDevice(
                    deviceID: id,
                    addresses: raw["addresses"] as? [String] ?? [],
                    allowedNetworks: raw["allowedNetworks"] as? [String] ?? [],
                    paused: raw["paused"] as? Bool ?? false
                )
            }
            let connections = (try await Self.object(rest, "rest/system/connections")["connections"] as? [String: [String: Any]]) ?? [:]
            let live = connections.compactMapValues { entry -> String? in
                entry["connected"] as? Bool == true ? entry["address"] as? String : nil
            }
            let remoteIDs = Set(devices.map(\.deviceID)).subtracting([localID])

            var links: [CableLink] = []
            for route in current {
                let address = CablePlanner.usbAddress(port: route.localPort)
                let connectedHere = live.first { CablePlanner.loopbackPort(of: $0.value) == route.localPort }?.key
                if let connectedHere {
                    identities[route.serialNumber] = connectedHere
                } else {
                    identities[route.serialNumber] = await identify(CablePlanner.loopbackHost, route.localPort)
                }
                if let id = identities[route.serialNumber], remoteIDs.contains(id) {
                    links.append(CableLink(deviceID: id, kind: .usb, address: address))
                }
            }
            if bridgeUp {
                links += try await thunderboltLinks(rest: rest, devices: devices, remoteIDs: remoteIDs, live: live)
            }

            let plans = CablePlanner.plan(links: links, devices: devices, localDeviceID: localID, connections: live)
            for plan in plans where SyncthingDeviceIDValidator.isValid(plan.deviceID) {
                let path = "rest/config/devices/\(plan.deviceID)"
                var patch: [String: Any] = [:]
                if let addresses = plan.addresses { patch["addresses"] = addresses }
                if let allowed = plan.allowedNetworks { patch["allowedNetworks"] = allowed }
                if !patch.isEmpty {
                    try await rest.send(path, query: [], method: "PATCH", body: Self.json(patch))
                }
                if plan.bounce {
                    // Pausing closes the device's connections; resuming makes the
                    // daemon dial it at once, now only over the allowed networks.
                    try await rest.send(path, query: [], method: "PATCH", body: Self.json(["paused": true]))
                    try await rest.send(path, query: [], method: "PATCH", body: Self.json(["paused": false]))
                }
            }
            mayHaveCableState = !links.isEmpty
        } catch {
            // The daemon may be starting or restarting; the next pass retries.
            mayHaveCableState = true
        }
    }

    /// Macs reachable over Thunderbolt Bridge: a 169.254 address the daemon
    /// discovered (or already dials) for the device, verified by a probe unless the
    /// device is already connected over it.
    private func thunderboltLinks(
        rest: any ShareEnrollmentREST,
        devices: [USBCableConfiguredDevice],
        remoteIDs: Set<String>,
        live: [String: String]
    ) async throws -> [CableLink] {
        let discovery = (try? await Self.object(rest, "rest/system/discovery")) ?? [:]
        var links: [CableLink] = []
        for device in devices where remoteIDs.contains(device.deviceID) {
            let discovered = (discovery[device.deviceID] as? [String: Any])?["addresses"] as? [String] ?? []
            let candidates = (device.addresses + discovered).filter { address in
                address.hasPrefix("tcp://") && CablePlanner.host(of: address).map(CablePlanner.isLinkLocalIPv4) == true
            }
            if let address = live[device.deviceID], let host = CablePlanner.host(of: address),
               CablePlanner.isLinkLocalIPv4(host) {
                // Already connected over the bridge. The live port may be the peer's
                // outgoing port, so only a known listening address is kept.
                let known = Array(Set(candidates)).sorted().first { CablePlanner.host(of: $0) == host }
                links.append(CableLink(deviceID: device.deviceID, kind: .thunderboltBridge, address: known))
                continue
            }
            for candidate in Array(Set(candidates)).sorted() {
                guard let host = CablePlanner.host(of: candidate),
                      let colon = candidate.lastIndex(of: ":"),
                      let port = Int(candidate[candidate.index(after: colon)...]) else { continue }
                if await identify(host, port) == device.deviceID {
                    links.append(CableLink(deviceID: device.deviceID, kind: .thunderboltBridge, address: "tcp://\(host):\(port)"))
                    break
                }
            }
        }
        return links
    }

    private func handle(_ event: USBMuxListener.Event) {
        switch event {
        case let .attached(muxID, serialNumber):
            guard forwarders[muxID] == nil else { return }
            if let forwarder = try? USBCableForwarder(
                muxID: muxID,
                serialNumber: serialNumber,
                socketPath: socketPath,
                devicePort: devicePort
            ) {
                forwarders[muxID] = forwarder
            }
        case let .detached(muxID):
            forwarders.removeValue(forKey: muxID)?.close()
        case .lost:
            // usbmuxd re-announces every attached device to a new listener.
            for forwarder in forwarders.values { forwarder.close() }
            forwarders.removeAll()
        }
    }

    private static func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private static func object(_ rest: any ShareEnrollmentREST, _ path: String) async throws -> [String: Any] {
        let data = try await rest.get(path, query: [])
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    private static func array(_ rest: any ShareEnrollmentREST, _ path: String) async throws -> [[String: Any]] {
        let data = try await rest.get(path, query: [])
        return (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
    }
}

/// Holds one `Listen` connection to usbmuxd on its own thread and reports USB
/// devices coming and going, reconnecting if usbmuxd restarts.
final class USBMuxListener: @unchecked Sendable {
    enum Event: Sendable {
        case attached(muxID: Int, serialNumber: String)
        case detached(muxID: Int)
        case lost
    }

    private let socketPath: String
    private let retryDelay: TimeInterval
    private let events: AsyncStream<Event>.Continuation
    /// Guards `stopped` and `currentFD`: `stop()` runs on the caller's thread
    /// while the loop blocks in `read` on its own.
    private let lock = NSLock()
    private var stopped = false
    private var currentFD: Int32 = -1

    init(socketPath: String, retryDelay: TimeInterval, events: AsyncStream<Event>.Continuation) {
        self.socketPath = socketPath
        self.retryDelay = retryDelay
        self.events = events
    }

    func start() {
        Thread.detachNewThread { [self] in run() }
    }

    func stop() {
        lock.withLock {
            stopped = true
            if currentFD >= 0 { Darwin.shutdown(currentFD, SHUT_RDWR) }
        }
        events.finish()
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    private func run() {
        while !isStopped {
            if let fd = try? USBMuxSocket.connect(path: socketPath) {
                let registered = lock.withLock { () -> Bool in
                    guard !stopped else { return false }
                    currentFD = fd
                    return true
                }
                if registered { listen(on: fd) }
                lock.withLock { currentFD = -1 }
                Darwin.close(fd)
                events.yield(.lost)
            }
            guard !isStopped else { return }
            Thread.sleep(forTimeInterval: retryDelay)
        }
    }

    private func listen(on fd: Int32) {
        guard USBMuxSocket.writeAll(fd, USBMuxProtocol.listenRequest(tag: 1)) else { return }
        var reader = USBMuxFrameReader()
        var buffer = [UInt8](repeating: 0, count: 4096)
        var acknowledged = false
        while !isStopped {
            let count = USBMuxSocket.read(fd, &buffer)
            guard count > 0 else { return }
            reader.append(Data(buffer[0..<count]))
            do {
                while let message = try reader.next() {
                    switch message {
                    case let .result(number):
                        guard number == 0 else { return }
                        acknowledged = true
                    case let .attached(muxID, serial, connectionType) where acknowledged && connectionType == "USB":
                        events.yield(.attached(muxID: muxID, serialNumber: serial))
                    case let .detached(muxID) where acknowledged:
                        events.yield(.detached(muxID: muxID))
                    default:
                        break
                    }
                }
            } catch {
                return
            }
        }
    }
}

/// One cabled device: a loopback listener whose connections are each forwarded
/// to the device's sync port through a new usbmuxd `Connect`.
final class USBCableForwarder: @unchecked Sendable {
    let muxID: Int
    let serialNumber: String
    let localPort: Int

    private let socketPath: String
    private let devicePort: UInt16
    private let listenFD: Int32
    private let acceptSource: DispatchSourceRead
    /// Guards `openFDs` and `closed`; pipes run on their own threads.
    private let lock = NSLock()
    private var openFDs: Set<Int32> = []
    private var closed = false

    init(muxID: Int, serialNumber: String, socketPath: String, devicePort: UInt16) throws {
        self.muxID = muxID
        self.serialNumber = serialNumber
        self.socketPath = socketPath
        self.devicePort = devicePort
        let (fd, port) = try USBMuxSocket.listenOnLoopback()
        listenFD = fd
        localPort = port
        acceptSource = DispatchSource.makeReadSource(
            fileDescriptor: fd,
            queue: DispatchQueue(label: "Mississipeer.USBCableForwarder.\(port)")
        )
        acceptSource.setEventHandler { [weak self] in self?.acceptPending() }
        acceptSource.setCancelHandler { Darwin.close(fd) }
        acceptSource.resume()
    }

    deinit { close() }

    /// Stops listening and ends every forwarded connection.
    func close() {
        let toShut: Set<Int32>? = lock.withLock {
            guard !closed else { return nil }
            closed = true
            return openFDs
        }
        guard let toShut else { return }
        acceptSource.cancel()
        for fd in toShut { Darwin.shutdown(fd, SHUT_RDWR) }
    }

    private func acceptPending() {
        while true {
            let client = Darwin.accept(listenFD, nil, nil)
            guard client >= 0 else { return }
            USBMuxSocket.prepare(client, blocking: true)
            let accepted = lock.withLock { () -> Bool in
                guard !closed else { return false }
                openFDs.insert(client)
                return true
            }
            guard accepted else {
                Darwin.close(client)
                return
            }
            Thread.detachNewThread { [self] in forward(client) }
        }
    }

    private func forward(_ client: Int32) {
        guard let device = try? USBMuxSocket.connectToDevice(
            socketPath: socketPath,
            muxID: muxID,
            port: devicePort
        ) else {
            finish([client])
            return
        }
        let registered = lock.withLock { () -> Bool in
            guard !closed else { return false }
            openFDs.insert(device)
            return true
        }
        guard registered else {
            Darwin.close(device)
            finish([client])
            return
        }
        USBCablePipe(client, device) { [weak self] in
            // Close even if this forwarder is gone, so no descriptor leaks.
            self?.forget([client, device])
            Darwin.close(client)
            Darwin.close(device)
        }.run()
    }

    private func finish(_ fds: [Int32]) {
        forget(fds)
        for fd in fds { Darwin.close(fd) }
    }

    private func forget(_ fds: [Int32]) {
        lock.withLock { for fd in fds { openFDs.remove(fd) } }
    }
}

/// Copies bytes both ways between two connected sockets until either side ends,
/// then shuts both down and reports once.
private final class USBCablePipe: @unchecked Sendable {
    private let first: Int32
    private let second: Int32
    private let onClose: @Sendable () -> Void
    private let lock = NSLock()
    private var running = 2

    init(_ first: Int32, _ second: Int32, onClose: @escaping @Sendable () -> Void) {
        self.first = first
        self.second = second
        self.onClose = onClose
    }

    func run() {
        Thread.detachNewThread { [self] in pump(from: first, to: second) }
        Thread.detachNewThread { [self] in pump(from: second, to: first) }
    }

    private func pump(from source: Int32, to destination: Int32) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = USBMuxSocket.read(source, &buffer)
            guard count > 0, USBMuxSocket.writeAll(destination, buffer, count: count) else { break }
        }
        Darwin.shutdown(first, SHUT_RDWR)
        Darwin.shutdown(second, SHUT_RDWR)
        let last = lock.withLock { () -> Bool in
            running -= 1
            return running == 0
        }
        if last { onClose() }
    }
}

/// Blocking POSIX socket helpers. Every socket gets `SO_NOSIGPIPE`, so a peer
/// that hangs up makes a write fail instead of killing the helper.
enum USBMuxSocket {
    enum SocketError: Error { case create, connect, bind, refused }

    static func connect(path: String) throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.create }
        prepare(fd, blocking: true)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else {
            Darwin.close(fd)
            throw SocketError.connect
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            Darwin.close(fd)
            throw SocketError.connect
        }
        return fd
    }

    /// Opens a TCP stream to `port` on the device. On success the returned socket
    /// carries the raw stream; usbmuxd's reply frame has been consumed.
    static func connectToDevice(socketPath: String, muxID: Int, port: UInt16) throws -> Int32 {
        let fd = try connect(path: socketPath)
        guard writeAll(fd, USBMuxProtocol.connectRequest(muxID: muxID, port: port, tag: 2)) else {
            Darwin.close(fd)
            throw SocketError.connect
        }
        // Read exactly one frame so no tunnelled byte is swallowed.
        guard let header = readExactly(fd, USBMuxProtocol.headerLength) else {
            Darwin.close(fd)
            throw SocketError.connect
        }
        var reader = USBMuxFrameReader()
        reader.append(header)
        let length = header.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard length >= USBMuxProtocol.headerLength, length <= USBMuxProtocol.maximumFrameLength,
              let body = readExactly(fd, length - USBMuxProtocol.headerLength) else {
            Darwin.close(fd)
            throw SocketError.connect
        }
        reader.append(body)
        guard case .result(0)? = try? reader.next() else {
            Darwin.close(fd)
            throw SocketError.refused
        }
        return fd
    }

    /// A non-blocking listener on 127.0.0.1 with a port the system picks.
    static func listenOnLoopback() throws -> (fd: Int32, port: Int) {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.create }
        prepare(fd, blocking: false)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: inet_addr(CablePlanner.loopbackHost))
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, length) }
        }
        guard bound == 0, Darwin.listen(fd, 8) == 0 else {
            Darwin.close(fd)
            throw SocketError.bind
        }
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard named == 0 else {
            Darwin.close(fd)
            throw SocketError.bind
        }
        return (fd, Int(UInt16(bigEndian: address.sin_port)))
    }

    static func prepare(_ fd: Int32, blocking: Bool) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, blocking ? flags & ~O_NONBLOCK : flags | O_NONBLOCK)
    }

    static func read(_ fd: Int32, _ buffer: inout [UInt8]) -> Int {
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            return count
        }
    }

    static func readExactly(_ fd: Int32, _ length: Int) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: max(1, min(length, 4096)))
        while data.count < length {
            let wanted = min(buffer.count, length - data.count)
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, wanted) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return nil }
            data.append(contentsOf: buffer[0..<count])
        }
        return data
    }

    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        let bytes = [UInt8](data)
        return writeAll(fd, bytes, count: bytes.count)
    }

    static func writeAll(_ fd: Int32, _ bytes: [UInt8], count: Int) -> Bool {
        var offset = 0
        while offset < count {
            let written = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + offset, count - offset) }
            if written < 0 && errno == EINTR { continue }
            guard written > 0 else { return false }
            offset += written
        }
        return true
    }
}
#endif
