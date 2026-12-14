import CryptoKit
import Darwin
import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

/// DEC-0037: sync over a USB cable through usbmuxd.
final class USBCableBridgeTests: XCTestCase {
    private let local = "IEQH746-YNG7BYZ-3A4ROGU-BBBAYNV-3BO47OW-OO5SB2Y-GLSHV3M-TS7ZC6Z"
    private let phone = "DFFXKTQ-NCK3ZXJ-4RCBX5U-Y3KLPOA-BLULIXL-42XWX42-KZ5P7R7-W55W57S"
    private let mac = "PIX6EA6-QOM66ZQ-JOJYAEK-CTBR6YQ-3Z4IXGC-I7NQ3T6-2YW2OVB-RKUGNRJ"

    func testFixtureDeviceIDsAreValid() {
        for id in [local, phone, mac] { XCTAssertTrue(SyncthingDeviceIDValidator.isValid(id), id) }
    }

    // MARK: - Codec

    func testListenFrameHasLittleEndianHeaderAndPlistBody() throws {
        let frame = USBMuxProtocol.listenRequest(tag: 9)
        let words = (0..<4).map { index in
            frame.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)) }
        }
        XCTAssertEqual(Int(words[0]), frame.count)
        XCTAssertEqual(words[1], 1)
        XCTAssertEqual(words[2], 8)
        XCTAssertEqual(words[3], 9)
        let body = try XCTUnwrap(PropertyListSerialization.propertyList(from: frame.dropFirst(16), format: nil) as? [String: Any])
        XCTAssertEqual(body["MessageType"] as? String, "Listen")
    }

    func testConnectSendsThePortInNetworkByteOrder() throws {
        let frame = USBMuxProtocol.connectRequest(muxID: 4, port: 22000, tag: 2)
        let body = try XCTUnwrap(PropertyListSerialization.propertyList(from: frame.dropFirst(16), format: nil) as? [String: Any])
        XCTAssertEqual(body["MessageType"] as? String, "Connect")
        XCTAssertEqual(body["DeviceID"] as? Int, 4)
        XCTAssertEqual(body["PortNumber"] as? Int, 0xF055)
    }

    func testReaderDecodesMessagesSplitAcrossReads() throws {
        var stream = Data()
        stream.append(USBMuxProtocol.frame(payload: ["MessageType": "Result", "Number": 0], tag: 1))
        stream.append(USBMuxProtocol.frame(payload: [
            "MessageType": "Attached", "DeviceID": 3,
            "Properties": ["ConnectionType": "USB", "SerialNumber": "00008101-ABC", "DeviceID": 3]
        ], tag: 0))
        stream.append(USBMuxProtocol.frame(payload: ["MessageType": "Paired", "DeviceID": 3], tag: 0))
        stream.append(USBMuxProtocol.frame(payload: ["MessageType": "Detached", "DeviceID": 3], tag: 0))

        var reader = USBMuxFrameReader()
        var messages: [USBMuxProtocol.Message] = []
        for byte in stream {
            reader.append(Data([byte]))
            while let message = try reader.next() { messages.append(message) }
        }
        XCTAssertEqual(messages, [
            .result(number: 0),
            .attached(muxID: 3, serialNumber: "00008101-ABC", connectionType: "USB"),
            .other("Paired"),
            .detached(muxID: 3)
        ])
    }

    func testReaderRefusesOversizedAndForeignFrames() {
        var huge = USBMuxFrameReader()
        var header = Data()
        for word in [UInt32(USBMuxProtocol.maximumFrameLength + 1), 1, 8, 0] {
            withUnsafeBytes(of: word.littleEndian) { header.append(contentsOf: $0) }
        }
        huge.append(header)
        XCTAssertThrowsError(try huge.next()) { XCTAssertEqual($0 as? USBMuxProtocol.DecodingError, .frameTooLarge) }

        var foreign = USBMuxFrameReader()
        foreign.append(Data("GET / HTTP/1.1\r\nHost: x\r\n\r\n".utf8))
        XCTAssertThrowsError(try foreign.next()) { XCTAssertEqual($0 as? USBMuxProtocol.DecodingError, .badHeader) }
    }

    // MARK: - Cable priority planner

    private func usbLink(_ id: String, port: Int = 50123) -> CableLink {
        CableLink(deviceID: id, kind: .usb, address: CablePlanner.usbAddress(port: port))
    }

    func testVerifiedCableRestrictsTheDeviceAndDropsItsWiFiConnection() {
        let plans = CablePlanner.plan(
            links: [usbLink(phone)],
            devices: [
                USBCableConfiguredDevice(deviceID: local, addresses: ["dynamic"]),
                USBCableConfiguredDevice(deviceID: phone, addresses: ["dynamic"]),
                USBCableConfiguredDevice(deviceID: mac, addresses: ["dynamic"])
            ],
            localDeviceID: local,
            connections: [phone: "172.20.10.1:22000", mac: "192.168.1.4:22000"]
        )
        XCTAssertEqual(plans, [CableDevicePlan(
            deviceID: phone,
            addresses: ["dynamic", "tcp://127.0.0.1:50123"],
            allowedNetworks: ["127.0.0.0/8"],
            bounce: true
        )])
    }

    func testCableConnectionInPlaceNeedsNothing() {
        XCTAssertTrue(CablePlanner.plan(
            links: [usbLink(phone)],
            devices: [USBCableConfiguredDevice(
                deviceID: phone, addresses: ["dynamic", "tcp://127.0.0.1:50123"], allowedNetworks: ["127.0.0.0/8"]
            )],
            localDeviceID: local,
            connections: [phone: "127.0.0.1:50123"]
        ).isEmpty)
    }

    func testRestrictedButNotYetConnectedDoesNotBounceEveryPass() {
        XCTAssertTrue(CablePlanner.plan(
            links: [usbLink(phone)],
            devices: [USBCableConfiguredDevice(
                deviceID: phone, addresses: ["dynamic", "tcp://127.0.0.1:50123"], allowedNetworks: ["127.0.0.0/8"]
            )],
            localDeviceID: local,
            connections: [:]
        ).isEmpty)
    }

    func testAWiFiConnectionThatSlipsInIsDroppedAgain() {
        let plans = CablePlanner.plan(
            links: [usbLink(phone)],
            devices: [USBCableConfiguredDevice(
                deviceID: phone, addresses: ["dynamic", "tcp://127.0.0.1:50123"], allowedNetworks: ["127.0.0.0/8"]
            )],
            localDeviceID: local,
            connections: [phone: "192.168.1.9:22000"]
        )
        XCTAssertEqual(plans, [CableDevicePlan(deviceID: phone, addresses: nil, allowedNetworks: nil, bounce: true)])
    }

    func testUnpluggingLiftsTheRestrictionAndDialsAtOnce() {
        let plans = CablePlanner.plan(
            links: [],
            devices: [USBCableConfiguredDevice(
                deviceID: phone, addresses: ["tcp://127.0.0.1:50123"], allowedNetworks: ["127.0.0.0/8"]
            )],
            localDeviceID: local,
            connections: [:]
        )
        XCTAssertEqual(plans, [CableDevicePlan(deviceID: phone, addresses: ["dynamic"], allowedNetworks: [], bounce: true)])
    }

    func testPausedDeviceIsNeverResumed() {
        let plans = CablePlanner.plan(
            links: [usbLink(phone)],
            devices: [USBCableConfiguredDevice(deviceID: phone, addresses: ["dynamic"], paused: true)],
            localDeviceID: local,
            connections: [:]
        )
        XCTAssertEqual(plans.map(\.bounce), [false])
    }

    func testSomeoneElsesNetworkRestrictionIsLeftAlone() {
        let plans = CablePlanner.plan(
            links: [usbLink(phone)],
            devices: [USBCableConfiguredDevice(deviceID: phone, addresses: ["dynamic"], allowedNetworks: ["10.0.0.0/8"])],
            localDeviceID: local,
            connections: [phone: "10.0.0.5:22000"]
        )
        XCTAssertTrue(plans.isEmpty)
    }

    func testThunderboltBridgeRestrictsToLinkLocal() {
        let link = CableLink(deviceID: mac, kind: .thunderboltBridge, address: "tcp://169.254.10.2:22001")
        let plans = CablePlanner.plan(
            links: [link],
            devices: [USBCableConfiguredDevice(deviceID: mac, addresses: ["dynamic"])],
            localDeviceID: local,
            connections: [mac: "192.168.1.4:22001"]
        )
        XCTAssertEqual(plans, [CableDevicePlan(
            deviceID: mac,
            addresses: ["dynamic", "tcp://169.254.10.2:22001"],
            allowedNetworks: ["169.254.0.0/16"],
            bounce: true
        )])
    }

    func testDeviceIDDerivationMatchesSyncthing() {
        let id = SyncthingDeviceIDDerivation.deviceID(certificateDER: Data("mississipeer-test-certificate".utf8))
        XCTAssertEqual(id, "2JHFZD7-GXDBO6B-74OVBDX-KVP5VKY-SYVVGER-3YADY56-UMSTCRX-L5UMSQC")
        XCTAssertTrue(SyncthingDeviceIDValidator.isValid(id))
    }

    // MARK: - TLS 1.3 identity probe

    func testClientHelloOffersOnlyWhatTheProbeCanRead() throws {
        let hello = TLS13CertificateProbe(random: Array(repeating: 1, count: 32), sessionID: Array(repeating: 2, count: 32)).clientHello()
        XCTAssertEqual(hello[0], 0x01)
        XCTAssertEqual(Int(hello[1]) << 16 | Int(hello[2]) << 8 | Int(hello[3]), hello.count - 4)
        let text = hello.map { String(format: "%02x", $0) }.joined()
        XCTAssertTrue(text.contains("0004130113030100"), "AES-128-GCM and ChaCha20 only")
        XCTAssertTrue(text.contains("002b0003020304"), "TLS 1.3 only")
        XCTAssertTrue(text.contains("000d00080006080704030503"), "Ed25519 and ECDSA")
        XCTAssertTrue(text.contains(Data("bep/1.0".utf8).map { String(format: "%02x", $0) }.joined()))
    }

    func testServerHelloParsingAndRetryRefusal() throws {
        func serverHello(random: [UInt8], suite: [UInt8]) -> [UInt8] {
            let key = [UInt8](repeating: 7, count: 32)
            var ext: [UInt8] = [0x00, 0x2B, 0x00, 0x02, 0x03, 0x04]
            ext += [0x00, 0x33, 0x00, 0x24, 0x00, 0x1D, 0x00, 0x20] + key
            var body: [UInt8] = [0x03, 0x03] + random + [0x00] + suite + [0x00]
            body += TLS13CertificateProbe.u16(ext.count) + ext
            return [0x02] + TLS13CertificateProbe.u24(body.count) + body
        }
        let parsed = try TLS13CertificateProbe.parseServerHello(serverHello(random: Array(repeating: 9, count: 32), suite: [0x13, 0x03]))
        XCTAssertEqual(parsed, .init(suite: 0x1303, keyShare: Array(repeating: 7, count: 32)))
        let retry: [UInt8] = [
            0xCF, 0x21, 0xAD, 0x74, 0xE5, 0x9A, 0x61, 0x11, 0xBE, 0x1D, 0x8C, 0x02, 0x1E, 0x65, 0xB8, 0x91,
            0xC2, 0xA2, 0x11, 0x16, 0x7A, 0xBB, 0x8C, 0x5E, 0x07, 0x9E, 0x09, 0xE2, 0xC8, 0xA8, 0x33, 0x9C
        ]
        XCTAssertThrowsError(try TLS13CertificateProbe.parseServerHello(serverHello(random: retry, suite: [0x13, 0x01])))
        XCTAssertThrowsError(try TLS13CertificateProbe.parseServerHello(serverHello(random: Array(repeating: 9, count: 32), suite: [0x13, 0x02])))
    }

    func testPeerKeySkipsTheSignatureAlgorithmOID() throws {
        let signing = Curve25519.Signing.PrivateKey()
        let ed25519OID: [UInt8] = [0x06, 0x03, 0x2B, 0x65, 0x70]
        // Signature AlgorithmIdentifier first, then filler, then the SubjectPublicKeyInfo.
        var der: [UInt8] = [0x30, 0x05] + ed25519OID + Array(repeating: 0x41, count: 40)
        der += [0x30, 0x2A, 0x30, 0x05] + ed25519OID + [0x03, 0x21, 0x00] + [UInt8](signing.publicKey.rawRepresentation)
        guard case let .ed25519(key) = try TLS13CertificateProbe.PeerKey(certificateDER: Data(der)) else {
            return XCTFail("expected an Ed25519 key")
        }
        XCTAssertEqual(key.rawRepresentation, signing.publicKey.rawRepresentation)
        XCTAssertThrowsError(try TLS13CertificateProbe.PeerKey(certificateDER: Data([0x30, 0x00])))
    }

    func testRecordDecryptionUsesSequenceNonceAndHeader() throws {
        for suite: UInt16 in [0x1301, 0x1303] {
            let keys = TLS13CertificateProbe.serverHandshakeKeys(
                sharedSecret: Array(repeating: 3, count: 32),
                transcriptHash: TLS13CertificateProbe.sha256([1, 2, 3]),
                suite: suite
            )
            XCTAssertEqual(keys.key.count, suite == 0x1303 ? 32 : 16)
            XCTAssertEqual(keys.iv.count, 12)
            let inner: [UInt8] = [0x08, 0x00, 0x00, 0x00, 0x16, 0x00, 0x00] // message, content type, padding
            var nonce = keys.iv
            nonce[11] ^= 5
            let header: [UInt8] = [0x17, 0x03, 0x03] + TLS13CertificateProbe.u16(inner.count + 16)
            let sealed: [UInt8]
            if suite == 0x1303 {
                let box = try ChaChaPoly.seal(inner, using: SymmetricKey(data: keys.key), nonce: ChaChaPoly.Nonce(data: nonce), authenticating: header)
                sealed = [UInt8](box.ciphertext + box.tag)
            } else {
                let box = try AES.GCM.seal(inner, using: SymmetricKey(data: keys.key), nonce: AES.GCM.Nonce(data: nonce), authenticating: header)
                sealed = [UInt8](box.ciphertext + box.tag)
            }
            XCTAssertEqual(try TLS13CertificateProbe.decrypt(sealed, header: header, keys: keys, suite: suite, sequence: 5),
                           [0x08, 0x00, 0x00, 0x00, 0x16])
            XCTAssertThrowsError(try TLS13CertificateProbe.decrypt(sealed, header: header, keys: keys, suite: suite, sequence: 4))
        }
    }

    func testHandshakeMessagesReassembleAcrossRecords() throws {
        var buffer = TLS13CertificateProbe.HandshakeBuffer()
        buffer.append([0x08, 0x00, 0x00])
        XCTAssertNil(try buffer.next())
        buffer.append([0x02, 0xAA, 0xBB, 0x0B, 0x00, 0x00, 0x00])
        XCTAssertEqual(try buffer.next(), [0x08, 0x00, 0x00, 0x02, 0xAA, 0xBB])
        XCTAssertEqual(try buffer.next(), [0x0B, 0x00, 0x00, 0x00])
        XCTAssertNil(try buffer.next())
    }

    // MARK: - Connection icon

    func testConnectionsAreClassifiedForTheIcon() {
        XCTAssertEqual(PeerTransport.classify(address: "127.0.0.1:64134", type: "tcp-client", isLocal: true), .cable)
        XCTAssertEqual(PeerTransport.classify(address: "169.254.3.4:22001", type: "tcp-server", isLocal: true), .cable)
        XCTAssertEqual(PeerTransport.classify(address: "172.20.10.1:22000", type: "tcp-client", isLocal: true), .localNetwork)
        XCTAssertEqual(PeerTransport.classify(address: "192.168.1.4:22000", type: "quic-client", isLocal: true), .localNetwork)
        XCTAssertEqual(PeerTransport.classify(address: "81.2.3.4:22000", type: "tcp-client", isLocal: false), .internet)
        XCTAssertEqual(PeerTransport.classify(address: "51.15.62.88:22067", type: "relay-client", isLocal: false), .internet)
        XCTAssertEqual(PeerTransport.cable.symbol, "cable.connector.horizontal")
        XCTAssertEqual(PeerTransport.localNetwork.symbol, "wifi")
    }

    func testFolderCountsKeepOnlyItsOwnOnlinePeersTransports() {
        let counts = SyncFolderPeerCounts(
            sharedWith: [local, phone, mac],
            localDeviceID: local,
            connections: [phone: .cable, "OTHER": .internet]
        )
        XCTAssertEqual(counts.total, 2)
        XCTAssertEqual(counts.online, 1)
        XCTAssertEqual(counts.transports, [.cable])
        XCTAssertTrue(SyncFolderPeerCounts(sharedWith: [mac], localDeviceID: local, connections: [:]).transports.isEmpty)
    }

    func testIconTextNamesEveryTransport() {
        XCTAssertEqual(PeerTransportBadge.text(for: []), "Not connected")
        XCTAssertEqual(PeerTransportBadge.text(for: [.cable]), "Connected by cable")
        XCTAssertEqual(PeerTransportBadge.text(for: [.internet, .cable]), "Connected by cable and the internet")
        XCTAssertEqual(PeerTransportBadge.text(for: [.internet, .localNetwork, .cable]),
                       "Connected by cable, Wi-Fi or local network and the internet")
    }

    func testLockedPrivateFoldersDoNotShowTheirConnection() {
        func folder(_ name: String, isPrivate: Bool, transport: PeerTransport) -> SyncFolder {
            var folder = SyncFolder(
                id: UUID(), syncthingFolderID: name, libraryID: UUID(), name: name,
                localURL: URL(fileURLWithPath: "/tmp/\(name)", isDirectory: true), mode: .sendOnly,
                health: .healthy, progress: 1, totalBytes: 0, totalItems: 0, sharedWithDeviceIDs: [],
                conflictCount: 0, isPaused: false, isRemoteOnly: false, isPrivate: isPrivate
            )
            folder.peerCounts = SyncFolderPeerCounts(sharedWith: [phone], localDeviceID: local, connections: [phone: transport])
            return folder
        }
        var snapshot = SyncSnapshot.disabled
        snapshot.folders = [folder("Open", isPrivate: false, transport: .localNetwork), folder("Secret", isPrivate: true, transport: .cable)]
        XCTAssertEqual(snapshot.connectionTransports, [.localNetwork, .cable])
        XCTAssertEqual(snapshot.hidingPrivateFolders().connectionTransports, [.localNetwork])
    }

    func testTransportLabelNamesTheCable() {
        XCTAssertEqual(CablePlanner.cableTransportLabel(address: "127.0.0.1:50124"), "USB cable")
        XCTAssertEqual(CablePlanner.cableTransportLabel(address: "[::1]:61000"), "USB cable")
        XCTAssertEqual(CablePlanner.cableTransportLabel(address: "169.254.3.4:22001"), "Thunderbolt Bridge")
        XCTAssertNil(CablePlanner.cableTransportLabel(address: "192.168.1.4:22000"))
        XCTAssertNil(CablePlanner.cableTransportLabel(address: "relay://1.2.3.4:22067"))
        XCTAssertNil(CablePlanner.cableTransportLabel(address: nil))

        var device = PairedDevice(
            id: UUID(), name: "iPhone", role: .fullLibrary, platform: .iOS, syncthingDeviceID: phone,
            publicKey: nil, publicKeyFingerprint: nil, capabilities: [], trustState: .trusted,
            connectionState: .online, lastSeen: nil, hostedBytes: 0
        )
        device.connectionType = "tcp-client"
        device.isLocalConnection = true
        XCTAssertEqual(device.connectionTransportLabel, "Local network · TCP")
        device.cableTransport = "USB cable"
        XCTAssertEqual(device.connectionTransportLabel, "USB cable")
    }

    #if os(macOS)
    // MARK: - Bridge against a fake usbmuxd

    func testBridgeForwardsThroughUSBMuxAndPublishesTheRoute() async throws {
        let socketPath = "/tmp/mpusb-\(UUID().uuidString.prefix(8)).sock"
        let mux = try FakeUSBMux(path: socketPath, muxID: 7, serial: "SERIAL-1", expectedPort: 22000)
        defer { mux.stop() }
        let phoneID = phone
        let bridge = USBCableBridge(
            socketPath: socketPath,
            retryDelay: 0.1,
            identify: { host, _ in host == "127.0.0.1" ? phoneID : nil },
            thunderboltBridgeIsUp: { false }
        )
        await bridge.start()
        defer { Task { await bridge.stop() } }

        var routes: [USBCableRoute] = []
        for _ in 0..<100 where routes.isEmpty {
            routes = await bridge.routes()
            if routes.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        }
        let route = try XCTUnwrap(routes.first)
        XCTAssertEqual(route.serialNumber, "SERIAL-1")

        // Bytes written to the loopback port come back from the "device" side.
        let reply = try await Task.detached { try Self.roundTrip(port: route.localPort, payload: "hello over usb") }.value
        XCTAssertEqual(reply, "device:hello over usb")

        let rest = RecordingREST(
            status: ["myID": local],
            devices: [
                ["deviceID": local, "addresses": ["dynamic"]],
                ["deviceID": phone, "addresses": ["dynamic"]],
                ["deviceID": mac, "addresses": ["dynamic", "tcp://127.0.0.1:1"]]
            ],
            connections: ["connections": [phone: ["connected": true, "address": "172.20.10.1:22000"]]]
        )
        await bridge.reconcile(rest: rest)
        let address = "tcp://127.0.0.1:\(route.localPort)"
        XCTAssertEqual(rest.patches(), [
            Patch(device: phone, body: ["addresses": ["dynamic", address], "allowedNetworks": ["127.0.0.0/8"]]),
            Patch(device: phone, body: ["paused": true]),
            Patch(device: phone, body: ["paused": false]),
            Patch(device: mac, body: ["addresses": ["dynamic"]])
        ])

        // Unplugging removes the route and, on the next pass, the restriction.
        mux.detach()
        for _ in 0..<100 where !(await bridge.routes()).isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        let routesAfterUnplug = await bridge.routes()
        XCTAssertTrue(routesAfterUnplug.isEmpty)
        let unplugged = RecordingREST(
            status: ["myID": local],
            devices: [["deviceID": phone, "addresses": ["dynamic", address], "allowedNetworks": ["127.0.0.0/8"]]],
            connections: ["connections": [:]]
        )
        await bridge.reconcile(rest: unplugged)
        XCTAssertEqual(unplugged.patches(), [
            Patch(device: phone, body: ["addresses": ["dynamic"], "allowedNetworks": []]),
            Patch(device: phone, body: ["paused": true]),
            Patch(device: phone, body: ["paused": false])
        ])

        // With nothing attached and nothing left to clean up, a pass makes no call.
        let idle = RecordingREST(status: [:], devices: [], connections: [:])
        await bridge.reconcile(rest: idle)
        XCTAssertEqual(idle.gets(), 0)
    }

    private static func roundTrip(port: Int, payload: String) throws -> String {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { throw POSIXError(.ECONNREFUSED) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        guard USBMuxSocket.writeAll(fd, Data(payload.utf8)) else { throw POSIXError(.EPIPE) }
        let expected = "device:".utf8.count + payload.utf8.count
        guard let data = USBMuxSocket.readExactly(fd, expected) else { throw POSIXError(.ETIMEDOUT) }
        return String(decoding: data, as: UTF8.self)
    }
    #endif
}

