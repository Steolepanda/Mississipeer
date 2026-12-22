import CryptoKit
import PeerSyncKit
import XCTest
@testable import Mississipeer

/// Covers the enrollment pipeline with a scripted Syncthing and an in-memory
/// configuration. These rules run on Mac helpers and iPhones alike (DEC-0029).
final class ShareEnrollmentEngineTests: XCTestCase {
    private let sourceID = "AEAQCAI-BAEAQCA-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC"
    private let recipientID = "AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC-CAIBAEA-QCAIBA7"
    private let folderID = "ms-enrollment-test"
    private let sourceKey = Curve25519.Signing.PrivateKey()
    private let recipientKey = Curve25519.Signing.PrivateKey()
    private let folderRecordID = UUID()
    private let shareID = UUID()

    // MARK: - Fixtures

    private func makeInvite(
        permission: SharePermission = .readOnly,
        capability: Data? = nil,
        shareID: UUID? = nil,
        folderID: String? = nil
    ) throws -> ShareInvite {
        let shareID = shareID ?? self.shareID
        let folderID = folderID ?? self.folderID
        if let capability {
            return try ShareInvite(
                shareID: shareID, permission: permission, syncthingFolderID: folderID,
                folderName: "Holiday", sourceName: "iPhone", sourceInstallationID: UUID(),
                sourceSyncthingDeviceID: sourceID, sourcePrivateKey: sourceKey, capability: capability
            )
        }
        return try ShareInvite(
            shareID: shareID, permission: permission, syncthingFolderID: folderID,
            folderName: "Holiday", sourceName: "iPhone", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: sourceID, sourcePrivateKey: sourceKey
        )
    }

    private func makeSourceShare(
        invite: ShareInvite,
        accepting: Bool = true,
        revoked: [String] = [],
        enrollments: [ShareEnrollment] = []
    ) -> ManagedShareRecord {
        ManagedShareRecord(
            id: shareID, folderRecordID: folderRecordID, syncthingFolderID: folderID,
            folderName: "Holiday", sourceName: "iPhone", sourceInstallationID: invite.sourceInstallationID,
            sourceSyncthingDeviceID: sourceID, readOnlyInvite: invite, readWriteInvite: nil, acceptedInvite: nil,
            activePermission: .readOnly, acceptsNewRecipients: accepting, generation: 1,
            revokedSyncthingDeviceIDs: revoked, enrollments: enrollments
        )
    }

    private func makeProof(invite: ShareInvite, issuedAt: Date = Date(), expiresAt: Date? = nil) throws -> ShareJoinProof {
        try ShareJoinProof.make(
            invite: invite, recipientInstallationID: UUID(), recipientSyncthingDeviceID: recipientID,
            recipientPrivateKey: recipientKey, issuedAt: issuedAt, expiresAt: expiresAt
        )
    }

    private func pendingEnrollment(proof: ShareJoinProof) -> ShareEnrollment {
        ShareEnrollment(
            id: UUID(), recipientInstallationID: proof.recipientInstallationID, recipientName: "iPad",
            recipientPublicKey: proof.recipientPublicKey, recipientSyncthingDeviceID: recipientID,
            intendedPermission: .readOnly, state: .pending, joinedAt: nil, revokedAt: nil,
            lastProofNonce: proof.nonce, lastUpdatedAt: Date(), proof: proof
        )
    }

    private func makeSource(
        share: ManagedShareRecord,
        pendingLabel: String? = nil,
        folderDevices: [String]? = nil
    ) -> (ShareEnrollmentEngine<FakeAccess>, FakeAccess, FakeSyncthing) {
        let access = FakeAccess(document: FakeDocument(
            shares: [share],
            folders: [folderRecordID: ShareEnrollmentFolderFacts(
                name: "Holiday", path: "/managed/Holiday", syncthingType: "sendonly", sharedWithSyncthingDeviceIDs: []
            )]
        ), identity: ShareSigningIdentity(installationID: UUID(), privateKey: recipientKey))
        let rest = FakeSyncthing(localID: sourceID)
        rest.folders = [[
            "id": folderID, "label": "Holiday", "path": "/managed/Holiday", "type": "sendonly",
            "devices": (folderDevices ?? [sourceID]).map { ["deviceID": $0] }, "paused": false
        ]]
        if let pendingLabel {
            rest.pendingFolders = [folderID: ["offeredBy": [recipientID: ["label": pendingLabel]]]]
        }
        return (ShareEnrollmentEngine(access: access, rest: rest), access, rest)
    }

