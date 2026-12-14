import Foundation
import PeerSyncKit
#if os(iOS)
@preconcurrency import SyncthingBridge
#endif

// The embedded engine itself is PeerSyncKit's (DEC-0041 step 6). Mississipeer gives it its
// names, its error text and the gomobile framework it links.

extension EmbeddedSyncthingRuntimeManager {
    #if os(iOS)
    static func mississipeer() -> EmbeddedSyncthingRuntimeManager {
        EmbeddedSyncthingRuntimeManager(
            engine: SyncthingBridgeEngineDriver.mississipeer(),
            apiKeyStore: SyncthingAPIKeyKeychainStore.mississipeer(),
            directories: .application(names: .mississipeer),
            shutdownLeaseManager: UIKitEmbeddedSyncthingShutdownLeaseManager(taskName: "Mississipeer sync shutdown")
        )
    }
    #endif
}

extension SyncthingAPIKeyKeychainStore {
    static func mississipeer() -> SyncthingAPIKeyKeychainStore {
        SyncthingAPIKeyKeychainStore(
            service: PeerSyncNames.mississipeer.apiKeychainService,
            accessGroup: KeychainAccessGroup.configured()
        )
    }
}

#if os(iOS)
extension IosbridgeEngine: @retroactive SyncthingBridgeEngine {}

extension SyncthingBridgeEngineDriver {
    static func mississipeer() -> SyncthingBridgeEngineDriver {
        SyncthingBridgeEngineDriver(queueLabel: "com.steolepanda.mississipeer.syncthing-engine") {
            IosbridgeNewEngine()
        }
    }
}
#endif

extension EmbeddedSyncthingRuntimeError: @retroactive LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .credentialUnavailable: "The private sync credential is unavailable. Unlock this device and try again."
        case .engineUnavailable: "The sync engine could not start. Try again while the app is open."
        case .runtimeUnavailable: "The sync engine is not ready while the app is open."
        case .startFailed: "The sync engine could not start. Try again while the app is open."
        case .stopFailed: "The sync engine is still stopping. Keep the app open and try again."
        case .storageUnavailable: "Private sync storage is unavailable."
        // Never raised here: Mississipeer runs only the relay-and-discovery policy.
        case .unsupportedPolicy: "The sync engine could not start. Try again while the app is open."
        }
    }
}

enum SyncDiagnosticRedactor {
    static let refreshFailure = "Sync information couldn't be refreshed. Try again."
    static let pendingShareFailure = PendingShareOperationSummary.safeFailureMessage
    static let folderFailure = "The sync engine reported an issue with this folder. Check its availability and try again."
    static let lowStorage = "This device is almost out of storage. Free some space to keep syncing."

    static func safeRefreshMessage(ignoring error: Error) -> String {
        _ = error
        return refreshFailure
    }

    static func safePendingShareMessage(ignoring error: Error) -> String {
        _ = error
        return pendingShareFailure
    }

    /// The fixed message for a folder's daemon errors, or nil when it has none
    /// to report. Raw daemon text only selects a message and never reaches it.
    ///
    /// A folder-level error from `rest/db/status` outranks the per-file list
    /// from `rest/folder/errors`, which can hold stale entries from an earlier
    /// pull: a folder stopped for another reason must not claim low storage.
    static func folderIssueMessage(statusError: String?, fileErrors: [String]) -> String? {
        if let statusError, !statusError.isEmpty {
            if isInsufficientSpace(statusError) { return lowStorage }
        } else if fileErrors.contains(where: isInsufficientSpace) {
            return lowStorage
        }
        return fileErrors.isEmpty ? nil : folderFailure
    }

    /// Syncthing v2.1.2 has no error code for this, only two fixed wordings:
    /// `rest/db/status` reports "insufficient space on disk for database (…)"
    /// and `rest/folder/errors` reports "syncing: insufficient space in folder …".
    /// Matching is anchored because a path or label later in an unrelated error
    /// can contain the same words. A changed wording falls back to the generic
    /// message, so an engine upgrade must recheck these.
    private static func isInsufficientSpace(_ error: String) -> Bool {
        let cause = error.hasPrefix("syncing: ") ? error.dropFirst("syncing: ".count) : error[...]
        return cause.hasPrefix("insufficient space on disk for database")
            || cause.hasPrefix("insufficient space in folder")
    }
}