#if os(macOS)
/// A stand-in for usbmuxd: answers `Listen` with one attached USB device, and
/// `Connect` by echoing every byte back prefixed with "device:".
private final class FakeUSBMux: @unchecked Sendable {
    private let path: String
    private let muxID: Int
    private let serial: String
    private let expectedPort: UInt16
    private let listenFD: Int32
    private let lock = NSLock()
    private var listenClient: Int32 = -1
    private var clients: [Int32] = []
    private var stopped = false

    init(path: String, muxID: Int, serial: String, expectedPort: UInt16) throws {
        self.path = path
        self.muxID = muxID
        self.serial = serial
        self.expectedPort = expectedPort
        unlink(path)
        listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(listenFD, 8) == 0 else { throw POSIXError(.EADDRINUSE) }
        Thread.detachNewThread { [self] in acceptLoop() }
    }

    func detach() {
        let fd = lock.withLock { listenClient }
        guard fd >= 0 else { return }
        _ = USBMuxSocket.writeAll(fd, USBMuxProtocol.frame(payload: ["MessageType": "Detached", "DeviceID": muxID], tag: 0))
    }

    func stop() {
        let all = lock.withLock { () -> [Int32] in
            stopped = true
            return clients
        }
        for fd in all { shutdown(fd, SHUT_RDWR) }
        shutdown(listenFD, SHUT_RDWR)
        close(listenFD)
        unlink(path)
    }