    private func enrollmentStates(_ access: FakeAccess) -> [ShareEnrollmentState] {
        access.document.shares.first?.enrollments.map(\.state) ?? []
    }

    // MARK: - Admission

    func testValidProofBecomesActiveAndAddsOnlyThatDevice() async throws {
        let invite = try makeInvite()
        let label = try makeProof(invite: invite).encodedPendingLabel()
        let (engine, access, rest) = makeSource(share: makeSourceShare(invite: invite), pendingLabel: label)

        try await engine.processPendingShareEnrollments()

        XCTAssertEqual(enrollmentStates(access), [.active])
        XCTAssertEqual(access.document.members[folderRecordID], [recipientID])
        XCTAssertEqual(Set(rest.folderDeviceIDs(folderID)), [sourceID, recipientID])
        XCTAssertEqual(rest.folders.first?["path"] as? String, "/managed/Holiday")
    }

    func testWrongCapabilityIsRejectedWithoutSharingTheFolder() async throws {
        let invite = try makeInvite()
        let forged = try makeInvite(capability: Data(repeating: 7, count: 32))
        var proof = try makeProof(invite: forged)
        proof.variantID = invite.variantID
        // Re-sign so only the capability MAC is wrong.
        proof.signature = try recipientKey.signature(for: proof.canonicalUnsignedData())
        let (engine, access, rest) = makeSource(
            share: makeSourceShare(invite: invite),
            pendingLabel: try proof.encodedPendingLabel()
        )

        try await engine.processPendingShareEnrollments()

        XCTAssertTrue(enrollmentStates(access).isEmpty)
        XCTAssertEqual(rest.folderDeviceIDs(folderID), [sourceID])
        XCTAssertTrue(rest.didDelete("rest/cluster/pending/folders"))
    }

    func testBadSignatureIsRejected() async throws {
        let invite = try makeInvite()
        var proof = try makeProof(invite: invite)
        proof.signature = Data(repeating: 1, count: 64)
        let (engine, access, rest) = makeSource(
            share: makeSourceShare(invite: invite),
            pendingLabel: try proof.encodedPendingLabel()
        )

        try await engine.processPendingShareEnrollments()

        XCTAssertTrue(enrollmentStates(access).isEmpty)
        XCTAssertEqual(rest.folderDeviceIDs(folderID), [sourceID])
    }

    func testRevokedDeviceIsRefused() async throws {
        let invite = try makeInvite()
        let label = try makeProof(invite: invite).encodedPendingLabel()
        let (engine, access, rest) = makeSource(
            share: makeSourceShare(invite: invite, revoked: [recipientID]),
            pendingLabel: label
        )

        try await engine.processPendingShareEnrollments()

        XCTAssertTrue(enrollmentStates(access).isEmpty)
        XCTAssertEqual(rest.folderDeviceIDs(folderID), [sourceID])
        XCTAssertTrue(rest.didDelete("rest/cluster/pending/folders"))
    }

    func testStoppedShareRefusesNewDevice() async throws {
        let invite = try makeInvite()
        let label = try makeProof(invite: invite).encodedPendingLabel()
        let (engine, access, rest) = makeSource(
            share: makeSourceShare(invite: invite, accepting: false),
            pendingLabel: label
        )

        try await engine.processPendingShareEnrollments()

        XCTAssertTrue(enrollmentStates(access).isEmpty)
        XCTAssertEqual(rest.folderDeviceIDs(folderID), [sourceID])
    }

    func testStoppingWhileAdmittingStillRefusesAtTheFinalGate() async throws {
        let invite = try makeInvite()
        let label = try makeProof(invite: invite).encodedPendingLabel()
        let (engine, access, rest) = makeSource(share: makeSourceShare(invite: invite), pendingLabel: label)
        // The owner taps Stop between the folder PUT and activation.
        rest.onFolderPut = { access.setAccepting(false) }

        try await engine.processPendingShareEnrollments()

        XCTAssertEqual(enrollmentStates(access), [.rejected])
        XCTAssertNil(access.document.members[folderRecordID])
        XCTAssertEqual(rest.folderDeviceIDs(folderID), [sourceID])
    }

