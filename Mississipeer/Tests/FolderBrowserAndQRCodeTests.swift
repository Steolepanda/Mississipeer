import CoreImage
import CryptoKit
import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

final class FolderBrowserAndQRCodeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("browser-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ name: String, in directory: URL? = nil) throws {
        try Data("x".utf8).write(to: (directory ?? root).appendingPathComponent(name))
    }

    func testListsFoldersFirstInNaturalOrderAndReportsSizes() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Zed"), withIntermediateDirectories: true)
        try write("track 10.mp3")
        try write("track 2.mp3")

        let entries = try FolderBrowserListing.entries(in: root, root: root)

        XCTAssertEqual(entries.map(\.name), ["Zed", "track 2.mp3", "track 10.mp3"])
        XCTAssertTrue(entries[0].isDirectory)
        XCTAssertEqual(entries[1].byteCount, 1)
    }

    func testHidesSyncthingMetadataAndInProgressFiles() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".stfolder"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".stversions"), withIntermediateDirectories: true)
        try write(".stignore")
        try write(".syncthing.movie.mov.tmp")
        try write("movie.mov")

        XCTAssertEqual(try FolderBrowserListing.entries(in: root, root: root).map(\.name), ["movie.mov"])
    }

    func testLeavesOutSymbolicLinksSoAPeerCannotPointOutsideTheFolder() throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString)")
        try Data("private".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)
        try write("real.txt")

        XCTAssertEqual(try FolderBrowserListing.entries(in: root, root: root).map(\.name), ["real.txt"])
    }

    func testRefusesADirectoryOutsideTheFolderIncludingASiblingWithTheSamePrefix() throws {
        let sibling = URL(fileURLWithPath: root.path + "-sibling", isDirectory: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sibling) }

        XCTAssertThrowsError(try FolderBrowserListing.entries(in: sibling, root: root)) {
            XCTAssertEqual($0 as? FolderBrowserListingError, .outsideFolder)
        }
    }

    func testListingNeverChangesTheFolder() throws {
        try write("keep.txt")
        _ = try FolderBrowserListing.entries(in: root, root: root)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("keep.txt").path))
    }

    private func invite(folderName: String) throws -> ShareInvite {
        try ShareInvite(
            shareID: UUID(), permission: .readWrite, syncthingFolderID: "abcde-fghij",
            folderName: folderName, sourceName: "Mac mini", sourceInstallationID: UUID(),
            sourceSyncthingDeviceID: "AEAQCAI-BAEAQCA-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC",
            sourcePrivateKey: Curve25519.Signing.PrivateKey()
        )
    }

    /// The whole path a scan takes: key to QR image, image back to text, text to a
    /// valid signed invite.
    func testShareKeyQRCodeDecodesBackToTheSameSignedInvite() throws {
        let invite = try invite(folderName: "RC Media")
        let value = try invite.encodedURL().absoluteString
        let image = try XCTUnwrap(QRCodeRenderer.image(for: value))

        let detector = try XCTUnwrap(CIDetector(
            ofType: CIDetectorTypeQRCode, context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        ))
        let feature = try XCTUnwrap(detector.features(in: CIImage(cgImage: image)).first as? CIQRCodeFeature)

        XCTAssertEqual(feature.messageString, value)
        XCTAssertEqual(try ShareInvite.decode(from: try XCTUnwrap(feature.messageString)), invite)
    }

    func testLongestAllowedFolderNameStillFitsOrFailsWithoutAnImage() throws {
        let plain = try invite(folderName: String(repeating: "a", count: ShareInvite.maximumDisplayNameLength))
        XCTAssertNotNil(QRCodeRenderer.image(for: try plain.encodedURL().absoluteString))
        XCTAssertNil(QRCodeRenderer.image(for: String(repeating: "a", count: 4_000)))
    }
}
