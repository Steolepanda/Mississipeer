import Foundation

/// One folder to start syncing, as chosen in the Add Folders sheet (DEC-0048).
struct FolderAddition: Hashable, Sendable {
    var url: URL
    var mode: SyncFolderMode = .sendOnly
    var groupID: UUID?
    /// Trusted devices that are offered the folder at once.
    var deviceIDs: [UUID] = []
    /// In a project, also skip build and test output that holds nothing else.
    var skipsOutput = false
}

/// One offered folder and where it goes on this Mac (DEC-0048).
struct FolderAcceptance: Hashable, Sendable {
    var folder: PendingFolder
    /// An existing copy is reused; a missing directory is created.
    var destination: URL
    var mode: SyncFolderMode = .receiveOnly
    var isProject = false
}

/// A folder of a batch that could not be added. The others are.
struct FolderBatchFailure: Hashable, Sendable {
    var name: String
    var message: String

    static func summary(_ failures: [FolderBatchFailure], of total: Int) -> String? {
        guard !failures.isEmpty else { return nil }
        let lines = failures.prefix(5).map { "\($0.name): \($0.message)" }
        let more = failures.count > 5 ? ["And \(failures.count - 5) more."] : []
        return (["\(failures.count) of \(total) folders could not be added."] + lines + more).joined(separator: "\n")
    }
}