    func testExpiredOfferIsIgnoredAndNotAdmitted() async throws {
        let invite = try makeInvite()
        let label = try makeProof(invite: invite, expiresAt: Date().addingTimeInterval(1)).encodedPendingLabel()
        try await Task.sleep(for: .seconds(2))
        let (engine, access, rest) = makeSource(share: makeSourceShare(invite: invite), pendingLabel: label)

        try await engine.processPendingShareEnrollments()

        XCTAssertTrue(enrollmentStates(access).isEmpty)
        XCTAssertEqual(rest.folderDeviceIDs(folderID), [sourceID])
    }

    // MARK: - Interrupted admission

    func testInterruptedAdmissionWithAValidProofFinishesOnRecovery() async throws {
        let invite = try makeInvite()
        let proof = try makeProof(invite: invite)
        let share = makeSourceShare(invite: invite, enrollments: [pendingEnrollment(proof: proof)])
        let (engine, access, rest) = makeSource(share: share)

        try await engine.processPendingShareEnrollments()

        XCTAssertEqual(enrollmentStates(access), [.active])
        XCTAssertEqual(Set(rest.folderDeviceIDs(folderID)), [sourceID, recipientID])
    }

    func testExpiredInterruptedAdmissionIsDroppedSoAFreshProofCanJoin() async throws {
        let invite = try makeInvite()
        let stale = try makeProof(
            invite: invite,
            issuedAt: Date().addingTimeInterval(-3_600),
            expiresAt: Date().addingTimeInterval(-3_000)
        )
        let share = makeSourceShare(invite: invite, enrollments: [pendingEnrollment(proof: stale)])
        // The folder PUT may already have happened before the app was suspended.
        let (engine, access, rest) = makeSource(share: share, folderDevices: [sourceID, recipientID])

        try await engine.processPendingShareEnrollments()

        XCTAssertTrue(enrollmentStates(access).isEmpty, "Must be dropped, not rejected: rejected blocks the device for good")
        XCTAssertEqual(rest.folderDeviceIDs(folderID), [sourceID])

        rest.pendingFolders = [folderID: ["offeredBy": [recipientID: ["label": try makeProof(invite: invite).encodedPendingLabel()]]]]
        try await engine.processPendingShareEnrollments()

        XCTAssertEqual(enrollmentStates(access), [.active])
        XCTAssertEqual(Set(rest.folderDeviceIDs(folderID)), [sourceID, recipientID])
    }

    func testMalformedInterruptedAdmissionIsRejectedNotDropped() async throws {
        let invite = try makeInvite()
        var proof = try makeProof(invite: invite)
        // validateShape reports a wrong-length nonce as `.expired`.
        proof.nonce = Data(repeating: 1, count: 4)
        let share = makeSourceShare(invite: invite, enrollments: [pendingEnrollment(proof: proof)])
        let (engine, access, _) = makeSource(share: share, folderDevices: [sourceID, recipientID])

        try await engine.processPendingShareEnrollments()

        XCTAssertEqual(enrollmentStates(access), [.rejected])
    }

    func testInterruptedAdmissionForAStoppedShareIsStillRejected() async throws {
        let invite = try makeInvite()
        let proof = try makeProof(invite: invite)
        let share = makeSourceShare(invite: invite, accepting: false, enrollments: [pendingEnrollment(proof: proof)])
        let (engine, access, rest) = makeSource(share: share, folderDevices: [sourceID, recipientID])

        try await engine.processPendingShareEnrollments()

        XCTAssertEqual(enrollmentStates(access), [.rejected])
        XCTAssertEqual(rest.folderDeviceIDs(folderID), [sourceID])
    }

    // MARK: - Provisional devices

