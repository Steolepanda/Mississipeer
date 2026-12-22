import CryptoKit
import PeerSyncKit
import XCTest
@testable import Mississipeer

/// The signed list that lets a share's members sync without its source (DEC-0047).
/// `SelectiveSyncthingIntegrationTests` runs the same code on three real engines.
final class ShareMemberListTests: XCTestCase {
    private let sourceID = "AEAQCAI-BAEAQCA-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC"
    private let firstID = "AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC-CAIBAEA-QCAIBA7"
    private let secondID = "P56IOI7-MZJNU2Y-IQGDREY-DM2MGTI-MGL3BXN-PQ6W5BM-TBBZ4TJ-XZWICQ2"
    private let folderID = "ms-members"
    private let shareID = UUID()
    private let recordID = UUID()
    private let installationID = UUID()
    private let sourceKey = Curve25519.Signing.PrivateKey()
    private var announcementID: String { ShareMemberList.folderID(for: folderID) }

    private func invite(
        shareID: UUID? = nil, folderID: String? = nil, installationID: UUID? = nil, key: Curve25519.Signing.PrivateKey? = nil
    ) throws -> ShareInvite {
        try ShareInvite(
            shareID: shareID ?? self.shareID, permission: .readOnly, syncthingFolderID: folderID ?? self.folderID, folderName: "Holiday",
            sourceName: "Mac", sourceInstallationID: installationID ?? self.installationID,
            sourceSyncthingDeviceID: sourceID, sourcePrivateKey: key ?? sourceKey
        )
    }

    private func share(joined: Bool, enrolled: [String] = []) throws -> ManagedShareRecord {
        let invite = try invite()
        return ManagedShareRecord(
            id: shareID, folderRecordID: recordID, syncthingFolderID: folderID, folderName: "Holiday", sourceName: "Mac",
            sourceInstallationID: invite.sourceInstallationID, sourceSyncthingDeviceID: sourceID,
            readOnlyInvite: joined ? nil : invite, readWriteInvite: nil, acceptedInvite: joined ? invite : nil,
            activePermission: .readOnly, acceptsNewRecipients: !joined, generation: 1, revokedSyncthingDeviceIDs: [],
            enrollments: enrolled.map {
                ShareEnrollment(
                    id: UUID(), recipientInstallationID: UUID(), recipientName: "iPhone", recipientPublicKey: Data(),
                    recipientSyncthingDeviceID: $0, intendedPermission: .readOnly, state: .active, joinedAt: Date(),
                    revokedAt: nil, lastProofNonce: nil, lastUpdatedAt: Date()
                )
            }
        )
    }

    private func make(
        joined: Bool, enrolled: [String] = [], label: String = "Holiday"
    ) throws -> (ShareEnrollmentEngine<FakeAccess>, FakeAccess, FakeSyncthing) {
        let localID = joined ? firstID : sourceID
        let peers = joined ? [sourceID] : enrolled
        let access = FakeAccess(
            document: FakeDocument(shares: [try share(joined: joined, enrolled: enrolled)], folders: [
                recordID: ShareEnrollmentFolderFacts(
                    name: "Holiday", path: "/managed/Holiday", syncthingType: "sendonly", sharedWithSyncthingDeviceIDs: peers
                )
            ]),
            identity: ShareSigningIdentity(installationID: installationID, privateKey: joined ? .init() : sourceKey)
        )
        let rest = FakeSyncthing(localID: localID)
        rest.devices = ([localID] + peers).map { ["deviceID": $0] }
        rest.folders = [[
            "id": folderID, "label": label, "path": "/managed/Holiday", "type": joined ? "receiveonly" : "sendonly",
            "devices": ([localID] + peers).map { ["deviceID": $0] }, "paused": true, "order": "smallestFirst"
        ]]
        return (ShareEnrollmentEngine(access: access, rest: rest), access, rest)
    }

    private func list(
        _ members: [String], at issuedAt: Int64, shareID: UUID? = nil, key: Curve25519.Signing.PrivateKey? = nil
    ) throws -> ShareMemberList {
        try ShareMemberList(
            shareID: shareID ?? self.shareID, syncthingFolderID: folderID, members: members,
            issuedAt: issuedAt, privateKey: key ?? sourceKey
        )
    }

    private func offer(_ list: ShareMemberList, from sender: String? = nil) throws -> [String: Any] {
        [announcementID: ["offeredBy": [sender ?? sourceID: ["label": try list.label()]]]]
    }

    private func announced(_ rest: FakeSyncthing) -> ShareMemberList? {
        (rest.folders.first { $0["id"] as? String == announcementID }?["label"] as? String).flatMap {
            ShareMemberList(
                label: $0, shareID: shareID, syncthingFolderID: folderID,
                sourcePublicKey: sourceKey.publicKey.rawRepresentation
            )
        }
    }

    private func clock(_ offset: Int64 = 0) -> Int64 { ShareMemberList.milliseconds(Date()) + offset }

