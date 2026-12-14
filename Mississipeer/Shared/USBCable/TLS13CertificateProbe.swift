import CryptoKit
import Foundation

/// Just enough of a TLS 1.3 client (RFC 8446) to learn which certificate a
/// Syncthing peer holds, and that it holds its private key (DEC-0037).
///
/// Apple's TLS stack cannot be used: Syncthing certificates sign with Ed25519,
/// which it does not offer, so the peer refuses the handshake. This client sends
/// one ClientHello (X25519; AES-128-GCM or ChaCha20-Poly1305; Ed25519 or ECDSA
/// signatures; ALPN `bep/1.0`). It decrypts the server's handshake flight, checks
/// the CertificateVerify signature over the transcript against the certificate's
/// key, and stops. It never sends a certificate or Finished, so no session is
/// established and no data is exchanged.
struct TLS13CertificateProbe {
    enum ProbeError: Error, Equatable {
        case malformed
        case unsupported
        case alert(UInt8)
        case badRecord
        case badSignature
    }

    static let alpn = "bep/1.0"
    private static let maximumRecordLength = 16_384 + 256

    private let privateKey = Curve25519.KeyAgreement.PrivateKey()
    private let random: [UInt8]
    private let sessionID: [UInt8]

    init(random: [UInt8]? = nil, sessionID: [UInt8]? = nil) {
        self.random = random ?? (0..<32).map { _ in UInt8.random(in: 0...255) }
        self.sessionID = sessionID ?? (0..<32).map { _ in UInt8.random(in: 0...255) }
    }

    // MARK: ClientHello

    /// The ClientHello handshake message (without the record header).
    func clientHello() -> [UInt8] {
        var extensions: [UInt8] = []
        // supported_versions: TLS 1.3 only.
        extensions += Self.ext(0x002B, [0x02, 0x03, 0x04])
        // supported_groups: x25519.
        extensions += Self.ext(0x000A, [0x00, 0x02, 0x00, 0x1D])
        // signature_algorithms: ed25519, ecdsa_secp256r1_sha256, ecdsa_secp384r1_sha384.
        extensions += Self.ext(0x000D, [0x00, 0x06, 0x08, 0x07, 0x04, 0x03, 0x05, 0x03])
        // key_share: one x25519 share.
        let key = [UInt8](privateKey.publicKey.rawRepresentation)
        extensions += Self.ext(0x0033, Self.u16(4 + key.count) + [0x00, 0x1D] + Self.u16(key.count) + key)
        // application_layer_protocol_negotiation.
        let name = [UInt8](Self.alpn.utf8)
        extensions += Self.ext(0x0010, Self.u16(name.count + 1) + [UInt8(name.count)] + name)

        var body: [UInt8] = [0x03, 0x03] + random
        body += [UInt8(sessionID.count)] + sessionID
        // TLS_AES_128_GCM_SHA256, TLS_CHACHA20_POLY1305_SHA256.
        body += [0x00, 0x04, 0x13, 0x01, 0x13, 0x03]
        body += [0x01, 0x00]
        body += Self.u16(extensions.count) + extensions
        return [0x01] + Self.u24(body.count) + body
    }

    // MARK: Handshake

