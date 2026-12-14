#if os(macOS)
import AppKit
import CryptoKit
import PeerSyncKit
import SwiftUI
import XCTest
@testable import Mississipeer

final class ShareFolderPresentationTests: XCTestCase {
    private let sourceDeviceID = "MFZWI3D-BONSGYC-YLTMRWG-C43ENR5-QXGZDMM-FZWI3DP-BONSGYY-LTMRWAD"

    func testRecipientSeesItsOwnAccessNotTheSourceEnrollmentState() throws {
        for permission in SharePermission.allCases {
            let share = try recipientShare(permission: permission)
            XCTAssertTrue(share.isRecipient)
            XCTAssertFalse(share.acceptsNewRecipients, "joinShare stores no enrollment state for a recipient")
            XCTAssertFalse(ShareFolderPresentation.showsEnrollmentStatus(for: share))
            XCTAssertFalse(ShareFolderPresentation.showsReadOnlyCaveat(for: share))
            XCTAssertEqual(ShareFolderPresentation.title(for: share), "Shared Folder")
            XCTAssertEqual(ShareFolderPresentation.recipientPermission(for: share), permission)
            XCTAssertTrue(ShareFolderPresentation.recipientSummary(for: share).contains(permission.label))
            XCTAssertTrue(ShareFolderPresentation.recipientControlNote(for: share).contains("StudioMac"))
        }
        let readOnly = try recipientShare(permission: .readOnly)
        XCTAssertTrue(ShareFolderPresentation.recipientSummary(for: readOnly).contains("not sent back"))
    }

    func testSourceKeepsEnrollmentStatusAndReadOnlyCaveat() throws {
        let invite = try makeInvite(permission: .readOnly)
        var share = try recipientShare(permission: .readOnly)
        share.acceptedInvite = nil
        share.readOnlyInvite = invite
        share.acceptsNewRecipients = true
        XCTAssertFalse(share.isRecipient)
        XCTAssertTrue(ShareFolderPresentation.showsEnrollmentStatus(for: share))
        XCTAssertTrue(ShareFolderPresentation.showsReadOnlyCaveat(for: share))
        XCTAssertEqual(ShareFolderPresentation.title(for: share), "Share Folder")
    }

    @MainActor
    func testRecipientSheetRenders() async throws {
        let share = try recipientShare(permission: .readWrite)
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let host = NSHostingView(rootView: ShareFolderView(share: share, controller: MockSyncthingController())
                .background(Color(nsColor: .windowBackgroundColor)))
            host.appearance = NSAppearance(named: appearance)
            let size = host.fittingSize
            XCTAssertLessThan(size.height, 500, "A recipient sheet fits its content instead of a 620 pt minimum")
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.frame = window.contentView!.bounds
            // Test-only wait for SwiftUI tasks and layout to commit.
            try await Task.sleep(for: .milliseconds(400))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let bytes = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(bytes.count, 1_000)
            let mode = appearance == .darkAqua ? "dark" : "light"
            try bytes.write(to: URL(fileURLWithPath: "/private/tmp/mississipeer-share-recipient-\(mode).png"))
            window.close()
        }
    }

    private func makeInvite(permission: SharePermission) throws -> ShareInvite {
        try ShareInvite(
            shareID: UUID(), permission: permission, syncthingFolderID: "share-folder",
            folderName: "Mississipeer Library", sourceName: "StudioMac", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: sourceDeviceID, sourcePrivateKey: Curve25519.Signing.PrivateKey()
        )
    }

    /// Mirrors the record `SyncthingCoordinator.joinShare` persists.
    private func recipientShare(permission: SharePermission) throws -> ManagedShareRecord {
        let invite = try makeInvite(permission: permission)
        return ManagedShareRecord(
            id: invite.shareID,
            folderRecordID: UUID(),
            syncthingFolderID: invite.syncthingFolderID,
            folderName: invite.folderName,
            sourceName: invite.sourceName,
            sourceInstallationID: invite.sourceInstallationID,
            sourceSyncthingDeviceID: invite.sourceSyncthingDeviceID,
            readOnlyInvite: nil,
            readWriteInvite: nil,
            acceptedInvite: invite,
            activePermission: invite.permission,
            acceptsNewRecipients: false,
            generation: 1,
            revokedSyncthingDeviceIDs: [],
            enrollments: []
        )
    }
}
#endif