    // MARK: - Format

    func testOnlyAnIntactListForThisShareAndKeyIsRead() throws {
        let valid = try list([firstID, secondID], at: clock())
        func read(_ list: ShareMemberList) throws -> ShareMemberList? {
            ShareMemberList(
                label: try list.label(), shareID: shareID, syncthingFolderID: folderID,
                sourcePublicKey: sourceKey.publicKey.rawRepresentation
            )
        }
        XCTAssertEqual(try read(valid), valid)
        var edited = valid
        edited.members = [secondID]
        XCTAssertNil(try read(edited))
        edited = valid
        edited.issuedAt += 1
        XCTAssertNil(try read(edited))
        XCTAssertNil(try read(list([firstID], at: clock(), shareID: UUID())))
        XCTAssertNil(try read(list([firstID], at: clock(), key: .init())))
        XCTAssertNil(try read(list(["not-a-device"], at: clock())))
        XCTAssertNil(try read(list([firstID], at: clock(2 * ShareMemberList.maximumClockLead))))
        let full = try list((0..<100).map { "\($0)" }, at: 1)
        XCTAssertEqual(full.members.count, ShareMemberList.maximumMembers)
        let longest = try list((0..<64).map { String(repeating: "A", count: 60) + "\($0 + 100)" }, at: clock())
        XCTAssertLessThanOrEqual(try longest.label().utf8.count, ShareMemberList.maximumLabelLength)
    }

    func testAnEarlierVersionIgnoresTheListInsteadOfOfferingAFolder() throws {
        XCTAssertTrue(announcementID.hasPrefix(FolderColorAnnouncement.folderIDPrefix))
        XCTAssertNil(FolderColorAnnouncement(label: try list([firstID], at: clock()).label()))
    }