    func testUnknownDeviceIsAdmittedWithNoFoldersOnlyWhileAShareAccepts() async throws {
        let invite = try makeInvite()
        let (accepting, acceptingAccess, acceptingREST) = makeSource(share: makeSourceShare(invite: invite))
        acceptingREST.pendingDevices = [recipientID: ["name": "iPad"]]

        try await accepting.processPendingShareEnrollments()

        XCTAssertEqual(acceptingAccess.document.provisionalShareDevices.map(\.syncthingDeviceID), [recipientID])
        XCTAssertTrue(acceptingREST.configuredDeviceIDs.contains(recipientID))
        XCTAssertEqual(acceptingREST.folderDeviceIDs(folderID), [sourceID])

        let (stopped, stoppedAccess, stoppedREST) = makeSource(share: makeSourceShare(invite: invite, accepting: false))
        stoppedREST.pendingDevices = [recipientID: ["name": "iPad"]]

        try await stopped.processPendingShareEnrollments()

        XCTAssertTrue(stoppedAccess.document.provisionalShareDevices.isEmpty)
        XCTAssertFalse(stoppedREST.configuredDeviceIDs.contains(recipientID))
        XCTAssertTrue(stoppedREST.didDelete("rest/cluster/pending/devices"))
    }

    // MARK: - Revocation

    func testRevocationRemovesTheDeviceAndDeletesNoFolder() async throws {
        let invite = try makeInvite()
        let (engine, _, rest) = makeSource(
            share: makeSourceShare(invite: invite, revoked: [recipientID]),
            folderDevices: [sourceID, recipientID]
        )
        rest.devices = [["deviceID": recipientID, "name": "iPad"]]

        try await engine.reconcileRevokedSharePeers()

        XCTAssertEqual(rest.folderDeviceIDs(folderID), [sourceID])
        XCTAssertFalse(rest.configuredDeviceIDs.contains(recipientID))
        XCTAssertFalse(rest.deletedPaths.contains { $0.hasPrefix("rest/config/folders") })
        XCTAssertEqual(rest.folders.count, 1)
    }

    // MARK: - Recipient proof refresh

    private func makeRecipient(
        invite: ShareInvite,
        label: String,
        remoteState: String,
        paused: Bool = false
    ) -> (ShareEnrollmentEngine<FakeAccess>, FakeSyncthing) {
        let share = ManagedShareRecord(
            id: shareID, folderRecordID: folderRecordID, syncthingFolderID: folderID, folderName: "Holiday",
            sourceName: "iPhone", sourceInstallationID: invite.sourceInstallationID, sourceSyncthingDeviceID: sourceID,
            readOnlyInvite: nil, readWriteInvite: nil, acceptedInvite: invite, activePermission: .readOnly,
            acceptsNewRecipients: false, generation: 1, revokedSyncthingDeviceIDs: [], enrollments: []
        )
        let access = FakeAccess(
            document: FakeDocument(shares: [share], folders: [:]),
            identity: ShareSigningIdentity(installationID: UUID(), privateKey: recipientKey)
        )
        let rest = FakeSyncthing(localID: recipientID)
        rest.folders = [[
            "id": folderID, "label": label, "path": "/managed/Holiday", "type": "receiveonly",
            "devices": [["deviceID": recipientID], ["deviceID": sourceID]], "paused": paused,
            "order": "smallestFirst", "rescanIntervalS": 3600
        ]]
        rest.remoteState = remoteState
        return (ShareEnrollmentEngine(access: access, rest: rest), rest)
    }

    private func makeRecipientPair(
        first: ShareInvite, firstLabel: String,
        second: ShareInvite, secondLabel: String,
        secondShareID: UUID
    ) -> (ShareEnrollmentEngine<FakeAccess>, FakeAccess, FakeSyncthing) {
        func record(_ invite: ShareInvite, id: UUID) -> ManagedShareRecord {
            ManagedShareRecord(
                id: id, folderRecordID: UUID(), syncthingFolderID: invite.syncthingFolderID, folderName: "Holiday",
                sourceName: "iPhone", sourceInstallationID: invite.sourceInstallationID, sourceSyncthingDeviceID: sourceID,
                readOnlyInvite: nil, readWriteInvite: nil, acceptedInvite: invite, activePermission: .readOnly,
                acceptsNewRecipients: false, generation: 1, revokedSyncthingDeviceIDs: [], enrollments: []
            )
        }
        let access = FakeAccess(
            document: FakeDocument(shares: [record(first, id: shareID), record(second, id: secondShareID)], folders: [:]),
            identity: ShareSigningIdentity(installationID: UUID(), privateKey: recipientKey)
        )
        let rest = FakeSyncthing(localID: recipientID)
        rest.folders = [(first, firstLabel), (second, secondLabel)].map { invite, label in
            ["id": invite.syncthingFolderID, "label": label, "path": "/managed/x", "type": "receiveonly",
             "devices": [["deviceID": recipientID], ["deviceID": sourceID]], "paused": false]
        }
        rest.remoteState = "notSharing"
        return (ShareEnrollmentEngine(access: access, rest: rest), access, rest)
    }

