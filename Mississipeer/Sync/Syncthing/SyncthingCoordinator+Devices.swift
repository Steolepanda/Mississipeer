import Foundation
import PeerSyncKit
#if os(iOS)
import UIKit
#endif

extension SyncthingCoordinator {
    func pair(using envelope: PairingEnvelope) async throws {
        guard envelope.version == PairingEnvelope.currentVersion,
              envelope.publicKey.count == 32,
              let syncthingID = envelope.syncthingDeviceID,
              SyncthingDeviceIDValidator.isValid(syncthingID) else {
            throw PairingError.invalidPayload
        }
        if let localIdentity = try? await identityStore.identity(),
           localIdentity.id == envelope.installationID {
            throw PairingError.selfPairing
        }
        let configuration = try await configurationStore.load()
        // A pairing code is not proof that its bearer owns the identity it names.
        // The envelope's installation ID, Syncthing device ID, and public key are
        // not bound together out of band, and signing the envelope would not fix
        // that: a signature only proves possession of the key the envelope itself
        // carries, which an attacker simply generates. What matters is that the
        // pair below used to evict unconditionally, so a code naming an already
        // trusted Mac silently replaced its pinned key with the sender's.
        //
        // Re-pairing the same identity with the same key stays idempotent. A
        // different key is refused and the user is told to remove the device
        // explicitly, which turns a silent takeover into a visible decision.
        if let existing = configuration.pairedDevices.first(where: {
            ($0.id == envelope.installationID || $0.syncthingDeviceID == syncthingID) && $0.trustState == .trusted
        }), let pinnedKey = existing.publicKey, pinnedKey != envelope.publicKey {
            throw PairingError.identityConflict(deviceName: existing.name)
        }
        let paired = PairedDevice(
            id: envelope.installationID,
            name: envelope.displayName,
            role: envelope.role,
            platform: envelope.platform,
            syncthingDeviceID: syncthingID,
            publicKey: envelope.publicKey,
            publicKeyFingerprint: DeviceIdentityStore.fingerprint(for: envelope.publicKey),
            capabilities: envelope.capabilities,
            trustState: .trusted,
            connectionState: .unknown,
            lastSeen: nil,
            hostedBytes: 0
        )
        let previousControlID: String? = {
            guard !configuration.preferences.isHomeHub,
                  let invitation = envelope.controlFolderID,
                  let control = configuration.folders.first(where: \.isControlFolder),
                  control.syncthingFolderID != invitation else { return nil }
            return control.syncthingFolderID
        }()
        let updated = try await configurationStore.update { latest in
            latest.pairedDevices.removeAll { $0.id == paired.id || $0.syncthingDeviceID == syncthingID }
            latest.pairedDevices.append(paired)
            if !latest.preferences.isHomeHub,
               let invitation = envelope.controlFolderID,
               let controlIndex = latest.folders.firstIndex(where: \.isControlFolder) {
                latest.folders[controlIndex].syncthingFolderID = invitation
                latest.controlFolderID = invitation
            }
            self.addDeviceToControlFolder(syncthingID, configuration: &latest)
        }
        if let previousControlID { try? await client.deleteFolder(id: previousControlID) }
        try await client.putDevice(SyncthingDeviceConfigurationDTO(deviceID: syncthingID, name: envelope.displayName))
        try await reconcileFolders(updated)
        await refresh()
    }

    func acceptPendingDevice(_ device: PendingDevice) async throws {
        guard SyncthingDeviceIDValidator.isValid(device.syncthingDeviceID) else {
            throw PairingError.invalidPayload
        }
        let paired = PairedDevice(
            id: UUID(),
            name: device.name,
            role: .fullLibrary,
            platform: .unknown,
            syncthingDeviceID: device.syncthingDeviceID,
            publicKey: nil,
            publicKeyFingerprint: nil,
            capabilities: [.syncthing],
            trustState: .trusted,
            connectionState: .unknown,
            lastSeen: nil,
            hostedBytes: 0
        )
        let configuration = try await configurationStore.update { latest in
            latest.pairedDevices.removeAll { $0.syncthingDeviceID == device.syncthingDeviceID }
            latest.pairedDevices.append(paired)
            self.addDeviceToControlFolder(device.syncthingDeviceID, configuration: &latest)
        }
        try await client.putDevice(SyncthingDeviceConfigurationDTO(deviceID: device.syncthingDeviceID, name: device.name))
        try await reconcileFolders(configuration)
        await refresh()
    }

