import CryptoKit
import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

final class Phase2SyncTests: XCTestCase {
    func testPairingEnvelopeRoundTripAndVersionRejection() throws {
        let envelope = PairingEnvelope(
            version: PairingEnvelope.currentVersion,
            installationID: UUID(),
            displayName: "Studio Mac",
            platform: .macOS,
            role: .homeHub,
            publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation,
            capabilities: [.syncthing, .homeHub],
            syncthingDeviceID: "DEVICE-ID",
            controlFolderID: "control-folder"
        )
        let encodedURL = try envelope.encodedURL()
        XCTAssertEqual(try PairingEnvelope.decode(from: encodedURL), envelope)
        XCTAssertThrowsError(try PairingEnvelope.decode(from: Foundation.URL(string: "https://example.com")!))

        var future = envelope
        future.version += 1
        XCTAssertThrowsError(try PairingEnvelope.decode(from: future.encodedURL())) { error in
            guard case PairingError.unsupportedVersion = error else { return XCTFail("Unexpected error: \(error)") }
        }
    }

    func testManifestSigningTamperReplayStalenessAndPrivatePathOmission() async throws {
        let directory = temporaryDirectoryURL()
        let key = Curve25519.Signing.PrivateKey()
        let installationID = UUID()
        let now = Date()
        let manifest = makeManifest(id: installationID, key: key, sequence: 1, emittedAt: now)
        let signed = SignedDeviceManifest(
            manifest: manifest,
            signature: try key.signature(for: manifest.canonicalData())
        )
        try DeviceIdentityStore.verify(signed, expectedPublicKey: key.publicKey.rawRepresentation)
        let encoded = try JSONEncoder().encode(signed)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("/Volumes/Private"))

        var tampered = signed
        tampered.manifest.folders[0].totalBytes += 1
        XCTAssertThrowsError(try DeviceIdentityStore.verify(tampered, expectedPublicKey: key.publicKey.rawRepresentation))

        let sequenceState = directory.appendingPathComponent("state/accepted-sequences.json")
        let repository = SignedManifestRepository(directoryURL: directory, sequenceStateURL: sequenceState)
        try await repository.write(signed)
        let accepted = await repository.readValidManifests(localInstallationID: nil, pinnedKeys: [installationID: key.publicKey.rawRepresentation], now: now)
        XCTAssertEqual(accepted.count, 1)
        let replayed = await repository.readValidManifests(localInstallationID: nil, pinnedKeys: [installationID: key.publicKey.rawRepresentation], now: now)
        XCTAssertTrue(replayed.isEmpty, "Equal sequence is a replay")
        let relaunchedRepository = SignedManifestRepository(directoryURL: directory, sequenceStateURL: sequenceState)
        let replayedAfterRelaunch = await relaunchedRepository.readValidManifests(localInstallationID: nil, pinnedKeys: [installationID: key.publicKey.rawRepresentation], now: now)
        XCTAssertTrue(replayedAfterRelaunch.isEmpty, "Replay protection survives app relaunch")

