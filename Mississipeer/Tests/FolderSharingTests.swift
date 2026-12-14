import CryptoKit
import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

final class FolderSharingTests: XCTestCase {
    private let sourceDeviceID = "AEAQCAI-BAEAQCA-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC"
    private let recipientDeviceID = "AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC-CAIBAEA-QCAIBA7"

    func testInviteRoundTripTamperRedactionAndSizeBound() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let invite = try ShareInvite(
            shareID: UUID(), permission: .readOnly, syncthingFolderID: "share-folder",
            folderName: "Media", sourceName: "Source Mac", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: sourceDeviceID, sourcePrivateKey: privateKey
        )
        let URL = try invite.encodedURL()
        let decoded = try ShareInvite.decode(from: URL)
        XCTAssertEqual(decoded, invite)
        XCTAssertFalse(invite.redactedDescription().contains(invite.capability.base64EncodedString()))
        XCTAssertThrowsError(try ShareInvite.decode(from: URL.absoluteString.replacingOccurrences(of: "data=", with: "data=A")))
        XCTAssertThrowsError(try ShareInvite.decode(from: "mississipeer://share?data=\(String(repeating: "A", count: ShareInvite.maximumEncodedURLLength + 1))"))
    }

    func testJoinProofBindsCapabilityFolderAndRecipientAndRejectsReplay() throws {
        let sourceKey = Curve25519.Signing.PrivateKey()
        let recipientKey = Curve25519.Signing.PrivateKey()
        let shareID = UUID()
        let invite = try ShareInvite(
            shareID: shareID, permission: .readOnly, syncthingFolderID: "share-folder",
            folderName: "Media", sourceName: "Source Mac", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: sourceDeviceID, sourcePrivateKey: sourceKey
        )
        let proof = try ShareJoinProof.make(
            invite: invite, recipientInstallationID: UUID(), recipientSyncthingDeviceID: recipientDeviceID,
            recipientPrivateKey: recipientKey
        )
        try proof.verify(invite: invite)
        XCTAssertThrowsError(try proof.verify(invite: try ShareInvite(
            shareID: shareID, permission: .readOnly, syncthingFolderID: "share-folder",
            folderName: "Media", sourceName: "Source Mac", sourceInstallationID: invite.sourceInstallationID,
            sourceSyncthingDeviceID: sourceDeviceID, sourcePrivateKey: sourceKey
        )))
        let label = try proof.encodedPendingLabel()
        let decoded = try ShareJoinProof.decodePendingLabel(label)
        XCTAssertEqual(try decoded.canonicalUnsignedData(), try proof.canonicalUnsignedData())
        XCTAssertEqual(decoded.nonce, proof.nonce)
        XCTAssertEqual(decoded.capabilityMAC, proof.capabilityMAC)
        XCTAssertEqual(decoded.signature, proof.signature)
        XCTAssertEqual(decoded.issuedAt, proof.issuedAt)
        XCTAssertEqual(decoded.expiresAt, proof.expiresAt)
        XCTAssertEqual(decoded, proof)
    }

    func testBootstrapStateMachineRequiresDeviceThenProofThenPromotion() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let sourceKey = Curve25519.Signing.PrivateKey()
        let recipientKey = Curve25519.Signing.PrivateKey()
        let invite = try ShareInvite(
            shareID: UUID(), permission: .readOnly, syncthingFolderID: "share-folder",
            folderName: "Media", sourceName: "Source Mac", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: sourceDeviceID, sourcePrivateKey: sourceKey,
            issuedAt: start, expiresAt: start.addingTimeInterval(3_600)
        )
        let proof = try ShareJoinProof.make(
            invite: invite, recipientInstallationID: UUID(), recipientSyncthingDeviceID: recipientDeviceID,
            recipientPrivateKey: recipientKey, issuedAt: start, expiresAt: start.addingTimeInterval(900)
        )
        var state = ShareBootstrapState(deviceID: recipientDeviceID, name: "Recipient", now: start)
        XCTAssertEqual(state.phase, .provisional)
        try state.observeProof(proof, now: start.addingTimeInterval(1))
        XCTAssertEqual(state.phase, .proofPending)
        try state.promote(now: start.addingTimeInterval(2))
        XCTAssertEqual(state.phase, .active)
        XCTAssertFalse(state.expireIfNeeded(now: start.addingTimeInterval(1_000)))
    }

    func testBootstrapStateRejectsARepeatedProofNonce() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let sourceKey = Curve25519.Signing.PrivateKey()
        let recipientKey = Curve25519.Signing.PrivateKey()
        let invite = try ShareInvite(
            shareID: UUID(), permission: .readOnly, syncthingFolderID: "share-folder",
            folderName: "Media", sourceName: "Source Mac", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: sourceDeviceID, sourcePrivateKey: sourceKey,
            issuedAt: start, expiresAt: start.addingTimeInterval(3_600)
        )
        let proof = try ShareJoinProof.make(
            invite: invite, recipientInstallationID: UUID(), recipientSyncthingDeviceID: recipientDeviceID,
            recipientPrivateKey: recipientKey, issuedAt: start, expiresAt: start.addingTimeInterval(900)
        )

        var state = ShareBootstrapState(deviceID: recipientDeviceID, name: "Recipient", now: start)
        try state.observeProof(proof, now: start.addingTimeInterval(1))
        XCTAssertEqual(state.phase, .proofPending)

        // Re-observing the identical proof must be refused. The check previously
        // only inspected the phase, so it accepted the same nonce again while
        // claiming to detect a replay.
        XCTAssertThrowsError(try state.observeProof(proof, now: start.addingTimeInterval(2))) { error in
            XCTAssertEqual(error as? ShareJoinProofError, .replayedNonce)
        }
        // A proof bound to a different device is still a binding error.
        var other = ShareBootstrapState(deviceID: sourceDeviceID, name: "Other", now: start)
        XCTAssertThrowsError(try other.observeProof(proof, now: start)) { error in
            XCTAssertEqual(error as? ShareJoinProofError, .bindingMismatch)
        }
    }

    func testBootstrapStateMachineExpiresUnfinishedProvisionalDevice() {
        let start = Date(timeIntervalSince1970: 1_000)
        var state = ShareBootstrapState(deviceID: recipientDeviceID, name: "Recipient", now: start)
        XCTAssertTrue(state.expireIfNeeded(now: start.addingTimeInterval(901), timeout: 900))
        XCTAssertEqual(state.phase, .rejected)
    }

    func testSyncthingDeviceIDChecksumAndProvisionalAdmissionPolicy() {
        XCTAssertTrue(SyncthingDeviceIDValidator.isValid(sourceDeviceID))
        XCTAssertFalse(SyncthingDeviceIDValidator.isValid(String(sourceDeviceID.dropLast()) + "A"))
        XCTAssertTrue(ShareBootstrapPolicy.canAdmitUnknownDevice(activeSourceShareCount: 1, provisionalDeviceCount: 0, isTrusted: false))
        XCTAssertFalse(ShareBootstrapPolicy.canAdmitUnknownDevice(activeSourceShareCount: 0, provisionalDeviceCount: 0, isTrusted: false))
        XCTAssertFalse(ShareBootstrapPolicy.canAdmitUnknownDevice(activeSourceShareCount: 1, provisionalDeviceCount: ShareBootstrapPolicy.maximumConcurrentProvisionalDevices, isTrusted: false))
        let now = Date(timeIntervalSince1970: 10_000)
        let expired = ShareProvisionalDevice(syncthingDeviceID: recipientDeviceID, name: "Recipient", discoveredAt: now.addingTimeInterval(-901), lastSeenAt: now.addingTimeInterval(-900))
        XCTAssertTrue(ShareBootstrapPolicy.shouldSweep(expired, now: now, timeout: 900, isPaired: false, hasActiveEnrollment: false))
        XCTAssertFalse(ShareBootstrapPolicy.shouldSweep(expired, now: now, timeout: 900, isPaired: false, hasActiveEnrollment: true))
    }

    func testMultipleRecipientsRemainIndependentAndShareTrustStaysSeparate() throws {
        let start = Date(timeIntervalSince1970: 5_000)
        let sourceKey = Curve25519.Signing.PrivateKey()
        let firstRecipientKey = Curve25519.Signing.PrivateKey()
        let secondRecipientKey = Curve25519.Signing.PrivateKey()
        let shareID = UUID()
        let folderID = UUID()
        let secondRecipientID = "BCDEFGH-IJKLMN3-EFGHIJK-LMNOPQC-HIJKLMN-OPQRSTH-KLMNOPQ-RSTUVWN"
        let readOnly = try ShareInvite(
            shareID: shareID, permission: .readOnly, syncthingFolderID: "share-folder",
            folderName: "Media", sourceName: "Source", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: sourceDeviceID, sourcePrivateKey: sourceKey,
            issuedAt: start, expiresAt: start.addingTimeInterval(3_600)
        )
        let readWrite = try ShareInvite(
            shareID: shareID, permission: .readWrite, syncthingFolderID: readOnly.syncthingFolderID,
            folderName: readOnly.folderName, sourceName: readOnly.sourceName,
            sourceInstallationID: readOnly.sourceInstallationID,
            sourceSyncthingDeviceID: sourceDeviceID, sourcePrivateKey: sourceKey,
            issuedAt: start, expiresAt: start.addingTimeInterval(3_600)
        )
        let firstProof = try ShareJoinProof.make(
            invite: readOnly, recipientInstallationID: UUID(), recipientSyncthingDeviceID: recipientDeviceID,
            recipientPrivateKey: firstRecipientKey, issuedAt: start, expiresAt: start.addingTimeInterval(900)
        )
        XCTAssertTrue(SyncthingDeviceIDValidator.isValid(secondRecipientID), secondRecipientID)
        let secondProof = try ShareJoinProof.make(
            invite: readOnly, recipientInstallationID: UUID(), recipientSyncthingDeviceID: secondRecipientID,
            recipientPrivateKey: secondRecipientKey, issuedAt: start, expiresAt: start.addingTimeInterval(900)
        )
        var share = ManagedShareRecord(
            id: shareID, folderRecordID: folderID, syncthingFolderID: readOnly.syncthingFolderID,
            folderName: readOnly.folderName, sourceName: readOnly.sourceName,
            sourceInstallationID: readOnly.sourceInstallationID, sourceSyncthingDeviceID: sourceDeviceID,
            readOnlyInvite: readOnly, readWriteInvite: readWrite, acceptedInvite: nil,
            activePermission: .readWrite, acceptsNewRecipients: true, generation: 1,
            revokedSyncthingDeviceIDs: [], enrollments: [
                ShareEnrollment(
                    id: UUID(), recipientInstallationID: firstProof.recipientInstallationID,
                    recipientName: "First Recipient", recipientPublicKey: firstProof.recipientPublicKey,
                    recipientSyncthingDeviceID: firstProof.recipientSyncthingDeviceID,
                    intendedPermission: .readOnly, state: .active, joinedAt: start,
                    revokedAt: nil, lastProofNonce: firstProof.nonce, lastUpdatedAt: start, proof: firstProof
                ),
                ShareEnrollment(
                    id: UUID(), recipientInstallationID: secondProof.recipientInstallationID,
                    recipientName: "Second Recipient", recipientPublicKey: secondProof.recipientPublicKey,
                    recipientSyncthingDeviceID: secondProof.recipientSyncthingDeviceID,
                    intendedPermission: .readOnly, state: .pending, joinedAt: nil,
                    revokedAt: nil, lastProofNonce: secondProof.nonce, lastUpdatedAt: start, proof: secondProof
                )
            ]
        )

        XCTAssertEqual(share.enrollments.count, 2)
        XCTAssertEqual(share.enrollments[0].state, .active)
        XCTAssertEqual(share.enrollments[1].state, .pending)
        XCTAssertTrue(share.canAccept(.readWrite))
        XCTAssertEqual(share.permission(forVariantID: readWrite.variantID), .readWrite)

        share.revokedSyncthingDeviceIDs = [firstProof.recipientSyncthingDeviceID]
        XCTAssertTrue(share.revokedSyncthingDeviceIDs.contains(firstProof.recipientSyncthingDeviceID))
        XCTAssertFalse(share.revokedSyncthingDeviceIDs.contains(secondProof.recipientSyncthingDeviceID))
        XCTAssertEqual(share.enrollments[1].state, .pending)
    }

    func testPendingEnrollmentPersistsProofForRestartRecovery() throws {
        let start = Date(timeIntervalSince1970: 6_000)
        let invite = try ShareInvite(
            shareID: UUID(), permission: .readOnly, syncthingFolderID: "restart-share",
            folderName: "Media", sourceName: "Source", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: sourceDeviceID, sourcePrivateKey: Curve25519.Signing.PrivateKey(),
            issuedAt: start, expiresAt: start.addingTimeInterval(3_600)
        )
        let proof = try ShareJoinProof.make(
            invite: invite, recipientInstallationID: UUID(), recipientSyncthingDeviceID: recipientDeviceID,
            recipientPrivateKey: Curve25519.Signing.PrivateKey(), issuedAt: start,
            expiresAt: start.addingTimeInterval(900)
        )
        let enrollment = ShareEnrollment(
            id: UUID(), recipientInstallationID: proof.recipientInstallationID,
            recipientName: "Recipient", recipientPublicKey: proof.recipientPublicKey,
            recipientSyncthingDeviceID: proof.recipientSyncthingDeviceID,
            intendedPermission: .readOnly, state: .pending, joinedAt: nil,
            revokedAt: nil, lastProofNonce: proof.nonce, lastUpdatedAt: start, proof: proof
        )
        let data = try JSONEncoder().encode(enrollment)
        let restored = try JSONDecoder().decode(ShareEnrollment.self, from: data)
        XCTAssertEqual(restored.state, .pending)
        XCTAssertEqual(restored.proof, proof)
        XCTAssertEqual(restored.lastProofNonce, proof.nonce)
    }

    func testKeysAndProofsStillVerifyAfterAConfigurationReload() async throws {
        // A fractional second is what broke reloaded keys before DEC-0026.
        let start = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down) + 0.789)
        let sourceKey = Curve25519.Signing.PrivateKey()
        let invite = try ShareInvite(
            shareID: UUID(), permission: .readOnly, syncthingFolderID: "reload-share",
            folderName: "Media", sourceName: "Source", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: sourceDeviceID, sourcePrivateKey: sourceKey, issuedAt: start
        )
        let proof = try ShareJoinProof.make(
            invite: invite, recipientInstallationID: UUID(), recipientSyncthingDeviceID: recipientDeviceID,
            recipientPrivateKey: Curve25519.Signing.PrivateKey(), issuedAt: start
        )
        let share = ManagedShareRecord(
            id: invite.shareID, folderRecordID: UUID(), syncthingFolderID: invite.syncthingFolderID,
            folderName: invite.folderName, sourceName: invite.sourceName,
            sourceInstallationID: invite.sourceInstallationID, sourceSyncthingDeviceID: sourceDeviceID,
            readOnlyInvite: invite, readWriteInvite: nil, acceptedInvite: invite,
            activePermission: .readOnly, acceptsNewRecipients: true, generation: 1,
            revokedSyncthingDeviceIDs: [], enrollments: [
                ShareEnrollment(
                    id: UUID(), recipientInstallationID: proof.recipientInstallationID,
                    recipientName: "Recipient", recipientPublicKey: proof.recipientPublicKey,
                    recipientSyncthingDeviceID: proof.recipientSyncthingDeviceID,
                    intendedPermission: .readOnly, state: .active, joinedAt: start,
                    revokedAt: nil, lastProofNonce: proof.nonce, lastUpdatedAt: start, proof: proof
                )
            ]
        )
        let URL = temporaryDirectoryURL().appendingPathComponent("configuration.json")
        _ = try await SyncConfigurationStore(fileURL: URL).update { $0.shares.append(share) }

        let configuration = try await SyncConfigurationStore(fileURL: URL).load()
        let reloaded = try XCTUnwrap(configuration.shares.first)
        let reloadedInvite = try XCTUnwrap(reloaded.readOnlyInvite)
        let reloadedProof = try XCTUnwrap(reloaded.enrollments.first?.proof)
        XCTAssertEqual(reloadedInvite, invite)
        XCTAssertEqual(reloadedProof, proof)
        XCTAssertNoThrow(try reloadedInvite.validateForJoining(now: start))
        XCTAssertNoThrow(try XCTUnwrap(reloaded.acceptedInvite).validateForJoining(now: start))
        XCTAssertNoThrow(try ShareInvite.decode(from: reloadedInvite.encodedURL()))
        XCTAssertNoThrow(try reloadedProof.verify(invite: reloadedInvite, now: start))
    }

    func testPendingActivationRechecksAcceptanceRevocationAndRotation() throws {
        let start = Date(timeIntervalSince1970: 6_500)
        let sourceKey = Curve25519.Signing.PrivateKey()
        let recipientKey = Curve25519.Signing.PrivateKey()
        let shareID = UUID()
        let invite = try ShareInvite(
            shareID: shareID, permission: .readOnly, syncthingFolderID: "policy-race-share",
            folderName: "Media", sourceName: "Source", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: sourceDeviceID, sourcePrivateKey: sourceKey,
            issuedAt: start, expiresAt: start.addingTimeInterval(3_600)
        )
        let proof = try ShareJoinProof.make(
            invite: invite, recipientInstallationID: UUID(), recipientSyncthingDeviceID: recipientDeviceID,
            recipientPrivateKey: recipientKey, issuedAt: start, expiresAt: start.addingTimeInterval(900)
        )
        var share = ManagedShareRecord(
            id: shareID, folderRecordID: UUID(), syncthingFolderID: invite.syncthingFolderID,
            folderName: invite.folderName, sourceName: invite.sourceName,
            sourceInstallationID: invite.sourceInstallationID, sourceSyncthingDeviceID: sourceDeviceID,
            readOnlyInvite: invite, readWriteInvite: nil, acceptedInvite: nil,
            activePermission: .readWrite, acceptsNewRecipients: true, generation: 1,
            revokedSyncthingDeviceIDs: [], enrollments: [
                ShareEnrollment(
                    id: UUID(), recipientInstallationID: proof.recipientInstallationID,
                    recipientName: "Recipient", recipientPublicKey: proof.recipientPublicKey,
                    recipientSyncthingDeviceID: proof.recipientSyncthingDeviceID,
                    intendedPermission: .readOnly, state: .pending, joinedAt: nil,
                    revokedAt: nil, lastProofNonce: proof.nonce, lastUpdatedAt: start, proof: proof
                )
            ]
        )

        XCTAssertNoThrow(try SharePolicy.validateEnrollment(proof: proof, invite: invite, share: share, now: start.addingTimeInterval(1)))

        share.acceptsNewRecipients = false
        XCTAssertThrowsError(try SharePolicy.validateEnrollment(proof: proof, invite: invite, share: share, now: start.addingTimeInterval(1))) {
            XCTAssertEqual($0 as? ShareJoinProofError, .recipientNotAllowed)
        }

        share.acceptsNewRecipients = true
        share.revokedSyncthingDeviceIDs = [recipientDeviceID]
        XCTAssertThrowsError(try SharePolicy.validateEnrollment(proof: proof, invite: invite, share: share, now: start.addingTimeInterval(1))) {
            XCTAssertEqual($0 as? ShareJoinProofError, .revokedDevice)
        }

        share.revokedSyncthingDeviceIDs = []
        let rotatedInvite = try ShareInvite(
            shareID: shareID, permission: .readOnly, syncthingFolderID: invite.syncthingFolderID,
            folderName: invite.folderName, sourceName: invite.sourceName,
            sourceInstallationID: invite.sourceInstallationID,
            sourceSyncthingDeviceID: sourceDeviceID,
            sourcePrivateKey: Curve25519.Signing.PrivateKey(),
            issuedAt: start, expiresAt: start.addingTimeInterval(3_600)
        )
        share.readOnlyInvite = rotatedInvite
        XCTAssertThrowsError(try SharePolicy.validateEnrollment(proof: proof, invite: rotatedInvite, share: share, now: start.addingTimeInterval(1)))
    }

    func testRotationRebindsFutureProofsButPreservesExistingRecipients() throws {
        let start = Date(timeIntervalSince1970: 7_000)
        let sourceKey = Curve25519.Signing.PrivateKey()
        let rotatedSourceKey = Curve25519.Signing.PrivateKey()
        let shareID = UUID()
        let oldInvite = try ShareInvite(
            shareID: shareID, permission: .readOnly, syncthingFolderID: "rotating-share",
            folderName: "Media", sourceName: "Source", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: sourceDeviceID, sourcePrivateKey: sourceKey,
            issuedAt: start, expiresAt: start.addingTimeInterval(3_600)
        )
        let oldProof = try ShareJoinProof.make(
            invite: oldInvite, recipientInstallationID: UUID(), recipientSyncthingDeviceID: recipientDeviceID,
            recipientPrivateKey: Curve25519.Signing.PrivateKey(), issuedAt: start,
            expiresAt: start.addingTimeInterval(900)
        )
        let rotatedInvite = try ShareInvite(
            shareID: shareID, permission: .readOnly, syncthingFolderID: oldInvite.syncthingFolderID,
            folderName: oldInvite.folderName, sourceName: oldInvite.sourceName,
            sourceInstallationID: oldInvite.sourceInstallationID,
            sourceSyncthingDeviceID: sourceDeviceID, sourcePrivateKey: rotatedSourceKey,
            issuedAt: start, expiresAt: start.addingTimeInterval(3_600)
        )
        var share = ManagedShareRecord(
            id: shareID, folderRecordID: UUID(), syncthingFolderID: oldInvite.syncthingFolderID,
            folderName: oldInvite.folderName, sourceName: oldInvite.sourceName,
            sourceInstallationID: oldInvite.sourceInstallationID, sourceSyncthingDeviceID: sourceDeviceID,
            readOnlyInvite: rotatedInvite, readWriteInvite: nil, acceptedInvite: nil,
            activePermission: .readOnly, acceptsNewRecipients: true, generation: 2,
            revokedSyncthingDeviceIDs: [], enrollments: [
                ShareEnrollment(
                    id: UUID(), recipientInstallationID: oldProof.recipientInstallationID,
                    recipientName: "Existing Recipient", recipientPublicKey: oldProof.recipientPublicKey,
                    recipientSyncthingDeviceID: oldProof.recipientSyncthingDeviceID,
                    intendedPermission: .readOnly, state: .active, joinedAt: start,
                    revokedAt: nil, lastProofNonce: oldProof.nonce, lastUpdatedAt: start, proof: oldProof
                )
            ]
        )
        XCTAssertEqual(share.enrollments.first?.state, .active)
        XCTAssertNil(share.permission(forVariantID: oldInvite.variantID))
        XCTAssertThrowsError(try SharePolicy.validateEnrollment(
            proof: oldProof, invite: rotatedInvite, share: share, now: start.addingTimeInterval(1)
        ))
        share.revokedSyncthingDeviceIDs = [oldProof.recipientSyncthingDeviceID]
        XCTAssertEqual(share.enrollments.first?.state, .active)
    }

    func testSharePolicyReadOnlyAndReadWriteActivationSemantics() throws {
        let key = Curve25519.Signing.PrivateKey()
        let shareID = UUID()
        let ro = try ShareInvite(
            shareID: shareID, permission: .readOnly, syncthingFolderID: "share-folder",
            folderName: "Media", sourceName: "Source", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: sourceDeviceID, sourcePrivateKey: key
        )
        let rw = try ShareInvite(
            shareID: shareID, permission: .readWrite, syncthingFolderID: "share-folder",
            folderName: "Media", sourceName: "Source", sourceInstallationID: ro.sourceInstallationID,
            sourceSyncthingDeviceID: sourceDeviceID, sourcePrivateKey: key
        )
        var share = ManagedShareRecord(
            id: shareID, folderRecordID: UUID(), syncthingFolderID: "share-folder", folderName: "Media",
            sourceName: "Source", sourceInstallationID: ro.sourceInstallationID, sourceSyncthingDeviceID: sourceDeviceID,
            readOnlyInvite: ro, readWriteInvite: rw, acceptedInvite: nil, activePermission: .readOnly,
            acceptsNewRecipients: true, generation: 1, revokedSyncthingDeviceIDs: [], enrollments: []
        )
        XCTAssertEqual(share.sourceMode, .sendOnly)
        XCTAssertTrue(share.canAccept(.readOnly))
        XCTAssertFalse(share.canAccept(.readWrite))
        share.activePermission = .readWrite
        XCTAssertEqual(share.sourceMode, .sendReceive)
        XCTAssertTrue(share.canAccept(.readWrite))
        XCTAssertEqual(SharePolicy.recipientFolderMode(for: .readOnly), "receiveonly")
    }

    func testDestinationSafetyRejectsNonEmptyDuplicateAndNestedPaths() throws {
        let root = temporaryDirectoryURL()
        let existing = root.appendingPathComponent("existing", isDirectory: true)
        let child = existing.appendingPathComponent("child", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        try Data("content".utf8).write(to: existing.appendingPathComponent("file.txt"))
        XCTAssertThrowsError(try SyncPathValidator.validateDestination(existing, against: []))
        XCTAssertThrowsError(try SyncPathValidator.validateDestination(child, against: [existing]))
        let empty = root.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertNoThrow(try SyncPathValidator.validateDestination(empty, against: [existing]))
        try Data().write(to: empty.appendingPathComponent(".DS_Store"))
        XCTAssertNoThrow(try SyncPathValidator.validateDestination(empty, against: [existing]))
    }

    func testRealV1FixtureMigratesAndPersistsV2() async throws {
        let fixtureURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/configuration-v1.json")
        let directory = temporaryDirectoryURL()
        let configurationURL = directory.appendingPathComponent("configuration.json")
        try Data(contentsOf: fixtureURL).write(to: configurationURL)
        let store = SyncConfigurationStore(fileURL: configurationURL)
        let migrated = try await store.load()
        XCTAssertEqual(migrated.version, SyncConfiguration.currentVersion)
        XCTAssertEqual(migrated.folders.count, 1)
        XCTAssertTrue(migrated.shares.isEmpty)
        let persisted = try JSONSerialization.jsonObject(with: Data(contentsOf: configurationURL)) as? [String: Any]
        XCTAssertEqual(persisted?["version"] as? Int, SyncConfiguration.currentVersion)
        XCTAssertTrue(FileManager.default.fileExists(atPath: configurationURL.appendingPathExtension("backup").path))
    }

    func testConfigurationUpdateDoesNotLoseOverlappingMutations() async throws {
        let URL = temporaryDirectoryURL().appendingPathComponent("configuration.json")
        let first = SyncConfigurationStore(fileURL: URL)
        let second = SyncConfigurationStore(fileURL: URL)
        async let left: SyncConfiguration = first.update { configuration in
            configuration.preferences.isHomeHub = true
        }
        async let right: SyncConfiguration = second.update { configuration in
            configuration.preferences.backgroundSyncEnabled = true
        }
        _ = try await (left, right)
        let final = try await SyncConfigurationStore(fileURL: URL).load()
        XCTAssertTrue(final.preferences.isHomeHub)
        XCTAssertTrue(final.preferences.backgroundSyncEnabled)
    }

    func testRecipientNamesAreDistinctAndCarryNoAddresses() {
        // The announcements a source Mac actually saw: a MacBook's LAN hostname, a
        // Simulator borrowing the source's tailnet hostname, and an iPhone's
        // Syncthing reporting "localhost".
        let local = "studiomac.tail0a1b2c.ts.net"
        XCTAssertEqual(ShareRecipientName.displayName(announced: "Alexs-Air.lan", localName: local), "Alexs-Air")
        XCTAssertEqual(ShareRecipientName.displayName(announced: local, localName: local), ShareRecipientName.unnamed)
        XCTAssertEqual(ShareRecipientName.displayName(announced: "localhost", localName: local), ShareRecipientName.unnamed)
        XCTAssertEqual(ShareRecipientName.displayName(announced: "iPhone", localName: local), "iPhone")
        XCTAssertEqual(ShareRecipientName.displayName(announced: "Alex's MacBook Air"), "Alex's MacBook Air")

        // Addresses, blanks and the old placeholder never become a label.
        for uninformative in [nil, "", "  \n", "192.168.1.20", "fe80::1", "localhost.localdomain", "Shared Mac"] {
            XCTAssertEqual(ShareRecipientName.displayName(announced: uninformative), ShareRecipientName.unnamed, "\(String(describing: uninformative))")
        }
        XCTAssertEqual(
            ShareRecipientName.displayName(announced: String(repeating: "A", count: 200)).count,
            ShareRecipientName.maximumLength
        )

        // The short ID is Syncthing's seven-character prefix, never the full ID.
        let first = generatedDeviceID(seed: 1)
        let second = generatedDeviceID(seed: 2)
        XCTAssertEqual(ShareRecipientName.shortDeviceID(first), String(first.prefix(7)))
        XCTAssertNotEqual(ShareRecipientName.shortDeviceID(first), ShareRecipientName.shortDeviceID(second))
        XCTAssertEqual(ShareRecipientName.shortDeviceID(first).count, 7)
    }

    func testRecipientLabelRefreshRepairsPlaceholderWithoutLosingRealNames() {
        // Legacy rows are repaired, even when nothing better is known.
        XCTAssertEqual(ShareRecipientName.refreshed(current: "Shared Mac", announced: "Alexs-Air.lan", localName: nil), "Alexs-Air")
        XCTAssertEqual(ShareRecipientName.refreshed(current: "Shared Mac", announced: "localhost", localName: nil), ShareRecipientName.unnamed)
        // A fresh, real hello name replaces a generic label.
        XCTAssertEqual(ShareRecipientName.refreshed(current: ShareRecipientName.unnamed, announced: "iPhone", localName: nil), "iPhone")
        // An uninformative hello never erases a real name, and no change is no write.
        XCTAssertNil(ShareRecipientName.refreshed(current: "iPhone", announced: "localhost", localName: nil))
        XCTAssertNil(ShareRecipientName.refreshed(current: "iPhone", announced: "iPhone", localName: nil))
        XCTAssertNil(ShareRecipientName.refreshed(current: ShareRecipientName.unnamed, announced: "", localName: nil))
    }

    private func temporaryDirectoryURL() -> URL {
        TestScratch.makeDirectory()
    }

    private func generatedDeviceID(seed: Int) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        let payloads = (0..<4).map { group in
            (0..<13).map { index in alphabet[(seed + group * 3 + index) % alphabet.count] }
        }
        let groups = payloads.map { payload -> String in
            var factor = 1
            var sum = 0
            for character in payload.reversed() {
                let value = alphabet.firstIndex(of: character) ?? 0
                let addend = factor * value
                factor = factor == 2 ? 1 : 2
                sum += addend / 32 + addend % 32
            }
            let check = alphabet[(32 - sum % 32) % 32]
            return String(payload) + String(check)
        }
        let compact = groups.joined()
        return stride(from: 0, to: compact.count, by: 7).map { offset in
            let start = compact.index(compact.startIndex, offsetBy: offset)
            let end = compact.index(start, offsetBy: 7)
            return String(compact[start..<end])
        }.joined(separator: "-")
    }
}