    func testAShareSavedByAnEarlierVersionStillLoads() throws {
        let encoded = try JSONEncoder().encode(try share(joined: true))
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("memberDeviceIDs"))
        XCTAssertNil(try JSONDecoder().decode(ManagedShareRecord.self, from: encoded).memberListIssuedAt)
    }

    // MARK: - Source

    func testTheSourceAnnouncesItsMembersOnceAndUpdatesThemAfterARemoval() async throws {
        let (engine, access, rest) = try make(joined: false, enrolled: [firstID, secondID])
        try await engine.reconcileShareMembers()
        let first = try XCTUnwrap(announced(rest))
        XCTAssertEqual(first.members, [firstID, secondID].sorted())
        XCTAssertEqual(Set(rest.folderDeviceIDs(announcementID)), [firstID, secondID])
        XCTAssertEqual(rest.folders.last?["paused"] as? Bool, true)
        let writes = rest.putPaths.count
        try await engine.reconcileShareMembers()
        XCTAssertEqual(rest.putPaths.count, writes, "An unchanged list is left alone")

        access.update {
            $0.shares[0].enrollments[1].state = .revoked
            $0.shares[0].revokedSyncthingDeviceIDs = [secondID]
            $0.removeShareMember(secondID, fromFolderRecordID: recordID)
        }
        // Even with a clock that went back.
        try await engine.reconcileShareMembers(now: Date(timeIntervalSinceNow: -86_400))
        let second = try XCTUnwrap(announced(rest))
        XCTAssertEqual(second.members, [firstID])
        XCTAssertEqual(rest.folderDeviceIDs(announcementID), [firstID], "The removed device is not told who is left")
        XCTAssertGreaterThan(second.issuedAt, first.issuedAt)

        access.update { $0.shares = [] }
        try await engine.reconcileShareMembers()
        XCTAssertEqual(rest.folders.count, 1, "Only the announcement goes; the folder stays")
        XCTAssertEqual(rest.folders[0]["id"] as? String, folderID)
    }

    func testASingleMemberIsNotAnnounced() async throws {
        let (engine, _, rest) = try make(joined: false, enrolled: [firstID])
        try await engine.reconcileShareMembers()
        XCTAssertEqual(rest.folders.count, 1)
    }

    // MARK: - Member

    func testAnExistingFolderGainsTheOtherMembersAndKeepsEverythingElse() async throws {
        let (engine, access, rest) = try make(joined: true, label: "kept label")
        rest.pendingFolders = try offer(list([firstID, secondID], at: clock()))
        access.update {
            $0.provisionalShareDevices = [ShareProvisionalDevice(
                syncthingDeviceID: secondID, name: "", discoveredAt: .distantPast, lastSeenAt: .distantPast
            )]
        }
        try await engine.reconcileShareMembers()

        XCTAssertEqual(Set(rest.folderDeviceIDs(folderID)), [firstID, sourceID, secondID])
        XCTAssertTrue(rest.configuredDeviceIDs.contains(secondID))
        XCTAssertEqual(access.document.shares[0].memberDeviceIDs, [secondID])
        XCTAssertEqual(Set(access.document.folders[recordID]!.sharedWithSyncthingDeviceIDs), [sourceID, secondID])
        XCTAssertTrue(access.document.provisionalShareDevices.isEmpty)
        let folder = try XCTUnwrap(rest.folders.first)
        XCTAssertEqual(folder["label"] as? String, "kept label")
        XCTAssertEqual(folder["path"] as? String, "/managed/Holiday")
        XCTAssertEqual(folder["type"] as? String, "receiveonly")
        XCTAssertEqual(folder["paused"] as? Bool, true)
        XCTAssertEqual(folder["order"] as? String, "smallestFirst")
        XCTAssertTrue(rest.deletedPaths.isEmpty)

        // The source is gone for good, with its list: the members keep each other.
        rest.pendingFolders = [:]
        let writes = rest.putPaths.count
        try await engine.processPendingShareEnrollments()
        try await engine.reconcileShareMembers()
        XCTAssertEqual(rest.putPaths.count, writes)
        XCTAssertEqual(Set(rest.folderDeviceIDs(folderID)), [firstID, sourceID, secondID])
    }

    func testARemovedMemberIsForgottenAndAnOldListCannotBringItBack() async throws {
        let (engine, access, rest) = try make(joined: true)
        let old = try list([firstID, secondID], at: clock(-2_000))
        rest.pendingFolders = try offer(old)
        try await engine.reconcileShareMembers()
        rest.pendingFolders = try offer(list([firstID], at: clock(-1_000)))
        try await engine.reconcileShareMembers()
        XCTAssertEqual(Set(rest.folderDeviceIDs(folderID)), [firstID, sourceID])
        XCTAssertFalse(rest.configuredDeviceIDs.contains(secondID))

        rest.pendingFolders = try offer(old)
        try await engine.reconcileShareMembers()
        XCTAssertEqual(Set(rest.folderDeviceIDs(folderID)), [firstID, sourceID])
        XCTAssertEqual(access.document.shares[0].memberDeviceIDs, [])
    }

    func testARemovedMemberStillUsedElsewhereStaysKnown() async throws {
        let (engine, access, rest) = try make(joined: true)
        rest.pendingFolders = try offer(list([firstID, secondID], at: clock(-2_000)))
        try await engine.reconcileShareMembers()
        access.update { $0.pairedSyncthingDeviceIDs = [secondID] }
        rest.pendingFolders = try offer(list([firstID], at: clock(-1_000)))
        try await engine.reconcileShareMembers()
        XCTAssertEqual(Set(rest.folderDeviceIDs(folderID)), [firstID, sourceID])
        XCTAssertTrue(rest.configuredDeviceIDs.contains(secondID))
    }

    func testAShareFromBeforeTheSourceReplacedItsKeyStillWorks() async throws {
        let oldKey = Curve25519.Signing.PrivateKey()
        // The source signs with its current key, not the one in the old invite.
        let (source, sourceAccess, sourceRest) = try make(joined: false, enrolled: [firstID, secondID])
        let oldInvite = try invite(key: oldKey)
        sourceAccess.update { $0.shares[0].readOnlyInvite = oldInvite }
        try await source.reconcileShareMembers()
        let list = try XCTUnwrap(announced(sourceRest))
        let writes = sourceRest.putPaths.count
        try await source.reconcileShareMembers()
        XCTAssertEqual(sourceRest.putPaths.count, writes)

        // A member knows that key only from another folder it joined from the same source.
        for (otherInstallation, accepted) in [(nil, false), (installationID, true), (UUID(), false)] as [(UUID?, Bool)] {
            let (engine, access, rest) = try make(joined: true)
            var shares = access.document.shares
            shares[0].acceptedInvite = oldInvite
            if let otherInstallation {
                var other = shares[0]
                other.id = UUID()
                other.folderRecordID = UUID()
                other.syncthingFolderID = "ms-other"
                other.acceptedInvite = try invite(shareID: other.id, folderID: "ms-other", installationID: otherInstallation)
                shares.append(other)
            }
            let updated = shares
            access.update { $0.shares = updated }
            rest.pendingFolders = try offer(list)
            try await engine.reconcileShareMembers()
            XCTAssertEqual(rest.folderDeviceIDs(folderID).contains(secondID), accepted)
        }
    }

    func testAListFromAnyoneElseOrWithoutThisDeviceIsIgnored() async throws {
        for offer in [
            try offer(list([firstID, secondID], at: clock()), from: secondID),
            try offer(list([firstID, secondID], at: clock(), key: .init())),
            try offer(list([secondID], at: clock()))
        ] {
            let (engine, access, rest) = try make(joined: true)
            rest.pendingFolders = offer
            try await engine.reconcileShareMembers()
            XCTAssertNil(access.document.shares[0].memberListIssuedAt)
            XCTAssertTrue(rest.putPaths.isEmpty)
        }
    }
}
