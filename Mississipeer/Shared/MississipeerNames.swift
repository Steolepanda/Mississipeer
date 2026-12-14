import Foundation
import PeerSyncKit

extension PeerSyncNames {
    /// Mississipeer's own names. Existing installations find their engine, settings,
    /// keys and share links by them, so none may change (`MississipeerNamesTests`).
    static let mississipeer = PeerSyncNames(
        syncDirectory: mississipeerBaseDirectory().appendingPathComponent("Sync", isDirectory: true),
        embeddedEngineFolders: ["Mississipeer", "EmbeddedSyncthingMobile"],
        guiPorts: 8385...8585,
        syncPorts: 22001...22999,
        guiUserPrefix: "mississipeer",
        helperBundleIdentifier: "com.steolepanda.mississipeer.sync-agent",
        helperAppName: "MississipeerSyncAgent",
        identityKeychainService: "com.steolepanda.mississipeer.device-identity",
        apiKeychainService: "com.steolepanda.mississipeer.syncthing-api",
        keychainGroupSuffix: "com.steolepanda.mississipeer.shared",
        inviteURLScheme: "mississipeer",
        proofLabelPrefix: "Mississipeer Share Join v2:"
    )

    static func mississipeerBaseDirectory(fileManager: FileManager = .default) -> URL {
        // Never the purgeable temporary directory; writers create the path or
        // fail visibly.
        let applicationSupport = (try? fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return applicationSupport.appendingPathComponent("Mississipeer", isDirectory: true)
    }
}