    func rejectPendingDevice(_ device: PendingDevice) async throws {
        try await client.rejectPendingDevice(id: device.syncthingDeviceID)
        await refresh()
    }

    func forgetDevice(id: UUID) async throws {
        let configuration = try await configurationStore.load()
        guard let paired = configuration.pairedDevices.first(where: { $0.id == id }),
              let syncthingID = paired.syncthingDeviceID else { throw SyncConfigurationError.missingDevice }
        try await client.deleteDevice(id: syncthingID)
        _ = try await configurationStore.update { latest in
            latest.pairedDevices.removeAll { $0.id == id }
            for index in latest.folders.indices {
                latest.folders[index].sharedWithSyncthingDeviceIDs.removeAll { $0 == syncthingID }
            }
        }
        await refresh()
    }

    func setDevicePaused(id: UUID, paused: Bool) async throws {
        let configuration = try await configurationStore.load()
        guard let paired = configuration.pairedDevices.first(where: { $0.id == id }),
              let syncthingID = paired.syncthingDeviceID,
              var device = try await client.devices().first(where: { $0.deviceID == syncthingID }) else {
            throw SyncConfigurationError.missingDevice
        }
        device.paused = paused
        try await client.putDevice(device)
        await refresh()
    }

    func pairingEnvelope() async throws -> PairingEnvelope {
        let configuration = try await configurationStore.load()
        let syncthingID = try? await client.systemStatus().myID
        #if os(macOS)
        let platform: DevicePlatform = .macOS
        let displayName = Host.current().localizedName ?? "My Mac"
        #elseif os(iOS)
        let isPad = await MainActor.run { UIDevice.current.userInterfaceIdiom == .pad }
        let platform: DevicePlatform = isPad ? .iPadOS : .iOS
        let displayName = isPad ? "My iPad" : "My iPhone"
        #else
        let platform: DevicePlatform = .unknown
        let displayName = "My Device"
        #endif
        return try await identityStore.makeEnvelope(
            displayName: displayName,
            platform: platform,
            role: configuration.preferences.isHomeHub ? .homeHub : .fullLibrary,
            syncthingDeviceID: syncthingID,
            controlFolderID: configuration.controlFolderID
        )
    }

    #if os(iOS)
    /// Syncthing on iOS announces the hostname "localhost", and a share source labels
    /// its recipients from that announcement. Announce the device kind instead; the
    /// owner's device name is not used.
    func announceDeviceKind(localID: String, devices: [SyncthingDeviceConfigurationDTO]) async {
        let isPad = await MainActor.run { UIDevice.current.userInterfaceIdiom == .pad }
        let name = isPad ? "iPad" : "iPhone"
        guard let own = devices.first(where: { $0.deviceID == localID }), own.name != name else { return }
        try? await client.setDeviceName(id: localID, name: name)
    }
    #endif

    func devices() async -> [Device] {
        let snapshot = await snapshot()
        return snapshot.devices.map { paired in
            Device(
                id: paired.id,
                name: paired.name,
                role: paired.role,
                isOnline: paired.connectionState == .online,
                lastSeen: paired.lastSeen ?? .distantPast,
                hostedLibrarySize: paired.hostedBytes,
                isHomeHub: paired.role == .homeHub,
                isEncryptedMirror: paired.role == .encryptedMirror
            )
        }
    }

    func device(id: UUID) async -> Device? {
        await devices().first { $0.id == id }
    }

    func update(_ device: Device) async {
        guard let configuration = try? await configurationStore.update({ configuration in
            guard let index = configuration.pairedDevices.firstIndex(where: { $0.id == device.id }) else {
                throw SyncConfigurationError.missingDevice
            }
            configuration.pairedDevices[index].name = device.name
            configuration.pairedDevices[index].role = device.role
        }), let syncthingID = configuration.pairedDevices.first(where: { $0.id == device.id })?.syncthingDeviceID else { return }
        try? await client.putDevice(SyncthingDeviceConfigurationDTO(deviceID: syncthingID, name: device.name))
        await refresh()
    }
}