        let staleManifest = makeManifest(id: UUID(), key: key, sequence: 2, emittedAt: now.addingTimeInterval(-181))
        let stale = SignedDeviceManifest(manifest: staleManifest, signature: try key.signature(for: staleManifest.canonicalData()))
        try await repository.write(stale)
        let staleResult = await repository.readValidManifests(localInstallationID: installationID, pinnedKeys: [staleManifest.installationID: key.publicKey.rawRepresentation], now: now)
        XCTAssertEqual(staleResult.count, 1, "Verified manifests remain visible so the UI can mark them stale")
    }

    func testLostSequenceCounterRecoversInsteadOfLockingOutTheDevice() async throws {
        let directory = temporaryDirectoryURL()
        let key = Curve25519.Signing.PrivateKey()
        let installationID = UUID()
        let now = Date()
        let state = directory.appendingPathComponent("state/accepted-sequences.json")
        let repository = SignedManifestRepository(directoryURL: directory, sequenceStateURL: state)
        let pinned = [installationID: key.publicKey.rawRepresentation]

        func publish(id: UUID, sequence: UInt64, emittedAt: Date) async throws {
            let manifest = makeManifest(id: id, key: key, sequence: sequence, emittedAt: emittedAt)
            try await repository.write(SignedDeviceManifest(
                manifest: manifest,
                signature: try key.signature(for: manifest.canonicalData())
            ))
        }

        // Advance the accepted counter far beyond what a fresh install produces.
        try await publish(id: installationID, sequence: 5_000, emittedAt: now)
        let first = await repository.readValidManifests(localInstallationID: nil, pinnedKeys: pinned, now: now)
        XCTAssertEqual(first.count, 1)

        // The device loses its sequence file and restarts at 1, but its manifest
        // is genuinely newer. A purely monotonic gate would reject this for days.
        try await publish(id: installationID, sequence: 1, emittedAt: now.addingTimeInterval(60))
        let recovered = await repository.readValidManifests(
            localInstallationID: nil, pinnedKeys: pinned, now: now.addingTimeInterval(60)
        )
        XCTAssertEqual(recovered.count, 1, "A reset counter with a newer timestamp must not lock the device out")

        // Replaying the captured older manifest is still refused: it is behind on
        // both the sequence and the timestamp.
        try await publish(id: installationID, sequence: 5_000, emittedAt: now)
        let replayed = await repository.readValidManifests(localInstallationID: nil, pinnedKeys: pinned, now: now)
        XCTAssertTrue(replayed.isEmpty, "An older sequence and timestamp is still a replay")
    }

    func testSyncConfigurationAtomicBackupRecovery() async throws {
        let file = temporaryDirectoryURL().appendingPathComponent("configuration.json")
        let first = SyncConfiguration(preferences: SyncPreferences(backgroundSyncEnabled: true, isHomeHub: false, remoteConnectivityEnabled: true, onboardingCompleted: true))
        let second = SyncConfiguration(preferences: SyncPreferences(backgroundSyncEnabled: true, isHomeHub: true, remoteConnectivityEnabled: true, onboardingCompleted: true))
        let store = SyncConfigurationStore(fileURL: file)
        try await store.save(first)
        try await store.save(second)
        try Data("corrupt".utf8).write(to: file)

        let recovered = try await SyncConfigurationStore(fileURL: file).load()
        XCTAssertEqual(recovered, first)
        let reread = try await SyncConfigurationStore(fileURL: file).load()
        XCTAssertEqual(reread, first)
    }

    func testNewerConfigurationSchemaIsRefusedWithoutDestroyingIt() async throws {
        let file = temporaryDirectoryURL().appendingPathComponent("configuration.json")
        let backup = file.appendingPathExtension("backup")

        // A readable older backup sitting beside a primary written by a newer
        // build. Recovering from the backup here would silently downgrade and
        // overwrite the user's newer configuration. The backup only needs to be
        // decodable; every field is optional on the way in.
        try Data(#"{"version":2,"preferences":{"backgroundSyncEnabled":true}}"#.utf8).write(to: backup)

        let newerBytes = Data(#"{"version":\#(SyncConfiguration.currentVersion + 1),"preferences":{},"pairedDevices":[],"folders":[],"shares":[]}"#.utf8)
        try newerBytes.write(to: file)

        let store = SyncConfigurationStore(fileURL: file)
        do {
            _ = try await store.load()
            XCTFail("loading a newer schema must not succeed")
        } catch let error as SyncConfigurationError {
            guard case .unsupportedVersion(let version) = error else {
                return XCTFail("expected unsupportedVersion, got \(error)")
            }
            XCTAssertEqual(version, SyncConfiguration.currentVersion + 1)
        }

        // The primary must be byte-for-byte untouched, and the backup preserved.
        XCTAssertEqual(try Data(contentsOf: file), newerBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
    }

    func testConfigurationFileIsOwnerReadableOnly() async throws {
        let file = temporaryDirectoryURL().appendingPathComponent("configuration.json")
        let store = SyncConfigurationStore(fileURL: file)
        try await store.save(SyncConfiguration())
        // The file carries ShareInvite bearer capabilities.
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.int16Value, 0o600)
    }

    func testUnmodelledConfigurationKeysSurviveARewrite() throws {
        // The helper models a subset of the app's configuration. Rewriting the
        // file must not delete fields it does not know about, and must still
        // honour a modelled key the mutation cleared.
        let original = Data(#"""
        {
          "version": 2,
          "preferences": {"backgroundSyncEnabled": true},
          "controlFolderID": "control-abc",
          "pendingShareOperationErrors": {"11111111-1111-1111-1111-111111111111": "Could not resume."},
          "someFutureAppOnlyKey": {"nested": [1, 2, 3]}
        }
        """#.utf8)
        let encoded = Data(#"{"version":2,"preferences":{"backgroundSyncEnabled":false}}"#.utf8)

        let merged = try ConfigurationDocumentMerge.preservingUnmodelledKeys(
            from: original,
            in: encoded,
            modelledKeys: ["version", "preferences", "controlFolderID"]
        )
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: merged) as? [String: Any])

        // Unknown keys are preserved verbatim.
        let errors = try XCTUnwrap(object["pendingShareOperationErrors"] as? [String: Any])
        XCTAssertEqual(errors.count, 1)
        XCTAssertNotNil(object["someFutureAppOnlyKey"])
        // Modelled keys come from the encoded document, so clearing one sticks.
        XCTAssertNil(object["controlFolderID"])
        XCTAssertEqual((object["preferences"] as? [String: Any])?["backgroundSyncEnabled"] as? Bool, false)
    }

    func testPreservationFallsBackToEncodedBytesForNonObjectJSON() throws {
        let merged = try ConfigurationDocumentMerge.preservingUnmodelledKeys(
            from: Data("not json".utf8),
            in: Data(#"{"version":2}"#.utf8),
            modelledKeys: ["version"]
        )
        XCTAssertEqual(String(decoding: merged, as: UTF8.self), #"{"version":2}"#)
    }

    func testPathCanonicalizationRejectsDuplicateAndNestedRoots() throws {
        let root = temporaryDirectoryURL()
        let child = root.appendingPathComponent("Media/Music", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        XCTAssertThrowsError(try SyncPathValidator.validate(root, against: [root]))
        XCTAssertThrowsError(try SyncPathValidator.validate(child, against: [root]))
        XCTAssertThrowsError(try SyncPathValidator.validate(root, against: [child]))
        XCTAssertNoThrow(try SyncPathValidator.validate(temporaryDirectoryURL(), against: [root]))
    }

    #if os(macOS)
    func testSandboxDatabaseMigrationCopiesWithoutDeletingOldDatabase() throws {
        let root = temporaryDirectoryURL()
        let source = root.appendingPathComponent("old/Mississipeer.sqlite")
        let destination = root.appendingPathComponent("new/Mississipeer.sqlite")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("database".utf8).write(to: source)
        try Data("wal".utf8).write(to: URL(fileURLWithPath: source.path + "-wal"))

        SQLiteAppDatabase.migrateDatabaseIfNeeded(from: source, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data("database".utf8))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: destination.path + "-wal")), Data("wal".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))

        try Data("existing".utf8).write(to: destination)
        SQLiteAppDatabase.migrateDatabaseIfNeeded(from: source, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data("existing".utf8))
    }
    #endif

    func testRESTAuthenticationMethodsQueriesAndErrorMapping() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RESTStubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let runtime = SyncthingRuntimeInfo(
            apiBaseURL: URL(string: "http://127.0.0.1:18400")!,
            apiKey: "secret-api-key",
            processIdentifier: 1,
            version: "v2.1.2",
            startedAt: Date(),
            syncPort: 22001
        )
        let client = SyncthingRESTClient(session: session) { runtime }

        RESTStubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/rest/system/status")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-API-Key"), "secret-api-key")
            return (200, Data(#"{"myID":"LOCAL-DEVICE","uptime":12}"#.utf8))
        }
        let status = try await client.systemStatus()
        XCTAssertEqual(status.myID, "LOCAL-DEVICE")

        RESTStubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/rest/system/connections")
            return (200, Data(#"{"connections":{"PEER":{"connected":true,"paused":false,"type":"relay-client","isLocal":false}}}"#.utf8))
        }
        let connections = try await client.connections()
        let connection = try XCTUnwrap(connections.connections["PEER"])
        XCTAssertEqual(connection.type, "relay-client")
        XCTAssertEqual(connection.isLocal, false)

        RESTStubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/rest/db/scan")
            XCTAssertEqual(request.url?.query?.contains("folder=folder-a"), true)
            XCTAssertEqual(request.httpMethod, "POST")
            return (200, Data())
        }
        try await client.scan(folderID: "folder-a")

        RESTStubURLProtocol.handler = { _ in (409, Data("folder overlaps".utf8)) }
        do {
            _ = try await client.folders()
            XCTFail("Expected an HTTP error")
        } catch let SyncthingAPIError.http(code, message) {
            XCTAssertEqual(code, 409)
            XCTAssertEqual(message, "folder overlaps")
        }
    }

    func testManagedFolderConfigurationUsesSmallestFirstOrder() throws {
        let configuration = SyncthingFolderConfigurationDTO(
            id: "folder-a",
            label: "Media",
            path: "/tmp/media",
            type: "receiveonly",
            devices: [SyncthingFolderDeviceDTO(deviceID: "PEER")]
        )

        XCTAssertEqual(configuration.order, "smallestFirst")
        let encoded = try JSONEncoder().encode(configuration)
        XCTAssertEqual(
            try JSONDecoder().decode(SyncthingFolderConfigurationDTO.self, from: encoded).order,
            "smallestFirst"
        )
    }

    func testFolderReconciliationDetectsOnlyConfigurationDriftIncludingPullOrder() {
        let desired = SyncthingFolderConfigurationDTO(
            id: "folder-a",
            label: "Media",
            path: "/tmp/media",
            type: "receiveonly",
            devices: [SyncthingFolderDeviceDTO(deviceID: "PEER")]
        )
        var randomOrder = desired
        randomOrder.order = "random"

        XCTAssertTrue(SyncthingCoordinator.folderConfigurationNeedsUpdate(current: randomOrder, desired: desired))
        XCTAssertFalse(SyncthingCoordinator.folderConfigurationNeedsUpdate(current: desired, desired: desired))

        SyncthingCoordinator.applyManagedPullOrder(to: &randomOrder)
        XCTAssertEqual(randomOrder.order, "smallestFirst")
    }

    func testFolderReconciliationDetectsPausedDrift() {
        // A whole-record PUT that omits `paused` defaults it to false, so the
        // reconciler must treat pause state as drift or it silently resumes a
        // folder the user paused.
        let desired = SyncthingFolderConfigurationDTO(
            id: "folder-a", label: "Media", path: "/tmp/media",
            type: "receiveonly", devices: [], paused: true
        )
        var resumed = desired
        resumed.paused = false
        XCTAssertTrue(SyncthingCoordinator.folderConfigurationNeedsUpdate(current: resumed, desired: desired))
        XCTAssertFalse(SyncthingCoordinator.folderConfigurationNeedsUpdate(current: desired, desired: desired))
    }

    func testFolderReconciliationIgnoresTheLocalDeviceThatSyncthingAlwaysLists() {
        // Syncthing reports the local device in every folder. Treating it as
        // drift re-PUT unchanged folders on each refresh, and every PUT's
        // ConfigSaved event triggered the next refresh.
        let desired = SyncthingFolderConfigurationDTO(
            id: "folder-a", label: "Media", path: "/tmp/media",
            type: "sendonly", devices: [SyncthingFolderDeviceDTO(deviceID: "PEER")]
        )
        var reported = desired
        reported.devices.append(SyncthingFolderDeviceDTO(deviceID: "LOCAL"))
        XCTAssertFalse(SyncthingCoordinator.folderConfigurationNeedsUpdate(current: reported, desired: desired, localDeviceID: "LOCAL"))
        XCTAssertTrue(SyncthingCoordinator.folderConfigurationNeedsUpdate(current: reported, desired: desired))

        var peerRemoved = reported
        peerRemoved.devices.removeAll { $0.deviceID == "PEER" }
        XCTAssertTrue(SyncthingCoordinator.folderConfigurationNeedsUpdate(current: peerRemoved, desired: desired, localDeviceID: "LOCAL"))
    }

    func testFolderReconciliationKeepsARecipientsPendingJoinProofLabel() throws {
        let invite = try ShareInvite(
            shareID: UUID(), permission: .readWrite, syncthingFolderID: "share-folder",
            folderName: "Media", sourceName: "Source Mac", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: "AEAQCAI-BAEAQCA-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC",
            sourcePrivateKey: Curve25519.Signing.PrivateKey()
        )
        let proof = try ShareJoinProof.make(
            invite: invite, recipientInstallationID: UUID(),
            recipientSyncthingDeviceID: "AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC-CAIBAEA-QCAIBA7",
            recipientPrivateKey: Curve25519.Signing.PrivateKey()
        )
        let pending = SyncthingFolderConfigurationDTO(
            id: "share-folder", label: try proof.encodedPendingLabel(), path: "/tmp/media",
            type: "sendreceive", devices: []
        )
        var desired = SyncthingFolderConfigurationDTO(
            id: "share-folder", label: "Media", path: "/tmp/media", type: "sendreceive", devices: []
        )
        SyncthingCoordinator.preservePendingJoinLabel(of: pending, in: &desired)
        XCTAssertEqual(desired.label, pending.label)

        var named = desired
        named.label = "Renamed"
        SyncthingCoordinator.preservePendingJoinLabel(of: SyncthingFolderConfigurationDTO(
            id: "share-folder", label: "Media", path: "/tmp/media", type: "sendreceive", devices: []
        ), in: &named)
        XCTAssertEqual(named.label, "Renamed")
    }

    func testManagedFolderRecordPersistsPausedAcrossEncodeDecode() throws {
        let record = ManagedSyncFolderRecord(
            id: UUID(), syncthingFolderID: "share-a", libraryID: nil, name: "Media",
            localURL: URL(fileURLWithPath: "/tmp/media"), mode: .sendReceive,
            sharedWithSyncthingDeviceIDs: [], isControlFolder: false, createdAt: Date(),
            isPaused: true
        )
        let data = try JSONEncoder().encode(record)
        XCTAssertEqual(try JSONDecoder().decode(ManagedSyncFolderRecord.self, from: data).isPaused, true)

        // Records written before the field existed must still decode, defaulting
        // to resumed, so an upgrade does not pause every folder.
        let legacy = Data(#"{"id":"\#(UUID().uuidString)","syncthingFolderID":"legacy","name":"Legacy","mode":"sendOnly","isControlFolder":false}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(ManagedSyncFolderRecord.self, from: legacy).isPaused, false)
    }

    func testIncomingFolderIdentifierMustBeWellFormedAndUnused() {
        XCTAssertTrue(SyncthingFolderIDValidator.isValid("share-ABC.123"))
        XCTAssertTrue(SyncthingFolderIDValidator.isValid("mississipeer-control-\(UUID().uuidString.lowercased())"))

        XCTAssertFalse(SyncthingFolderIDValidator.isValid(""))
        XCTAssertFalse(SyncthingFolderIDValidator.isValid("nested/path"))
        XCTAssertFalse(SyncthingFolderIDValidator.isValid("back\\slash"))
        XCTAssertFalse(SyncthingFolderIDValidator.isValid("line\nbreak"))
        XCTAssertFalse(SyncthingFolderIDValidator.isValid(".."))
        XCTAssertFalse(SyncthingFolderIDValidator.isValid(String(repeating: "a", count: 129)))

        let existing = ["mississipeer-control-abc", "folder-a"]
        XCTAssertNoThrow(try SyncthingFolderIDValidator.validateAvailable("folder-b", among: existing))
        // A colliding ID is the attack: PUT /rest/config/folders/{id} replaces
        // whichever daemon folder carries a matching body id, control included.
        XCTAssertThrowsError(try SyncthingFolderIDValidator.validateAvailable("folder-a", among: existing)) { error in
            XCTAssertEqual(error as? SyncthingFolderIDError, .alreadyManaged)
        }
        XCTAssertThrowsError(try SyncthingFolderIDValidator.validateAvailable("mississipeer-control-abc", among: existing)) { error in
            XCTAssertEqual(error as? SyncthingFolderIDError, .alreadyManaged)
        }
        XCTAssertThrowsError(try SyncthingFolderIDValidator.validateAvailable("bad/id", among: existing)) { error in
            XCTAssertEqual(error as? SyncthingFolderIDError, .malformed)
        }
    }

    func testRelayConnectivityAndSanitizedTransportLabels() {
        XCTAssertEqual(
            ConnectivityPolicy.relayAndDiscovery.listenAddresses(syncPort: 22001),
            [
                "tcp://0.0.0.0:22001",
                "quic://0.0.0.0:22001",
                "dynamic+https://relays.syncthing.net/endpoint"
            ]
        )

        var device = PairedDevice(
            id: UUID(),
            name: "Peer",
            role: .fullLibrary,
            platform: .macOS,
            syncthingDeviceID: "PEER",
            publicKey: nil,
            publicKeyFingerprint: nil,
            capabilities: [.syncthing],
            trustState: .trusted,
            connectionState: .online,
            lastSeen: Date(),
            hostedBytes: 0
        )
        device.connectionType = "relay-client"
        device.isLocalConnection = false
        XCTAssertEqual(device.connectionTransportLabel, "Relay")
        device.connectionType = "quic-server"
        device.isLocalConnection = true
        XCTAssertEqual(device.connectionTransportLabel, "Local network · QUIC")
        device.connectionType = "unexpected-private-value"
        XCTAssertEqual(device.connectionTransportLabel, "Connected · transport unknown")
    }

    func testCopiedDiagnosticsAreUsefulAndRedacted() {
        var device = PairedDevice(
            id: UUID(),
            name: "Ventura Peer\nInjected line",
            role: .fullLibrary,
            platform: .macOS,
            syncthingDeviceID: "AAAAAAA-BBBBBBB-CCCCCCC-DDDDDDD-EEEEEEE-FFFFFFF-GGGGGGG-HHHHHHH",
            publicKey: Data("private-public-key-material".utf8),
            publicKeyFingerprint: "full-private-fingerprint",
            capabilities: [.syncthing],
            trustState: .trusted,
            connectionState: .online,
            connectionType: "relay-client",
            isLocalConnection: false,
            lastSeen: Date(),
            hostedBytes: 42
        )
        device.connectionType = "relay-client"
        var snapshot = SyncSnapshot.disabled
        snapshot.serviceState = .running
        snapshot.backgroundSyncEnabled = true
        snapshot.isHomeHub = true
        snapshot.overallStatus = .ready
        snapshot.localSyncthingDeviceID = "LOCAL-FULL-DEVICE-ID"
        snapshot.syncthingVersion = "v2.1.2"
        snapshot.devices = [device]
        snapshot.folders = [makeFolder()]
        snapshot.errorMessage = "secret-api-key at /Volumes/Private/runtime.json"
        snapshot.updatedAt = Date(timeIntervalSince1970: 100)

        let report = SyncDiagnosticsReport.make(
            snapshot: snapshot,
            generatedAt: Date(timeIntervalSince1970: 200),
            appVersion: "1.0 (1)",
            operatingSystem: "macOS Test",
            localTestBuild: true
        )

        XCTAssertTrue(report.contains("Build channel: Local Test (not for release)"))
        XCTAssertTrue(report.contains("transport=Relay"))
        XCTAssertTrue(report.contains("progress=100%"))
        XCTAssertTrue(report.contains("Error details: present (redacted)"))
        XCTAssertFalse(report.contains("AAAAAAA-BBBBBBB"))
        XCTAssertFalse(report.contains("LOCAL-FULL-DEVICE-ID"))
        XCTAssertFalse(report.contains("secret-api-key"))
        XCTAssertFalse(report.contains("/Volumes/Private"))
        XCTAssertFalse(report.contains("runtime.json"))
        XCTAssertFalse(report.contains("private-public-key-material"))
        XCTAssertFalse(report.contains("full-private-fingerprint"))
        XCTAssertFalse(report.contains("Injected line\n"))
    }

    func testLocalTestIdentityFileIsPrivateAndShared() async throws {
        let identityFile = temporaryDirectoryURL().appendingPathComponent("Sync/local-test-identity.json")
        let firstStore = DeviceIdentityStore(
            accessGroup: nil,
            localTestIdentityFileURL: identityFile
        )
        let first = try await firstStore.identity()
        let secondStore = DeviceIdentityStore(
            accessGroup: nil,
            localTestIdentityFileURL: identityFile
        )
        let second = try await secondStore.identity()

        XCTAssertEqual(first, second)
        let permissions = try FileManager.default.attributesOfItem(atPath: identityFile.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)
    }

    func testEventCursorGapRetryBoundsAndStatusReduction() {
        let date = Date()
        var cursor = SyncthingEventCursor()
        XCTAssertFalse(cursor.consume([SyncthingEventDTO(id: 1, globalID: nil, type: "ConfigSaved", time: date, data: nil)]))
        XCTAssertTrue(cursor.consume([SyncthingEventDTO(id: 3, globalID: nil, type: "StateChanged", time: date, data: nil)]))
        XCTAssertEqual(cursor.lastEventID, 3)
        XCTAssertEqual(SyncthingRetryPolicy.delay(forFailure: 0, jitter: 0), 1)
        XCTAssertEqual(SyncthingRetryPolicy.delay(forFailure: 99, jitter: 0), 30)

        var folder = makeFolder()
        folder.progress = 0.4
        XCTAssertEqual(SyncStatusReducer.reduce(folders: [folder], devices: []), .syncing(progress: 0.4))
        folder.conflictCount = 1
        XCTAssertEqual(SyncStatusReducer.reduce(folders: [folder], devices: []), .failed(message: "Two versions found"))
    }

    private func makeManifest(id: UUID, key: Curve25519.Signing.PrivateKey, sequence: UInt64, emittedAt: Date) -> DeviceManifest {
        DeviceManifest(
            version: 1,
            sequence: sequence,
            emittedAt: emittedAt,
            installationID: id,
            displayName: "Test Mac",
            syncthingDeviceID: "SYNCTHING-ID",
            publicKey: key.publicKey.rawRepresentation,
            devices: [],
            folders: [DeviceManifestFolder(
                id: UUID(), syncthingFolderID: "opaque-folder", name: "Media", mode: .sendOnly,
                memberSyncthingDeviceIDs: ["PEER"], totalBytes: 100, totalItems: 2,
                progress: 1, health: .healthy, conflictCount: 0
            )]
        )
    }

    private func makeFolder() -> SyncFolder {
        SyncFolder(
            id: UUID(), syncthingFolderID: "folder", libraryID: nil, name: "Media", localURL: URL(fileURLWithPath: "/Volumes/Private"),
            mode: .sendOnly, health: .syncing, progress: 1, totalBytes: 100, totalItems: 2,
            sharedWithDeviceIDs: [], conflictCount: 0, isPaused: false, isRemoteOnly: false, lastUpdatedAt: Date()
        )
    }

    private func temporaryDirectoryURL() -> URL {
        TestScratch.makeDirectory()
    }
}

private final class RESTStubURLProtocol: URLProtocol, @unchecked Sendable {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try Self.handler?(request) ?? (500, Data())
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

#if os(macOS)
final class RealSyncthingIntegrationTests: XCTestCase {
    func testManagedDaemonHealthFolderEventsRestartAndShutdownWhenEnabled() async throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let marker = projectRoot.appendingPathComponent(".build/run-real-syncthing-integration")
        let environmentEnabled = ProcessInfo.processInfo.environment["MISSISSIPEER_RUN_SYNCTHING_INTEGRATION"] == "1"
        guard environmentEnabled || FileManager.default.fileExists(atPath: marker.path) else {
            throw XCTSkip("Run Scripts/test-real-syncthing.sh to enable the real-daemon suite.")
        }
        let executable = ProcessInfo.processInfo.environment["MISSISSIPEER_SYNCTHING_BINARY"]
            .map(URL.init(fileURLWithPath:))
            ?? projectRoot.appendingPathComponent("Vendor/Syncthing/syncthing")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw XCTSkip("Bootstrap Syncthing first.") }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        let folder = root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let port = Int.random(in: 30000...45000)
        let syncPort = Int.random(in: 45001...55000)
        let runtime = SyncthingRuntimeInfo(apiBaseURL: URL(string: "http://127.0.0.1:\(port)")!, apiKey: "integration-key", processIdentifier: nil, version: "v2.1.2", startedAt: Date(), syncPort: nil)
        let client = SyncthingRESTClient { runtime }

        func launch() throws -> Process {
            let process = Process()
            process.executableURL = executable
            process.arguments = ["serve", "--home=\(home.path)", "--gui-address=127.0.0.1:\(port)", "--gui-apikey=integration-key", "--no-browser", "--no-restart", "--no-upgrade"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            return process
        }
        func awaitHealth() async throws {
            for _ in 0..<100 {
                if (try? await client.health()) != nil { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTFail("Syncthing did not become healthy")
        }

        var process = try launch()
        defer { if process.isRunning { process.terminate() } }
        try await awaitHealth()
        let firstStatus = try await client.systemStatus()
        XCTAssertFalse(firstStatus.myID.isEmpty)
        // The event service starts buffering for a subscriber on first use.
        let initialEvents = try await client.events(since: 0, timeout: 1)
        let initialEventID = initialEvents.last?.id ?? 0
        let expectedListenAddresses = ConnectivityPolicy.relayAndDiscovery.listenAddresses(syncPort: syncPort)
        try await client.patchOptions(SyncthingOptionsDTO(
            listenAddresses: expectedListenAddresses,
            relaysEnabled: true,
            localAnnounceEnabled: true,
            globalAnnounceEnabled: true,
            natEnabled: true
        ))
        let options = try await client.options()
        XCTAssertEqual(Set(options.listenAddresses ?? []), Set(expectedListenAddresses))
        XCTAssertEqual(options.relaysEnabled, true)
        let configuration = SyncthingFolderConfigurationDTO(id: "integration-folder", label: "Integration", path: folder.path, type: "sendreceive", devices: [])
        try await client.putFolder(configuration)
        let addedFolders = try await client.folders()
        XCTAssertTrue(addedFolders.contains { $0.id == configuration.id && $0.order == "smallestFirst" })
        try await client.scan(folderID: configuration.id)
        var deliveredEvents: [SyncthingEventDTO] = []
        for _ in 0..<5 where deliveredEvents.isEmpty {
            deliveredEvents = try await client.events(since: initialEventID, timeout: 1)
        }
        XCTAssertFalse(deliveredEvents.isEmpty)
        try await client.shutdown()
        process.waitUntilExit()

        process = try launch()
        try await awaitHealth()
        let restartedFolders = try await client.folders()
        XCTAssertTrue(restartedFolders.contains { $0.id == configuration.id && $0.order == "smallestFirst" })
        try await client.shutdown()
        process.waitUntilExit()
    }

    func testTwoDaemonShareBootstrapPublishesProofBearingPendingFolder() async throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let marker = projectRoot.appendingPathComponent(".build/run-real-syncthing-integration")
        let environmentEnabled = ProcessInfo.processInfo.environment["MISSISSIPEER_RUN_SYNCTHING_INTEGRATION"] == "1"
        guard environmentEnabled || FileManager.default.fileExists(atPath: marker.path) else {
            throw XCTSkip("Run Scripts/test-real-syncthing.sh to enable the two-daemon share bootstrap suite.")
        }
        let executable = ProcessInfo.processInfo.environment["MISSISSIPEER_SYNCTHING_BINARY"]
            .map(URL.init(fileURLWithPath:))
            ?? projectRoot.appendingPathComponent("Vendor/Syncthing/syncthing")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw XCTSkip("Bootstrap Syncthing first.") }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sourceHome = root.appendingPathComponent("source-home", isDirectory: true)
        let recipientHome = root.appendingPathComponent("recipient-home", isDirectory: true)
        let sourceFolder = root.appendingPathComponent("source-folder", isDirectory: true)
        let recipientFolder = root.appendingPathComponent("recipient-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: recipientFolder, withIntermediateDirectories: true)
        try Data("bootstrap".utf8).write(to: sourceFolder.appendingPathComponent("probe.txt"))

        let sourceGUI = Int.random(in: 30000...40000)
        let recipientGUI = Int.random(in: 40001...50000)
        let sourceSync = Int.random(in: 50001...55000)
        let recipientSync = Int.random(in: 55001...60000)
        let sourceURL = URL(string: "http://127.0.0.1:\(sourceGUI)")!
        let recipientURL = URL(string: "http://127.0.0.1:\(recipientGUI)")!
        let sourceClient = SyncthingRESTClient {
            SyncthingRuntimeInfo(apiBaseURL: sourceURL, apiKey: "source-key", processIdentifier: nil, version: nil, startedAt: Date(), syncPort: sourceSync)
        }
        let recipientClient = SyncthingRESTClient {
            SyncthingRuntimeInfo(apiBaseURL: recipientURL, apiKey: "recipient-key", processIdentifier: nil, version: nil, startedAt: Date(), syncPort: recipientSync)
        }

        var logFiles: [String: (stdout: URL, stderr: URL)] = [:]

        func launch(home: URL, gui: Int, key: String, label: String) throws -> Process {
            let stdoutURL = root.appendingPathComponent("\(label)-stdout.log")
            let stderrURL = root.appendingPathComponent("\(label)-stderr.log")
            FileManager.default.createFile(atPath: stdoutURL.path, contents: nil)
            FileManager.default.createFile(atPath: stderrURL.path, contents: nil)
            let stdout = try FileHandle(forWritingTo: stdoutURL)
            let stderr = try FileHandle(forWritingTo: stderrURL)
            let process = Process()
            process.executableURL = executable
            process.arguments = [
                "serve", "--home=\(home.path)", "--gui-address=127.0.0.1:\(gui)",
                "--gui-apikey=\(key)",
                "--no-browser", "--no-port-probing", "--no-restart", "--no-upgrade"
            ]
            process.standardOutput = stdout
            process.standardError = stderr
            logFiles[label] = (stdoutURL, stderrURL)
            try process.run()
            return process
        }
        func diagnostics(label: String) -> String {
            guard let files = logFiles[label] else { return "No captured logs." }
            let stdout = (try? String(contentsOf: files.stdout, encoding: .utf8)) ?? ""
            let stderr = (try? String(contentsOf: files.stderr, encoding: .utf8)) ?? ""
            return "stdout:\n\(stdout.suffix(2_000))\nstderr:\n\(stderr.suffix(2_000))"
        }
        func failure(_ message: String, label: String) -> NSError {
            NSError(
                domain: "MississipeerTests.RealSyncthing",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "\(message)\n\(diagnostics(label: label))"]
            )
        }
        func awaitHealth(_ client: SyncthingRESTClient, process: Process, label: String) async throws {
            for _ in 0..<120 {
                if (try? await client.health()) != nil { return }
                if !process.isRunning {
                    throw failure("Syncthing \(label) exited with status \(process.terminationStatus) before becoming healthy.", label: label)
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw failure("Syncthing \(label) did not become healthy in time.", label: label)
        }
        func awaitPendingFolder(_ client: SyncthingRESTClient, folderID: String, sourceID: String) async throws -> SyncthingPendingFolderOfferDTO {
            for _ in 0..<120 {
                if let folder = try? await client.pendingFolders().first(where: { $0.folderID == folderID }),
                   let offer = folder.offeredBy[sourceID] { return offer }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail("The recipient never observed the proof-bearing pending folder offer.")
            throw NSError(domain: "MississipeerTests", code: 1)
        }

        var sourceProcess = try launch(home: sourceHome, gui: sourceGUI, key: "source-key", label: "source-initial")
        var recipientProcess: Process?
        defer {
            if sourceProcess.isRunning { sourceProcess.terminate() }
            if recipientProcess?.isRunning == true { recipientProcess?.terminate() }
        }
        try await awaitHealth(sourceClient, process: sourceProcess, label: "source-initial")
        try await sourceClient.patchOptions(SyncthingOptionsDTO(
            listenAddresses: ConnectivityPolicy.relayAndDiscovery.listenAddresses(syncPort: sourceSync),
            relaysEnabled: true,
            localAnnounceEnabled: true,
            globalAnnounceEnabled: true,
            natEnabled: true
        ))
        try await sourceClient.shutdown()
        sourceProcess.waitUntilExit()

        recipientProcess = try launch(home: recipientHome, gui: recipientGUI, key: "recipient-key", label: "recipient-initial")
        try await awaitHealth(recipientClient, process: recipientProcess!, label: "recipient-initial")
        try await recipientClient.patchOptions(SyncthingOptionsDTO(
            listenAddresses: ConnectivityPolicy.relayAndDiscovery.listenAddresses(syncPort: recipientSync),
            relaysEnabled: true,
            localAnnounceEnabled: true,
            globalAnnounceEnabled: true,
            natEnabled: true
        ))
        try await recipientClient.shutdown()
        recipientProcess?.waitUntilExit()

        sourceProcess = try launch(home: sourceHome, gui: sourceGUI, key: "source-key", label: "source")
        recipientProcess = try launch(home: recipientHome, gui: recipientGUI, key: "recipient-key", label: "recipient")
        try await awaitHealth(sourceClient, process: sourceProcess, label: "source")
        try await awaitHealth(recipientClient, process: recipientProcess!, label: "recipient")
        let sourceID = try await sourceClient.systemStatus().myID
        let recipientID = try await recipientClient.systemStatus().myID
        XCTAssertTrue(SyncthingDeviceIDValidator.isValid(sourceID))
        XCTAssertTrue(SyncthingDeviceIDValidator.isValid(recipientID))

        try await sourceClient.putDevice(SyncthingDeviceConfigurationDTO(
            deviceID: recipientID, name: "Recipient", addresses: ["tcp://127.0.0.1:\(recipientSync)"]
        ))
        try await recipientClient.putDevice(SyncthingDeviceConfigurationDTO(
            deviceID: sourceID, name: "Source", addresses: ["tcp://127.0.0.1:\(sourceSync)"]
        ))

        let sourceKey = Curve25519.Signing.PrivateKey()
        let recipientKey = Curve25519.Signing.PrivateKey()
        let invite = try ShareInvite(
            shareID: UUID(), permission: .readOnly, syncthingFolderID: "two-daemon-share",
            folderName: "Bootstrap", sourceName: "Source", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: sourceID, sourcePrivateKey: sourceKey
        )
        let proof = try ShareJoinProof.make(
            invite: invite, recipientInstallationID: UUID(), recipientSyncthingDeviceID: recipientID,
            recipientPrivateKey: recipientKey
        )
        let folderID = "two-daemon-share-\(UUID().uuidString.lowercased())"
        try await sourceClient.putFolder(SyncthingFolderConfigurationDTO(
            id: folderID, label: try proof.encodedPendingLabel(), path: sourceFolder.path,
            type: "sendonly", devices: [SyncthingFolderDeviceDTO(deviceID: recipientID)]
        ))
        let pendingOffer = try await awaitPendingFolder(recipientClient, folderID: folderID, sourceID: sourceID)
        let observedProof = try ShareJoinProof.decodePendingLabel(pendingOffer.label)
        try observedProof.verify(invite: invite, expectedSourceSyncthingDeviceID: sourceID)

        // The final folder PUT is the promotion step a helper performs only
        // after verifying the proof; no control-folder membership is involved.
        try await recipientClient.putFolder(SyncthingFolderConfigurationDTO(
            id: folderID, label: "Bootstrap", path: recipientFolder.path,
            type: "receiveonly", devices: [SyncthingFolderDeviceDTO(deviceID: sourceID)]
        ))
        let recipientFolders = try await recipientClient.folders()
        XCTAssertTrue(recipientFolders.contains { $0.id == folderID && $0.type == "receiveonly" })
        try await sourceClient.shutdown()
        try await recipientClient.shutdown()
        sourceProcess.waitUntilExit()
        recipientProcess?.waitUntilExit()
    }
}
#endif