    func testAgingProofIsReplacedWhenTheSourceReportsNotSharing() async throws {
        let invite = try makeInvite()
        let old = try makeProof(invite: invite, expiresAt: Date().addingTimeInterval(120))
        let (engine, rest) = makeRecipient(invite: invite, label: try old.encodedPendingLabel(), remoteState: "notSharing")

        try await engine.refreshRecipientProofs()

        let label = try XCTUnwrap(rest.folders.first?["label"] as? String)
        let fresh = try ShareJoinProof.decodePendingLabel(label)
        XCTAssertNotEqual(fresh.nonce, old.nonce)
        XCTAssertGreaterThan(fresh.expiresAt, old.expiresAt)
        XCTAssertEqual(fresh.recipientSyncthingDeviceID, recipientID)
        XCTAssertEqual(fresh.recipientPublicKey, recipientKey.publicKey.rawRepresentation)
        XCTAssertNoThrow(try fresh.verify(invite: invite, expectedSourceSyncthingDeviceID: sourceID))
        XCTAssertEqual(rest.folders.first?["paused"] as? Bool, false)
        // The record is rewritten whole, so everything else must survive.
        XCTAssertEqual(rest.folders.first?["path"] as? String, "/managed/Holiday")
        XCTAssertEqual(rest.folders.first?["type"] as? String, "receiveonly")
        XCTAssertEqual(rest.folders.first?["order"] as? String, "smallestFirst")
        XCTAssertEqual(Set(rest.folderDeviceIDs(folderID)), [recipientID, sourceID])
    }

    func testExpiredProofIsReplacedOnceTheSourceIsBack() async throws {
        let invite = try makeInvite()
        let old = try makeProof(invite: invite)
        let (engine, rest) = makeRecipient(invite: invite, label: try old.encodedPendingLabel(), remoteState: "notSharing")

        try await engine.refreshRecipientProofs(now: Date().addingTimeInterval(3_600))

        XCTAssertEqual(rest.folderPausedWrites, [true, false], "Only a pause re-announces a changed label")
        let label = try XCTUnwrap(rest.folders.first?["label"] as? String)
        XCTAssertNotEqual(try ShareJoinProof.decodePendingLabel(label).nonce, old.nonce)
    }

    func testNothingIsRewrittenUnlessTheSourceReportsNotSharing() async throws {
        let invite = try makeInvite()
        let aged = try makeProof(invite: invite, expiresAt: Date().addingTimeInterval(120))
        for state in ["valid", "unknown", "paused"] {
            let (engine, rest) = makeRecipient(invite: invite, label: try aged.encodedPendingLabel(), remoteState: state)
            try await engine.refreshRecipientProofs()
            XCTAssertTrue(rest.putPaths.isEmpty, "remoteState \(state) must not touch an admitted or absent peer's folder")
        }
    }

    func testAFreshProofAPausedFolderAndAnExpiredKeyAreLeftAlone() async throws {
        let invite = try makeInvite()
        let (freshEngine, freshREST) = makeRecipient(
            invite: invite, label: try makeProof(invite: invite).encodedPendingLabel(), remoteState: "notSharing"
        )
        try await freshEngine.refreshRecipientProofs()
        XCTAssertTrue(freshREST.putPaths.isEmpty)

        let aged = try makeProof(invite: invite, expiresAt: Date().addingTimeInterval(120))
        let (pausedEngine, pausedREST) = makeRecipient(
            invite: invite, label: try aged.encodedPendingLabel(), remoteState: "notSharing", paused: true
        )
        try await pausedEngine.refreshRecipientProofs()
        XCTAssertTrue(pausedREST.putPaths.isEmpty)

        let (lateEngine, lateREST) = makeRecipient(
            invite: invite, label: try aged.encodedPendingLabel(), remoteState: "notSharing"
        )
        try await lateEngine.refreshRecipientProofs(now: invite.expiresAt.addingTimeInterval(60))
        XCTAssertTrue(lateREST.putPaths.isEmpty, "An expired key must not produce new proofs")
    }

