import Foundation
import PeerSyncKit

extension SyncthingCoordinator {
    /// Read now, without a refresh: the Dock icon graph asks for it regularly,
    /// while snapshots only come when something changes (DEC-0052).
    func transferTotals() async -> TransferTotals? {
        guard currentSnapshot.serviceState == .running,
              let connections = try? await client.connections() else { return nil }
        return TransferTotals(
            devices: connections.connections.filter(\.value.connected).mapValues {
                TransferTotals.Device(received: $0.inBytesTotal ?? 0, sent: $0.outBytesTotal ?? 0)
            },
            at: Date()
        )
    }
}
