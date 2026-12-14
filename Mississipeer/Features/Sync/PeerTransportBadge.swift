import SwiftUI

/// One small icon per way the connected peers are reached: a cable, Wi-Fi or a
/// local network, or the internet (DEC-0037). Shows nothing when no peer is online.
struct PeerTransportBadge: View {
    var transports: Set<PeerTransport>

    var body: some View {
        let ordered = transports.sorted()
        if !ordered.isEmpty {
            HStack(spacing: 3) {
                ForEach(ordered, id: \.self) { transport in
                    Image(systemName: transport.symbol)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.text(for: transports))
            .help(Self.text(for: transports))
        }
    }

    /// "Connected by cable", "Connected by cable and the internet", or
    /// "Not connected".
    static func text(for transports: Set<PeerTransport>) -> String {
        let ordered = transports.sorted()
        guard !ordered.isEmpty else { return "Not connected" }
        let names = ordered.map { transport -> String in
            switch transport {
            case .cable: "cable"
            case .localNetwork: "Wi-Fi or local network"
            case .internet: "the internet"
            }
        }
        let joined = names.count == 1
            ? names[0]
            : names.dropLast().joined(separator: ", ") + " and " + names.last!
        return "Connected by \(joined)"
    }
}