    func testOneFailingFolderDoesNotStopOtherProofsRefreshing() async throws {
        let firstInvite = try makeInvite()
        let secondShareID = UUID()
        let secondFolderID = "ms-enrollment-second"
        let secondInvite = try makeInvite(shareID: secondShareID, folderID: secondFolderID)
        let aged = try makeProof(invite: firstInvite, expiresAt: Date().addingTimeInterval(120))
        let agedSecond = try makeProof(invite: secondInvite, expiresAt: Date().addingTimeInterval(120))
        let (engine, access, rest) = makeRecipientPair(
            first: firstInvite, firstLabel: try aged.encodedPendingLabel(),
            second: secondInvite, secondLabel: try agedSecond.encodedPendingLabel(),
            secondShareID: secondShareID
        )
        _ = access
        rest.failingCompletionFolderIDs = [folderID]

        try await engine.refreshRecipientProofs()

        XCTAssertEqual(Set(rest.putPaths), ["rest/config/folders/\(secondFolderID)"])
    }

    func testAnExpiredProofLabelIsStillRecognizedAsAProofLabel() throws {
        let invite = try makeInvite()
        let label = try makeProof(invite: invite).encodedPendingLabel()
        XCTAssertTrue(ShareJoinProof.isPendingLabel(label))
        XCTAssertFalse(ShareJoinProof.isPendingLabel("Holiday"))
        XCTAssertThrowsError(try ShareJoinProof.decodePendingLabel(label, now: Date().addingTimeInterval(3_600)))
    }

    // MARK: - Managed folders

    func testCopyingAFolderLeavesTheOriginalAndCopiesNestedFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Source/Nested", isDirectory: true)
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let original = source.appendingPathComponent("a.txt")
        try Data("hello".utf8).write(to: original)

