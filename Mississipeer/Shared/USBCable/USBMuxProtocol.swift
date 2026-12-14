import Foundation

/// The plist dialect of Apple's `usbmuxd` protocol (DEC-0037).
///
/// On macOS, `usbmuxd` owns every iPhone and iPad attached by USB. A client on
/// its Unix socket can ask to be told when devices come and go (`Listen`), or
/// ask for one TCP connection to a port on a device (`Connect`). After a
/// successful `Connect` the socket stops speaking this protocol and carries the
/// raw TCP stream. This file is only the codec; it does no I/O.
///
/// Every frame is a 16-byte little-endian header — total length including the
/// header, protocol version 1, message type 8 (plist), and a tag echoed by
/// replies — followed by an XML property list.
enum USBMuxProtocol {
    static let socketPath = "/var/run/usbmuxd"
    static let headerLength = 16
    static let version: UInt32 = 1
    static let plistMessageType: UInt32 = 8
    /// usbmuxd's own messages are a few hundred bytes. Anything far larger is
    /// not usbmuxd, so the reader refuses it instead of buffering it.
    static let maximumFrameLength = 1 << 20

    private static let clientName = "Mississipeer"

    enum Message: Equatable, Sendable {
        /// A device appeared. `connectionType` is "USB" for a cable and
        /// "Network" for Wi-Fi sync; only "USB" is used.
        case attached(muxID: Int, serialNumber: String, connectionType: String)
        case detached(muxID: Int)
        /// The reply to `Listen` or `Connect`; 0 means success.
        case result(number: Int)
        /// A message this client does not use, such as `Paired`.
        case other(String)
    }

    enum DecodingError: Error, Equatable {
        case badHeader
        case frameTooLarge
        case badPayload
    }

    static func listenRequest(tag: UInt32) -> Data {
        frame(
            payload: [
                "MessageType": "Listen",
                "ClientVersionString": clientName,
                "ProgName": clientName,
                "kLibUSBMuxVersion": 3
            ],
            tag: tag
        )
    }

    static func connectRequest(muxID: Int, port: UInt16, tag: UInt32) -> Data {
        frame(
            payload: [
                "MessageType": "Connect",
                "DeviceID": muxID,
                // usbmuxd reads the port in network byte order.
                "PortNumber": Int(port.byteSwapped),
                "ClientVersionString": clientName,
                "ProgName": clientName,
                "kLibUSBMuxVersion": 3
            ],
            tag: tag
        )
    }

    static func frame(payload: [String: Any], tag: UInt32) -> Data {
        // A dictionary of strings and integers always serialises.
        let body = (try? PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)) ?? Data()
        var data = Data(capacity: headerLength + body.count)
        for field in [UInt32(headerLength + body.count), version, plistMessageType, tag] {
            withUnsafeBytes(of: field.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(body)
        return data
    }

    static func decodePayload(_ body: Data) throws -> Message {
        guard let plist = try? PropertyListSerialization.propertyList(from: body, options: [], format: nil),
              let dictionary = plist as? [String: Any],
              let type = dictionary["MessageType"] as? String else {
            throw DecodingError.badPayload
        }
        switch type {
        case "Attached":
            guard let properties = dictionary["Properties"] as? [String: Any],
                  let muxID = (dictionary["DeviceID"] as? Int) ?? (properties["DeviceID"] as? Int),
                  let serial = properties["SerialNumber"] as? String, !serial.isEmpty else {
                throw DecodingError.badPayload
            }
            return .attached(
                muxID: muxID,
                serialNumber: serial,
                connectionType: properties["ConnectionType"] as? String ?? ""
            )
        case "Detached":
            guard let muxID = dictionary["DeviceID"] as? Int else { throw DecodingError.badPayload }
            return .detached(muxID: muxID)
        case "Result":
            guard let number = dictionary["Number"] as? Int else { throw DecodingError.badPayload }
            return .result(number: number)
        default:
            return .other(type)
        }
    }
}

/// Splits a usbmuxd byte stream into messages, however the reads are chunked.
struct USBMuxFrameReader {
    private var buffer = Data()

    mutating func append(_ bytes: Data) {
        buffer.append(bytes)
    }

    /// The next complete message, or nil when more bytes are needed.
    mutating func next() throws -> USBMuxProtocol.Message? {
        let header = USBMuxProtocol.headerLength
        guard buffer.count >= header else { return nil }
        let start = buffer.startIndex
        func field(_ index: Int) -> UInt32 {
            var value: UInt32 = 0
            for byte in 0..<4 {
                value |= UInt32(buffer[start + index * 4 + byte]) << (8 * UInt32(byte))
            }
            return value
        }
        let length = Int(field(0))
        guard length >= header, field(1) == USBMuxProtocol.version,
              field(2) == USBMuxProtocol.plistMessageType else {
            throw USBMuxProtocol.DecodingError.badHeader
        }
        guard length <= USBMuxProtocol.maximumFrameLength else {
            throw USBMuxProtocol.DecodingError.frameTooLarge
        }
        guard buffer.count >= length else { return nil }
        let body = buffer.subdata(in: (start + header)..<(start + length))
        buffer.removeSubrange(start..<(start + length))
        buffer = Data(buffer)
        return try USBMuxProtocol.decodePayload(body)
    }
}