    private func acceptLoop() {
        while true {
            let client = accept(listenFD, nil, nil)
            guard client >= 0 else { return }
            USBMuxSocket.prepare(client, blocking: true)
            let keep = lock.withLock { () -> Bool in
                guard !stopped else { return false }
                clients.append(client)
                return true
            }
            guard keep else { close(client); return }
            Thread.detachNewThread { [self] in serve(client) }
        }
    }

    private func serve(_ fd: Int32) {
        guard let header = USBMuxSocket.readExactly(fd, 16) else { return }
        let length = header.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard let body = USBMuxSocket.readExactly(fd, length - 16),
              let request = try? PropertyListSerialization.propertyList(from: body, format: nil) as? [String: Any] else { return }
        let ok = USBMuxProtocol.frame(payload: ["MessageType": "Result", "Number": 0], tag: 1)
        switch request["MessageType"] as? String {
        case "Listen":
            lock.withLock { listenClient = fd }
            _ = USBMuxSocket.writeAll(fd, ok)
            _ = USBMuxSocket.writeAll(fd, USBMuxProtocol.frame(payload: [
                "MessageType": "Attached", "DeviceID": muxID,
                "Properties": ["ConnectionType": "USB", "SerialNumber": serial, "DeviceID": muxID]
            ], tag: 0))
            var sink = [UInt8](repeating: 0, count: 256)
            while USBMuxSocket.read(fd, &sink) > 0 {}
        case "Connect":
            guard request["DeviceID"] as? Int == muxID,
                  request["PortNumber"] as? Int == Int(expectedPort.byteSwapped) else {
                _ = USBMuxSocket.writeAll(fd, USBMuxProtocol.frame(payload: ["MessageType": "Result", "Number": 3], tag: 2))
                return
            }
            _ = USBMuxSocket.writeAll(fd, ok)
            var buffer = [UInt8](repeating: 0, count: 4096)
            var first = true
            while true {
                let count = USBMuxSocket.read(fd, &buffer)
                guard count > 0 else { return }
                if first { _ = USBMuxSocket.writeAll(fd, Data("device:".utf8)); first = false }
                _ = USBMuxSocket.writeAll(fd, buffer, count: count)
            }
        default:
            return
        }
    }
}
#endif