        try ManagedFolderCopier.copyContents(of: root.appendingPathComponent("Source"), into: destination)

        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("Nested/a.txt")), Data("hello".utf8))
        XCTAssertEqual(try Data(contentsOf: original), Data("hello".utf8))
    }

    func testCopyRefusesASourceThatContainsTheDestinationAndSkipsMarkers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        XCTAssertThrowsError(try ManagedFolderCopier.copyContents(of: root, into: destination))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), [])

        let source = root.appendingPathComponent("Source", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent(".stfolder"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: source.appendingPathComponent("keep.txt"))
        try ManagedFolderCopier.copyContents(of: source, into: destination)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["keep.txt"])
    }

    func testTwoDevicesOfTheSameKindKeepTheirLabel() {
        XCTAssertEqual(ShareRecipientName.displayName(announced: "iPhone", localName: "iPhone"), "iPhone")
        XCTAssertEqual(ShareRecipientName.displayName(announced: "Alexs-Air", localName: "Alexs-Air"), ShareRecipientName.unnamed)
    }

    func testRebasingMovesQueuedShareOperationsAndTheirErrors() throws {
        let current = ManagedFolderRoot.directory().appendingPathComponent("Queued", isDirectory: true)
        guard let stale = ApplicationContainerPathTestSupport.staleVersion(of: current) else {
            throw XCTSkip("Container rebasing applies only inside an app container.")
        }
        var configuration = SyncConfiguration()
        let operation = SharePendingOperation.create(stale)
        configuration.pendingShareOperations = [operation]
        configuration.pendingShareOperationErrors = [operation.id: "failed"]

        let rebased = configuration.rebasedForCurrentContainer()

        let moved = try XCTUnwrap(rebased.pendingShareOperations.first)
        XCTAssertEqual(moved.id, SharePendingOperation.create(current).id)
        XCTAssertEqual(rebased.pendingShareOperationErrors[moved.id], "failed")
        XCTAssertNil(rebased.pendingShareOperationErrors[operation.id])
    }

    func testBackupPolicyExcludesJoinedFoldersAndKeepsPhoneOriginatedOnes() throws {
        // A private Documents directory: on a Mac the real one may be in iCloud
        // Drive, which applies backup flags asynchronously, and a test must not
        // touch the user's files.
        let documents = FileManager.default.temporaryDirectory
            .appendingPathComponent("backup-policy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: documents) }
        let fileManager = DocumentsOverrideFileManager(documents: documents)
        let invite = try makeInvite()
        let joined = try ManagedFolderRoot.makeDestination(named: "Joined \(UUID().uuidString.prefix(8))", fileManager: fileManager)
        let created = try ManagedFolderRoot.makeDestination(named: "Created \(UUID().uuidString.prefix(8))", backedUp: true, fileManager: fileManager)
        defer {
            try? FileManager.default.removeItem(at: joined)
            try? FileManager.default.removeItem(at: created)
        }
        func record(_ URL: URL) -> ManagedSyncFolderRecord {
            ManagedSyncFolderRecord(
                id: UUID(), syncthingFolderID: UUID().uuidString, libraryID: nil, name: URL.lastPathComponent,
                localURL: URL, mode: .sendOnly, sharedWithSyncthingDeviceIDs: [], isControlFolder: false, createdAt: Date()
            )
        }
        let joinedRecord = record(joined)
        let createdRecord = record(created)
        var configuration = SyncConfiguration()
        configuration.folders = [joinedRecord, createdRecord]
        var recipient = makeSourceShare(invite: invite)
        recipient.readOnlyInvite = nil
        recipient.acceptedInvite = invite
        recipient.folderRecordID = joinedRecord.id
        var source = makeSourceShare(invite: invite)
        source.folderRecordID = createdRecord.id
        configuration.shares = [recipient, source]
        // Upgrading from DEC-0025: the root is flagged and one disconnected folder
        // has no record. Its files were excluded and must stay so.
        let disconnected = try ManagedFolderRoot.makeDestination(named: "Left \(UUID().uuidString.prefix(8))", backedUp: true, fileManager: fileManager)
        defer { try? FileManager.default.removeItem(at: disconnected) }
        var flaggedRoot = ManagedFolderRoot.directory(fileManager: fileManager)
        var flagged = URLResourceValues()
        flagged.isExcludedFromBackup = true
        try flaggedRoot.setResourceValues(flagged)

        ManagedFolderRoot.applyBackupPolicy(configuration, fileManager: fileManager)

        func isExcluded(_ URL: URL) throws -> Bool {
            var fresh = URL
            fresh.removeAllCachedResourceValues()
            return try XCTUnwrap(fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup)
        }
        XCTAssertTrue(try isExcluded(joined))
        XCTAssertFalse(try isExcluded(created))
        XCTAssertTrue(try isExcluded(disconnected))
        XCTAssertFalse(try isExcluded(ManagedFolderRoot.directory(fileManager: fileManager)))
    }
}

private enum ApplicationContainerPathTestSupport {
    /// The same path under a different application UUID, as after an app update.
    static func staleVersion(of url: URL) -> URL? {
        let marker = "/Containers/Data/Application/"
        guard let range = url.path.range(of: marker) else { return nil }
        let rest = url.path[range.upperBound...]
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        return URL(fileURLWithPath: String(url.path[..<range.upperBound]) + UUID().uuidString + String(rest[slash...]), isDirectory: true)
    }
}

// MARK: - Fakes

struct FakeDocument: ShareEnrollmentDocument {
    var shares: [ManagedShareRecord]
    var provisionalShareDevices: [ShareProvisionalDevice] = []
    var pairedSyncthingDeviceIDs: Set<String> = []
    var folders: [UUID: ShareEnrollmentFolderFacts]
    var members: [UUID: [String]] = [:]

    func shareFolderFacts(recordID: UUID) -> ShareEnrollmentFolderFacts? { folders[recordID] }

    mutating func addShareMember(_ deviceID: String, toFolderRecordID recordID: UUID) {
        members[recordID, default: []].append(deviceID)
        guard folders[recordID]?.sharedWithSyncthingDeviceIDs.contains(deviceID) == false else { return }
        folders[recordID]?.sharedWithSyncthingDeviceIDs.append(deviceID)
    }

    mutating func removeShareMember(_ deviceID: String, fromFolderRecordID recordID: UUID) {
        members[recordID]?.removeAll { $0 == deviceID }
        folders[recordID]?.sharedWithSyncthingDeviceIDs.removeAll { $0 == deviceID }
    }
}

