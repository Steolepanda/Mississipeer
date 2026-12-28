import Foundation

/// Bytes exchanged with each connected device since it connected (DEC-0052).
struct TransferTotals: Hashable, Sendable {
    struct Device: Hashable, Sendable {
        var received: Int64
        var sent: Int64
    }

    var devices: [String: Device]
    var at: Date
}

struct TransferRate: Hashable, Sendable {
    /// Bytes per second.
    var download: Double = 0
    var upload: Double = 0
}

/// The last minute of transfer speeds, for the Dock icon graph.
struct TransferRateHistory: Equatable, Sendable {
    static let capacity = 30
    /// A slower peak does not fill the graph, so keep-alive traffic stays flat.
    static let minimumPeak: Double = 256 * 1_024
    /// Below this, sending is index and keep-alive traffic rather than files.
    static let sendingRate: Double = 100 * 1_024

    private(set) var rates: [TransferRate] = []
    private var previous: TransferTotals?

    /// Devices are compared one by one: a device that disconnects takes its
    /// total with it, and one that reconnects starts again from zero.
    mutating func add(_ totals: TransferTotals?) {
        guard let totals else {
            previous = nil
            append(TransferRate())
            return
        }
        defer { previous = totals }
        guard let previous else { return }
        let elapsed = totals.at.timeIntervalSince(previous.at)
        guard elapsed > 0 else { return }
        var received: Int64 = 0
        var sent: Int64 = 0
        for (id, now) in totals.devices {
            guard let before = previous.devices[id],
                  now.received >= before.received, now.sent >= before.sent else { continue }
            received += now.received - before.received
            sent += now.sent - before.sent
        }
        append(TransferRate(download: Double(received) / elapsed, upload: Double(sent) / elapsed))
    }

    private mutating func append(_ rate: TransferRate) {
        rates.append(rate)
        rates.removeFirst(max(0, rates.count - Self.capacity))
    }

    var current: TransferRate { rates.last ?? TransferRate() }

    /// The top of the graph, shared by both directions so they can be compared.
    var peak: Double {
        rates.reduce(Self.minimumPeak) { max($0, $1.download, $1.upload) }
    }

    /// Sending files to another device. Averaged over a few samples, so one
    /// burst of index data does not count.
    var isSending: Bool {
        let recent = rates.suffix(3)
        guard recent.count == 3 else { return false }
        return recent.reduce(0) { $0 + $1.upload } / 3 >= Self.sendingRate
    }
}
