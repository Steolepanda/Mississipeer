import CryptoKit
import Foundation

/// One iPhone or iPad attached to this Mac by cable, reachable through a
/// loopback port that forwards to the device's sync port (DEC-0037).
struct USBCableRoute: Hashable, Sendable {
    /// The device's USB serial number, stable across plugs.
    var serialNumber: String
    var localPort: Int
}

/// A cable path to one device whose identity has been verified: a TLS handshake
/// through `address` presented that device's certificate.
struct CableLink: Hashable, Sendable {
    enum Kind: String, Sendable {
        /// iPhone/iPad through usbmuxd and a loopback forwarder.
        case usb
        /// Another Mac over a Thunderbolt or USB4 cable (Thunderbolt Bridge).
        case thunderboltBridge
    }

    var deviceID: String
    var kind: Kind
    /// `tcp://host:port` the daemon can dial over the cable, when one is known.
    var address: String?

    /// The only network the device may use while this cable is up.
    var allowedNetwork: String {
        switch kind {
        case .usb: CablePlanner.loopbackNetwork
        case .thunderboltBridge: CablePlanner.linkLocalNetwork
        }
    }
}

/// A remote device as configured in the daemon this helper owns.
struct USBCableConfiguredDevice: Hashable, Sendable {
    var deviceID: String
    var addresses: [String]
    var allowedNetworks: [String] = []
    var paused: Bool = false
}

/// What one pass must change for one device.
struct CableDevicePlan: Equatable, Sendable {
    var deviceID: String
    /// New address list, or nil to leave it.
    var addresses: [String]?
    /// New allowed-network list, or nil to leave it.
    var allowedNetworks: [String]?
    /// Pause then resume the device in the daemon: drops a connection that is not
    /// on the cable, or makes the daemon dial at once after the cable goes.
    var bounce: Bool
}

/// The cable-priority rules (DEC-0037). Pure, so they are tested without sockets
/// or a daemon.
///
/// Syncthing ranks connections only by type, and a cable and Wi-Fi are both
/// "TCP LAN", so no priority setting can prefer the cable. Instead, while a
/// verified cable link to a device exists, that device's `allowedNetworks` is set
/// to the cable's network alone. The daemon then neither dials nor accepts it over
/// Wi-Fi, a hotspot, the internet or a relay. When the cable goes, the restriction
/// is lifted and every network works again.
///
/// - Cable addresses (`tcp://127.0.0.1:…`, `tcp://169.254.…`) and the cable
///   networks (`127.0.0.0/8`, `169.254.0.0/16`) are written only by this planner.
///   Mississipeer sets no other static address or network restriction, so any it
///   finds that no current link explains is removed.
/// - A network restriction someone else set is never overridden.
enum CablePlanner {
    static let loopbackHost = "127.0.0.1"
    static let loopbackNetwork = "127.0.0.0/8"
    static let linkLocalNetwork = "169.254.0.0/16"
    static let cableNetworks: Set<String> = [loopbackNetwork, linkLocalNetwork]

    static func usbAddress(port: Int) -> String {
        "tcp://\(loopbackHost):\(port)"
    }

    static func isCableAddress(_ address: String) -> Bool {
        guard address.hasPrefix("tcp://"), let host = host(of: address) else { return false }
        return isLoopback(host) || isLinkLocalIPv4(host)
    }

    static func plan(
        links: [CableLink],
        devices: [USBCableConfiguredDevice],
        localDeviceID: String,
        connections: [String: String]
    ) -> [CableDevicePlan] {
        var plans: [CableDevicePlan] = []
        for device in devices.sorted(by: { $0.deviceID < $1.deviceID }) where device.deviceID != localDeviceID {
            let mine = links.filter { $0.deviceID == device.deviceID }
            let current = device.allowedNetworks
            let currentIsOurs = !current.isEmpty && Set(current).isSubset(of: cableNetworks)
            let restrictable = current.isEmpty || currentIsOurs
            let restricted = !mine.isEmpty && restrictable

            var addresses = device.addresses.filter { !isCableAddress($0) }
            if addresses.isEmpty { addresses = ["dynamic"] }
            if restricted {
                for address in mine.compactMap(\.address).sorted() where !addresses.contains(address) {
                    addresses.append(address)
                }
            }

            let allowed: [String]
            if restricted {
                allowed = Array(Set(mine.map(\.allowedNetwork))).sorted()
            } else {
                allowed = currentIsOurs ? [] : current
            }

            let allowedChanged = allowed != current
            let live = connections[device.deviceID]
            var bounce = false
            if !device.paused {
                if restricted, let live, !isInside(live, networks: allowed) {
                    // Connected over Wi-Fi, a hotspot or a relay: drop it so the cable takes over.
                    bounce = true
                } else if restricted && allowedChanged && live == nil {
                    bounce = true
                } else if !restricted && allowedChanged && live == nil {
                    // The cable is gone: dial the other networks now, not at the next redial.
                    bounce = true
                }
            }

            let addressChange = addresses != device.addresses ? addresses : nil
            let allowedChange = allowedChanged ? allowed : nil
            if addressChange != nil || allowedChange != nil || bounce {
                plans.append(CableDevicePlan(
                    deviceID: device.deviceID,
                    addresses: addressChange,
                    allowedNetworks: allowedChange,
                    bounce: bounce
                ))
            }
        }
        return plans
    }