final class FakeAccess: ShareEnrollmentConfigurationAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: FakeDocument
    private let identity: ShareSigningIdentity

    init(document: FakeDocument, identity: ShareSigningIdentity) {
        stored = document
        self.identity = identity
    }

    var document: FakeDocument {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func update(_ body: (inout FakeDocument) -> Void) { lock.withLock { body(&stored) } }

    func setAccepting(_ accepting: Bool) {
        lock.lock()
        defer { lock.unlock() }
        stored.shares[0].acceptsNewRecipients = accepting
    }

    func load() async -> FakeDocument? { lock.withLock { stored } }

    func mutate<Result: Sendable>(
        _ body: @escaping @Sendable (inout FakeDocument) throws -> Result
    ) async throws -> Result {
        try lock.withLock {
            // Copy first: as with the real stores, a throwing mutation saves nothing.
            var copy = stored
            let result = try body(&copy)
            stored = copy
            return result
        }
    }

    func signingIdentity() async throws -> ShareSigningIdentity? { identity }
}

final class FakeSyncthing: ShareEnrollmentREST, @unchecked Sendable {
    private let lock = NSLock()
    private let localID: String
    var folders: [[String: Any]] = []
    var devices: [[String: Any]] = []
    var pendingFolders: [String: Any] = [:]
    var pendingDevices: [String: Any] = [:]
    var remoteState = "unknown"
    var failingCompletionFolderIDs: Set<String> = []
    var folderPausedWrites: [Bool] = []
    var putPaths: [String] = []
    var deletedPaths: [String] = []
    var onFolderPut: (() -> Void)?

    init(localID: String) {
        self.localID = localID
    }

    var configuredDeviceIDs: [String] { devices.compactMap { $0["deviceID"] as? String } }

    func folderDeviceIDs(_ id: String) -> [String] {
        let folder = folders.first { $0["id"] as? String == id }
        return ((folder?["devices"] as? [[String: Any]]) ?? []).compactMap { $0["deviceID"] as? String }
    }

    func didDelete(_ path: String) -> Bool { deletedPaths.contains(path) }

    func get(_ path: String, query: [URLQueryItem]) async throws -> Data {
        try lock.withLock {
            let value: Any
            switch path {
            case "rest/system/status": value = ["myID": localID]
            case "rest/cluster/pending/folders": value = pendingFolders
            case "rest/cluster/pending/devices": value = pendingDevices
            case "rest/config/folders": value = folders
            case "rest/config/devices": value = devices
            case "rest/db/completion":
                if let folder = query.first(where: { $0.name == "folder" })?.value,
                   failingCompletionFolderIDs.contains(folder) { throw URLError(.timedOut) }
                value = ["remoteState": remoteState]
            default: throw URLError(.badURL)
            }
            return try JSONSerialization.data(withJSONObject: value)
        }
    }

    func send(_ path: String, query: [URLQueryItem], method: String, body: Data?) async throws {
        try lock.withLock {
            if method == "DELETE" {
                deletedPaths.append(path)
                if path.hasPrefix("rest/config/devices/") {
                    devices.removeAll { "rest/config/devices/\($0["deviceID"] as? String ?? "")" == path }
                }
                if path.hasPrefix("rest/config/folders/") {
                    folders.removeAll { "rest/config/folders/\($0["id"] as? String ?? "")" == path }
                }
                if path == "rest/cluster/pending/folders" { pendingFolders = [:] }
                return
            }
            putPaths.append(path)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(body)) as? [String: Any])
            if path.hasPrefix("rest/config/devices/") {
                devices.append(object)
            } else if path.hasPrefix("rest/config/folders/") {
                folders.removeAll { $0["id"] as? String == object["id"] as? String }
                folders.append(object)
                folderPausedWrites.append(object["paused"] as? Bool ?? false)
                pendingFolders = [:]
                onFolderPut?()
            }
        }
    }
}

/// Points `.documentDirectory` at a private directory for tests.
private final class DocumentsOverrideFileManager: FileManager {
    private let documents: URL

    init(documents: URL) {
        self.documents = documents
        super.init()
    }

    override func urls(for directory: FileManager.SearchPathDirectory, in domainMask: FileManager.SearchPathDomainMask) -> [URL] {
        directory == .documentDirectory ? [documents] : super.urls(for: directory, in: domainMask)
    }
}