private struct Patch: Equatable {
    var device: String
    var body: NSDictionary
    init(device: String, body: [String: Any]) {
        self.device = device
        self.body = body as NSDictionary
    }
}

private final class RecordingREST: ShareEnrollmentREST, @unchecked Sendable {
    private let responses: [String: Any]
    private let lock = NSLock()
    private var recorded: [Patch] = []
    private var getCount = 0

    init(status: [String: Any], devices: [[String: Any]], connections: [String: Any]) {
        responses = [
            "rest/system/status": status,
            "rest/config/devices": devices,
            "rest/system/connections": connections
        ]
    }

    func patches() -> [Patch] { lock.withLock { recorded } }
    func gets() -> Int { lock.withLock { getCount } }

    func get(_ path: String, query: [URLQueryItem]) async throws -> Data {
        lock.withLock { getCount += 1 }
        guard let value = responses[path] else { throw URLError(.badURL) }
        return try JSONSerialization.data(withJSONObject: value)
    }

    func send(_ path: String, query: [URLQueryItem], method: String, body: Data?) async throws {
        guard method == "PATCH", path.hasPrefix("rest/config/devices/"), let body,
              let object = try JSONSerialization.jsonObject(with: body) as? [String: Any] else { throw URLError(.badURL) }
        let id = String(path.dropFirst("rest/config/devices/".count))
        lock.withLock { recorded.append(Patch(device: id, body: object)) }
    }
}