    /// The transport label for a live connection's remote address, or nil when it
    /// is not a cable. On iPhone/iPad, usbmux delivers the Mac's connection from
    /// loopback, so both ends say **USB cable**.
    static func cableTransportLabel(address: String?) -> String? {
        guard let address, let host = host(of: address) else { return nil }
        if isLoopback(host) { return "USB cable" }
        if isLinkLocalIPv4(host) { return "Thunderbolt Bridge" }
        return nil
    }

    /// The loopback port of a remote address such as `127.0.0.1:50124`.
    static func loopbackPort(of address: String) -> Int? {
        guard let host = host(of: address), host == loopbackHost,
              let colon = address.lastIndex(of: ":") else { return nil }
        return Int(address[address.index(after: colon)...])
    }

    static func isLinkLocalIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".")
        guard parts.count == 4, parts.allSatisfy({ UInt8($0) != nil }) else { return false }
        return parts[0] == "169" && parts[1] == "254"
    }

    static func host(of address: String) -> String? {
        var text = address
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        if let query = text.firstIndex(where: { $0 == "?" || $0 == "/" }) { text = String(text[..<query]) }
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return nil }
            return String(text[text.index(after: text.startIndex)..<close])
        }
        guard let colon = text.lastIndex(of: ":") else { return text.isEmpty ? nil : text }
        return String(text[..<colon])
    }

    private static func isLoopback(_ host: String) -> Bool {
        host == "::1" || host.hasPrefix("127.")
    }

    private static func isInside(_ address: String, networks: [String]) -> Bool {
        guard let host = host(of: address) else { return false }
        return networks.contains { network in
            switch network {
            case loopbackNetwork: isLoopback(host)
            case linkLocalNetwork: isLinkLocalIPv4(host)
            default: false
            }
        }
    }
}

/// Syncthing's device ID for a certificate: SHA-256 of the DER bytes, base32
/// without padding, a Luhn mod-32 check character after every 13 characters, in
/// groups of seven.
enum SyncthingDeviceIDDerivation {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    static func deviceID(certificateDER: Data) -> String {
        let digest = Array(SHA256.hash(data: certificateDER))
        let base32 = encodeBase32(digest)
        var checked = ""
        for index in 0..<4 {
            let start = base32.index(base32.startIndex, offsetBy: index * 13)
            let group = Array(base32[start..<base32.index(start, offsetBy: 13)])
            checked += String(group) + String(checkCharacter(group))
        }
        var groups: [String] = []
        var rest = Substring(checked)
        while !rest.isEmpty {
            groups.append(String(rest.prefix(7)))
            rest = rest.dropFirst(7)
        }
        return groups.joined(separator: "-")
    }

    private static func encodeBase32(_ bytes: [UInt8]) -> String {
        var output = ""
        var buffer = 0
        var bits = 0
        for byte in bytes {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                output.append(alphabet[(buffer >> (bits - 5)) & 31])
                bits -= 5
            }
        }
        if bits > 0 { output.append(alphabet[(buffer << (5 - bits)) & 31]) }
        return output
    }

    private static func checkCharacter(_ payload: [Character]) -> Character {
        var factor = 1
        var sum = 0
        for character in payload.reversed() {
            let addend = factor * (alphabet.firstIndex(of: character) ?? 0)
            factor = factor == 2 ? 1 : 2
            sum += addend / 32 + addend % 32
        }
        return alphabet[(32 - sum % 32) % 32]
    }
}