    /// Runs the handshake over `transport` and returns the peer's leaf
    /// certificate (DER) once its CertificateVerify signature checks out.
    func peerCertificate(over transport: any TLSProbeTransport) throws -> Data {
        let hello = clientHello()
        try transport.write([0x16, 0x03, 0x01] + Self.u16(hello.count) + hello)

        var transcript = hello
        var plaintext = HandshakeBuffer()
        var serverHello: [UInt8]?
        while serverHello == nil {
            let (type, body) = try readRecord(transport)
            switch type {
            case 0x16: plaintext.append(body)
            case 0x15: throw ProbeError.alert(body.count > 1 ? body[1] : 0)
            default: throw ProbeError.malformed
            }
            if let message = try plaintext.next() {
                guard message.first == 0x02 else { throw ProbeError.malformed }
                serverHello = message
            }
        }
        let parsed = try Self.parseServerHello(serverHello!)
        transcript += serverHello!

        let serverKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: parsed.keyShare)
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: serverKey).withUnsafeBytes { [UInt8]($0) }
        let keys = Self.serverHandshakeKeys(sharedSecret: shared, transcriptHash: Self.sha256(transcript), suite: parsed.suite)

        var decrypted = HandshakeBuffer()
        var sequence: UInt64 = 0
        var certificate: Data?
        var certificateKey: PeerKey?
        while true {
            let (type, body) = try readRecord(transport)
            if type == 0x14 { continue } // middlebox-compatibility ChangeCipherSpec
            if type == 0x15 { throw ProbeError.alert(body.count > 1 ? body[1] : 0) }
            guard type == 0x17 else { throw ProbeError.malformed }
            let header: [UInt8] = [0x17, 0x03, 0x03] + Self.u16(body.count)
            let inner = try Self.decrypt(body, header: header, keys: keys, suite: parsed.suite, sequence: sequence)
            sequence += 1
            guard let contentType = inner.last, contentType == 0x16 else {
                if inner.last == 0x15 { throw ProbeError.alert(inner.count > 2 ? inner[1] : 0) }
                throw ProbeError.malformed
            }
            decrypted.append(Array(inner.dropLast()))
            while let message = try decrypted.next() {
                switch message[0] {
                case 0x0B: // Certificate
                    let der = try Self.leafCertificate(message)
                    certificate = der
                    certificateKey = try PeerKey(certificateDER: der)
                    transcript += message
                case 0x0F: // CertificateVerify
                    guard let certificate, let certificateKey else { throw ProbeError.malformed }
                    try Self.checkCertificateVerify(message, transcriptHash: Self.sha256(transcript), key: certificateKey)
                    return certificate
                default: // EncryptedExtensions, CertificateRequest
                    transcript += message
                }
            }
        }
    }

    private func readRecord(_ transport: any TLSProbeTransport) throws -> (UInt8, [UInt8]) {
        let header = try transport.read(exactly: 5)
        let length = Int(header[3]) << 8 | Int(header[4])
        guard length > 0, length <= Self.maximumRecordLength else { throw ProbeError.malformed }
        return (header[0], try transport.read(exactly: length))
    }

    // MARK: Parsing

    struct ServerHello: Equatable {
        var suite: UInt16
        var keyShare: [UInt8]
    }

    static func parseServerHello(_ message: [UInt8]) throws -> ServerHello {
        var reader = ByteReader(message)
        guard try reader.u8() == 0x02 else { throw ProbeError.malformed }
        _ = try reader.u24()
        _ = try reader.bytes(2)
        let random = try reader.bytes(32)
        // A HelloRetryRequest carries this fixed random; x25519 is always offered,
        // so a retry means the peer is not a Syncthing this probe can read.
        if random == helloRetryRandom { throw ProbeError.unsupported }
        _ = try reader.bytes(Int(try reader.u8()))
        let suite = try reader.u16()
        guard suite == 0x1301 || suite == 0x1303 else { throw ProbeError.unsupported }
        _ = try reader.u8()
        var extensions = ByteReader(try reader.bytes(Int(try reader.u16())))
        var keyShare: [UInt8]?
        var isTLS13 = false
        while !extensions.isAtEnd {
            let type = try extensions.u16()
            var data = ByteReader(try extensions.bytes(Int(try extensions.u16())))
            switch type {
            case 0x002B: isTLS13 = try data.u16() == 0x0304
            case 0x0033:
                guard try data.u16() == 0x001D else { throw ProbeError.unsupported }
                keyShare = try data.bytes(Int(try data.u16()))
            default: break
            }
        }
        guard isTLS13, let keyShare, keyShare.count == 32 else { throw ProbeError.unsupported }
        return ServerHello(suite: suite, keyShare: keyShare)
    }

    static func leafCertificate(_ message: [UInt8]) throws -> Data {
        var reader = ByteReader(message)
        guard try reader.u8() == 0x0B else { throw ProbeError.malformed }
        _ = try reader.u24()
        _ = try reader.bytes(Int(try reader.u8())) // certificate_request_context
        var list = ByteReader(try reader.bytes(try reader.u24()))
        let der = try list.bytes(try list.u24())
        guard !der.isEmpty else { throw ProbeError.malformed }
        return Data(der)
    }

    private static func checkCertificateVerify(_ message: [UInt8], transcriptHash: [UInt8], key: PeerKey) throws {
        var reader = ByteReader(message)
        guard try reader.u8() == 0x0F else { throw ProbeError.malformed }
        _ = try reader.u24()
        let scheme = try reader.u16()
        let signature = Data(try reader.bytes(Int(try reader.u16())))
        let content = Data([UInt8](repeating: 0x20, count: 64) + Array("TLS 1.3, server CertificateVerify".utf8) + [0x00] + transcriptHash)
        let valid: Bool
        switch (scheme, key) {
        case let (0x0807, .ed25519(publicKey)):
            valid = publicKey.isValidSignature(signature, for: content)
        case let (0x0403, .p256(publicKey)):
            valid = (try? P256.Signing.ECDSASignature(derRepresentation: signature))
                .map { publicKey.isValidSignature($0, for: SHA256.hash(data: content)) } ?? false
        case let (0x0503, .p384(publicKey)):
            valid = (try? P384.Signing.ECDSASignature(derRepresentation: signature))
                .map { publicKey.isValidSignature($0, for: SHA384.hash(data: content)) } ?? false
        default:
            throw ProbeError.unsupported
        }
        guard valid else { throw ProbeError.badSignature }
    }

    /// The certificate's public key, found by its algorithm identifier in the
    /// SubjectPublicKeyInfo. Only the key types Syncthing generates are read.
    enum PeerKey {
        case ed25519(Curve25519.Signing.PublicKey)
        case p256(P256.Signing.PublicKey)
        case p384(P384.Signing.PublicKey)

        init(certificateDER: Data) throws {
            let der = [UInt8](certificateDER)
            if let key = Self.bitString(after: [0x06, 0x03, 0x2B, 0x65, 0x70], length: 32, in: der) {
                self = .ed25519(try Curve25519.Signing.PublicKey(rawRepresentation: key))
            } else if let key = Self.bitString(after: [0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07], length: 65, in: der) {
                self = .p256(try P256.Signing.PublicKey(x963Representation: key))
            } else if let key = Self.bitString(after: [0x06, 0x05, 0x2B, 0x81, 0x04, 0x00, 0x22], length: 97, in: der) {
                self = .p384(try P384.Signing.PublicKey(x963Representation: key))
            } else {
                throw ProbeError.unsupported
            }
        }

        /// The `BIT STRING` of `length` bytes (no unused bits) that directly follows
        /// an occurrence of `oid`. The same OID may also name the signature
        /// algorithm earlier in the certificate, so every occurrence is tried.
        private static func bitString(after oid: [UInt8], length: Int, in der: [UInt8]) -> [UInt8]? {
            let marker: [UInt8] = [0x03, UInt8(length + 1), 0x00]
            var from = 0
            while let oidIndex = index(of: oid, in: der, from: from) {
                let afterOID = oidIndex + oid.count
                if let start = index(of: marker, in: der, from: afterOID),
                   start - afterOID <= 4,
                   start + marker.count + length <= der.count {
                    return Array(der[(start + marker.count)..<(start + marker.count + length)])
                }
                from = oidIndex + 1
            }
            return nil
        }

        private static func index(of needle: [UInt8], in haystack: [UInt8], from: Int) -> Int? {
            guard needle.count <= haystack.count, from <= haystack.count - needle.count else { return nil }
            for index in from...(haystack.count - needle.count) where Array(haystack[index..<(index + needle.count)]) == needle {
                return index
            }
            return nil
        }
    }

    // MARK: Key schedule (SHA-256 suites)

    struct TrafficKeys: Equatable {
        var key: [UInt8]
        var iv: [UInt8]
    }

    static func serverHandshakeKeys(sharedSecret: [UInt8], transcriptHash: [UInt8], suite: UInt16) -> TrafficKeys {
        let zeros = [UInt8](repeating: 0, count: 32)
        let early = hkdfExtract(salt: zeros, inputKeyMaterial: zeros)
        let derived = expandLabel(early, "derived", context: sha256([]), length: 32)
        let handshake = hkdfExtract(salt: derived, inputKeyMaterial: sharedSecret)
        let traffic = expandLabel(handshake, "s hs traffic", context: transcriptHash, length: 32)
        return TrafficKeys(
            key: expandLabel(traffic, "key", context: [], length: suite == 0x1303 ? 32 : 16),
            iv: expandLabel(traffic, "iv", context: [], length: 12)
        )
    }

    static func hkdfExtract(salt: [UInt8], inputKeyMaterial: [UInt8]) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: inputKeyMaterial, using: SymmetricKey(data: salt)))
    }

    static func expandLabel(_ secret: [UInt8], _ label: String, context: [UInt8], length: Int) -> [UInt8] {
        let fullLabel = [UInt8](("tls13 " + label).utf8)
        let info = u16(length) + [UInt8(fullLabel.count)] + fullLabel + [UInt8(context.count)] + context
        var output: [UInt8] = []
        var previous: [UInt8] = []
        var counter: UInt8 = 1
        while output.count < length {
            previous = Array(HMAC<SHA256>.authenticationCode(for: previous + info + [counter], using: SymmetricKey(data: secret)))
            output += previous
            counter += 1
        }
        return Array(output.prefix(length))
    }

    static func decrypt(_ body: [UInt8], header: [UInt8], keys: TrafficKeys, suite: UInt16, sequence: UInt64) throws -> [UInt8] {
        guard body.count > 16 else { throw ProbeError.badRecord }
        var nonce = keys.iv
        for index in 0..<8 {
            nonce[11 - index] ^= UInt8(truncatingIfNeeded: sequence >> (8 * UInt64(index)))
        }
        let ciphertext = Data(body.dropLast(16))
        let tag = Data(body.suffix(16))
        let key = SymmetricKey(data: keys.key)
        let plain: Data
        do {
            if suite == 0x1303 {
                let box = try ChaChaPoly.SealedBox(nonce: ChaChaPoly.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
                plain = try ChaChaPoly.open(box, using: key, authenticating: Data(header))
            } else {
                let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
                plain = try AES.GCM.open(box, using: key, authenticating: Data(header))
            }
        } catch {
            throw ProbeError.badRecord
        }
        var inner = [UInt8](plain)
        while inner.last == 0 { inner.removeLast() }
        return inner
    }

    // MARK: Helpers

    private static let helloRetryRandom: [UInt8] = [
        0xCF, 0x21, 0xAD, 0x74, 0xE5, 0x9A, 0x61, 0x11, 0xBE, 0x1D, 0x8C, 0x02, 0x1E, 0x65, 0xB8, 0x91,
        0xC2, 0xA2, 0x11, 0x16, 0x7A, 0xBB, 0x8C, 0x5E, 0x07, 0x9E, 0x09, 0xE2, 0xC8, 0xA8, 0x33, 0x9C
    ]

    static func sha256(_ bytes: [UInt8]) -> [UInt8] { Array(SHA256.hash(data: bytes)) }
    static func u16(_ value: Int) -> [UInt8] { [UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }
    static func u24(_ value: Int) -> [UInt8] { [UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }
    private static func ext(_ type: UInt16, _ data: [UInt8]) -> [UInt8] { u16(Int(type)) + u16(data.count) + data }

    /// Reassembles handshake messages that may span or share records.
    struct HandshakeBuffer {
        private var bytes: [UInt8] = []
        mutating func append(_ more: [UInt8]) { bytes += more }
        mutating func next() throws -> [UInt8]? {
            guard bytes.count >= 4 else { return nil }
            let length = Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
            guard length <= 1 << 16 else { throw ProbeError.malformed }
            guard bytes.count >= 4 + length else { return nil }
            let message = Array(bytes[0..<(4 + length)])
            bytes.removeFirst(4 + length)
            return message
        }
    }

    struct ByteReader {
        private let bytes: [UInt8]
        private var offset = 0
        init(_ bytes: [UInt8]) { self.bytes = bytes }
        var isAtEnd: Bool { offset >= bytes.count }
        mutating func bytes(_ count: Int) throws -> [UInt8] {
            guard count >= 0, offset + count <= bytes.count else { throw ProbeError.malformed }
            defer { offset += count }
            return Array(bytes[offset..<(offset + count)])
        }
        mutating func u8() throws -> UInt8 { try bytes(1)[0] }
        mutating func u16() throws -> UInt16 { let b = try bytes(2); return UInt16(b[0]) << 8 | UInt16(b[1]) }
        mutating func u24() throws -> Int { let b = try bytes(3); return Int(b[0]) << 16 | Int(b[1]) << 8 | Int(b[2]) }
    }
}

/// A blocking byte stream the probe runs over.
protocol TLSProbeTransport {
    func write(_ bytes: [UInt8]) throws
    func read(exactly count: Int) throws -> [UInt8]
}
