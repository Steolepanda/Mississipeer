import CryptoKit
import Foundation
import SQLite3
import XCTest
@testable import Mississipeer

final class SelectiveSyncFoundationTests: XCTestCase {
    func testSelectionStoreMigratesFreshDatabaseAndPreservesSelectionAndJournalAcrossReopen() async throws {
        let root = TestScratch.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("selective-state.sqlite")
        let identity = try SelectiveFileIdentity(folderID: "managed-media", libraryID: UUID(), relativePath: "nested/a + #雪.m4a")
        let fingerprint = fingerprint("acquired bytes")
        let selection = SelectiveFileSelection(identity: identity, intent: .remoteOnly,
                                               acquiredFingerprint: fingerprint, generation: 7,
                                               updatedAt: Date(timeIntervalSince1970: 1_700_000_000.75))

        let first = SelectiveStateStore(fileURL: file)
        try await first.saveSelection(selection)
        let operation = makeOperation(identity: identity, fingerprint: fingerprint, generation: 7)
        try await first.begin(operation)
        let persisted = try await first.operation(id: operation.id)
        XCTAssertEqual(persisted, operation)
        let pendingAfterBegin = try await first.pendingOperations()
        XCTAssertEqual(pendingAfterBegin.map(\.identity), [identity])

        let reopened = SelectiveStateStore(fileURL: file)
        let restoredSelection = try await reopened.selection(for: identity)
        let restoredOperation = try await reopened.operation(id: operation.id)
        XCTAssertEqual(restoredSelection, selection)
        XCTAssertEqual(restoredOperation, operation)
        let schema = try readUserVersion(file)
        XCTAssertEqual(schema, SelectiveStateStore.schemaVersion)
    }

    func testSchemaMigrationPreservesExistingHistoryTableAndNewerSchemaRefusesWithoutMutation() async throws {
        let root = TestScratch.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("legacy.sqlite")
        try sqliteExec(legacy, "CREATE TABLE playback_history(value TEXT NOT NULL); INSERT INTO playback_history VALUES('kept'); PRAGMA user_version=0;")
        let store = SelectiveStateStore(fileURL: legacy)
        let records = try await store.allSelections()
        XCTAssertTrue(records.isEmpty)
        XCTAssertEqual(try readText(legacy, "SELECT value FROM playback_history"), "kept")
        XCTAssertEqual(try readUserVersion(legacy), SelectiveStateStore.schemaVersion)

        let newer = root.appendingPathComponent("newer.sqlite")
        try sqliteExec(newer, "CREATE TABLE sentinel(value TEXT NOT NULL); INSERT INTO sentinel VALUES('untouched'); PRAGMA user_version=2;")
        let refusing = SelectiveStateStore(fileURL: newer)
        let identity = try SelectiveFileIdentity(folderID: "managed", libraryID: UUID(), relativePath: "a.txt")
        do {
            _ = try await refusing.selection(for: identity)
            XCTFail("Newer selective state schema must be refused")
        } catch SelectiveStateStoreError.unsupportedSchema(2) {}
        XCTAssertEqual(try readUserVersion(newer), 2)
        XCTAssertEqual(try readText(newer, "SELECT value FROM sentinel"), "untouched")
    }

    func testStorePreservesEveryDurableOperationStageAndRejectsInvalidTransitions() async throws {
        let root = TestScratch.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("stages.sqlite")
        let identity = try SelectiveFileIdentity(folderID: "managed", libraryID: UUID(), relativePath: "folder/cache.bin")
        let acquired = fingerprint("cache")
        let store = SelectiveStateStore(fileURL: file)
        try await store.saveSelection(SelectiveFileSelection(identity: identity, intent: .remoteOnly,
                                                              acquiredFingerprint: acquired, generation: 3, updatedAt: Date()))
        var operation = makeOperation(identity: identity, fingerprint: acquired, generation: 3)
        try await store.begin(operation)

        let transitions: [(SelectiveOperationStage, SelectiveOperationStage)] = [
            (.prepared, .exclusionApplied), (.exclusionApplied, .scanCompleted),
            (.scanCompleted, .paused), (.paused, .quarantining), (.quarantining, .quarantined),
            (.quarantined, .metadataDropped), (.metadataDropped, .complete), (.complete, .pauseReleased)
        ]
        for (from, to) in transitions {
            let name = to == .quarantining ? SelectiveQuarantinePolicy.relativeName(for: operation.id) : nil
            operation = try await store.advanceOperation(id: operation.id, from: from, to: to, quarantineName: name)
            let reopened = SelectiveStateStore(fileURL: file)
            let restored = try await reopened.operation(id: operation.id)
            XCTAssertEqual(restored?.stage, to)
            XCTAssertEqual(restored?.quarantineName, name ?? operation.quarantineName)
        }
        let pending = try await store.pendingOperations()
        XCTAssertTrue(pending.isEmpty)
        let completedSelection = try await store.selection(for: identity)
        XCTAssertEqual(completedSelection?.intent, .remoteOnly)
        XCTAssertFalse(SelectiveStateStore.allowedTransition(from: .prepared, to: .complete))
    }

    func testFencePolicyFailsClosedOnMissingStaleNewerOrMismatchedRecordsAndUsesISO8601StableIdentity() throws {
        let identity = try SelectiveFileIdentity(folderID: "fence", libraryID: UUID(), relativePath: "a.txt")
        var operation = makeOperation(identity: identity, fingerprint: fingerprint("x"), generation: 9,
                                      createdAt: Date(timeIntervalSince1970: 1_700_000_000.812))
        let fence = SelectiveOperationFence(operation: operation)
        XCTAssertEqual(SelectiveOperationFencePolicy.disposition(journal: nil, fence: nil), .idle)
        XCTAssertEqual(SelectiveOperationFencePolicy.disposition(journal: operation, fence: fence), .resume(.prepared))
        XCTAssertEqual(SelectiveOperationFencePolicy.disposition(journal: operation, fence: nil),
                       .holdPausedAndExcluded(.unfinishedJournalWithoutFence))
        XCTAssertEqual(SelectiveOperationFencePolicy.disposition(journal: nil, fence: fence),
                       .holdPausedAndExcluded(.fenceWithoutJournal))

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let encodedFence = try encoder.encode(fence)
        let configurationRoundTrip = try decoder.decode(SelectiveOperationFence.self, from: encodedFence)
        XCTAssertTrue(configurationRoundTrip.matches(operation), "ISO-8601 whole-second config dates must retain fence identity")
        XCTAssertEqual(configurationRoundTrip.checksum, fence.checksum)

        var wrongGeneration = operation
        wrongGeneration = SelectiveCacheOperation(id: wrongGeneration.id, identity: wrongGeneration.identity,
                                                  generation: wrongGeneration.generation + 1,
                                                  fingerprint: wrongGeneration.fingerprint, stage: wrongGeneration.stage,
                                                  quarantineName: nil, createdAt: wrongGeneration.createdAt,
                                                  updatedAt: wrongGeneration.updatedAt)
        XCTAssertEqual(SelectiveOperationFencePolicy.disposition(journal: wrongGeneration, fence: fence),
                       .holdPausedAndExcluded(.identityMismatch))
        let corruptData = try JSONSerialization.jsonObject(with: encodedFence) as! [String: Any]
        var corrupt = corruptData
        corrupt["checksum"] = String(repeating: "0", count: 64)
        let corruptFence = try decoder.decode(SelectiveOperationFence.self, from: JSONSerialization.data(withJSONObject: corrupt))
        XCTAssertEqual(SelectiveOperationFencePolicy.disposition(journal: operation, fence: corruptFence),
                       .holdPausedAndExcluded(.identityMismatch))
        var newerFence = fence
        newerFence = SelectiveOperationFence(version: 99, operationID: fence.operationID, folderID: fence.folderID,
                                              generation: fence.generation, journalCreatedAtUnixSeconds: fence.journalCreatedAtUnixSeconds,
                                              checksum: fence.checksum)
        XCTAssertEqual(SelectiveOperationFencePolicy.disposition(journal: operation, fence: newerFence),
                       .holdPausedAndExcluded(.unsupportedFenceVersion))

        operation.stage = .pauseReleased
        XCTAssertEqual(SelectiveOperationFencePolicy.disposition(journal: operation, fence: nil), .idle)
        XCTAssertEqual(SelectiveOperationFencePolicy.disposition(journal: operation, fence: fence), .releaseCompletedFence)
        operation.stage = .complete
        XCTAssertEqual(SelectiveOperationFencePolicy.disposition(journal: operation, fence: nil),
                       .holdPausedAndExcluded(.unfinishedJournalWithoutFence))
    }

    func testRelativePathPolicyAllowsLiteralUnicodeAndMetacharactersButRejectsNewlinesAndTraversal() throws {
        let libraryID = UUID()
        for path in ["folder/a [b] + #雪.m4a", "literal*question?.txt", "space name/a+b#c.txt"] {
            XCTAssertNoThrow(try SelectiveFileIdentity(folderID: "folder-id", libraryID: libraryID, relativePath: path))
        }
        for path in ["", "/absolute", "../up", "a/../../b", "a//b", "a\\b", "a\nb", "a\rb", "a\0b"] {
            XCTAssertThrowsError(try SelectiveFileIdentity(folderID: "folder-id", libraryID: libraryID, relativePath: path))
        }
        XCTAssertEqual(SelectiveQuarantinePolicy.ignorePattern, "/.mississipeer-cache-quarantine/")
        XCTAssertFalse(SelectiveQuarantinePolicy.isSyncthingPartialPath("nested/movie.m4v"))
        XCTAssertTrue(SelectiveQuarantinePolicy.isSyncthingPartialPath("nested/.syncthing.movie.m4v.tmp"))
        XCTAssertTrue(SelectiveQuarantinePolicy.isSyncthingPartialPath("nested/~syncthing~movie.tmp"))
    }

    func testDescriptorQuarantineRequiresUnchangedPeerFileAndRestoresWithoutOverwrite() async throws {
        let root = TestScratch.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let libraryID = UUID()
        let folderID = "safety"
        let fileURL = root.appendingPathComponent("nested/selected #雪.txt")
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("unchanged acquired cache".utf8).write(to: fileURL)
        let identity = try SelectiveFileIdentity(folderID: folderID, libraryID: libraryID, relativePath: "nested/selected #雪.txt")
        let bindings = TestManagedBindingProvider(folder: folderID, library: libraryID, root: root)
        let safety = SelectiveCacheFileSafety(bindings: bindings, quarantineIsIgnored: { $0 == folderID })
        let acquired = try await safety.fingerprintForTesting(at: fileURL)
        let operation = journaledForQuarantine(makeOperation(identity: identity, fingerprint: acquired, generation: 1))
        let quarantineName = try await safety.quarantine(operation)
        var quarantinedOperation = operation
        quarantinedOperation.quarantineName = quarantineName
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(quarantineName)), Data("unchanged acquired cache".utf8))

        try Data("user replacement".utf8).write(to: fileURL)
        do {
            try await safety.restoreWithoutOverwrite(quarantinedOperation)
            XCTFail("Restore must not overwrite a file created after the move")
        } catch SelectiveCacheFileSafetyError.destinationExists {}
        XCTAssertEqual(try Data(contentsOf: fileURL), Data("user replacement".utf8))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(quarantineName)), Data("unchanged acquired cache".utf8))

        try FileManager.default.removeItem(at: fileURL)
        try await safety.restoreWithoutOverwrite(quarantinedOperation)
        XCTAssertEqual(try Data(contentsOf: fileURL), Data("unchanged acquired cache".utf8))
        let restoredFingerprint = try await safety.fingerprintForTesting(at: fileURL)
        let retryOperation = operationWithNewFingerprint(operation, fingerprint: restoredFingerprint)
        let movedAgain = try await safety.quarantine(retryOperation)
        var unlinkOperation = operation
        unlinkOperation.quarantineName = movedAgain
        try await safety.unlinkVerifiedQuarantine(unlinkOperation)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testDescriptorQuarantineRejectsSourceOriginalModifiedActivePartialSymlinkAndUnsafeIgnore() async throws {
        let root = TestScratch.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let libraryID = UUID()
        let folderID = "guards"
        let selected = root.appendingPathComponent("selected.txt")
        try Data("original".utf8).write(to: selected)
        let identity = try SelectiveFileIdentity(folderID: folderID, libraryID: libraryID, relativePath: "selected.txt")
        let bindings = TestManagedBindingProvider(folder: folderID, library: libraryID, root: root)
        let leases = SelectiveFileUseLeaseRegistry()
        let safety = SelectiveCacheFileSafety(bindings: bindings, leases: leases, quarantineIsIgnored: { _ in true })
        let acquired = try await safety.fingerprintForTesting(at: selected)
        let operation = journaledForQuarantine(makeOperation(identity: identity, fingerprint: acquired, generation: 1))

        await bindings.setSourceOriginal(true)
        do { _ = try await safety.quarantine(operation); XCTFail("Source originals are never removable") }
        catch SelectiveCacheFileSafetyError.sourceOriginal {}
        await bindings.setSourceOriginal(false)

        let lease = await leases.acquire(libraryID: libraryID, relativePath: identity.relativePath, kind: .playback)
        do { _ = try await safety.quarantine(operation); XCTFail("Active media use blocks removal") }
        catch SelectiveCacheFileSafetyError.activeUse {}
        lease.release()
        for _ in 0..<50 {
            if !(await leases.isInUse(libraryID: libraryID, relativePath: identity.relativePath)) { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        try Data("modified".utf8).write(to: selected)
        do { _ = try await safety.quarantine(operation); XCTFail("Changed bytes block removal") }
        catch SelectiveCacheFileSafetyError.changedSinceAcquisition {}
        try Data("original".utf8).write(to: selected)
        let replacementFingerprint = try await safety.fingerprintForTesting(at: selected)
        let staleOperation = operationWithNewFingerprint(operation, fingerprint: acquired)
        _ = replacementFingerprint
        // Replacing a same-content file changes its inode and must fail the acquired fingerprint.
        try FileManager.default.removeItem(at: selected)
        try Data("original".utf8).write(to: selected)
        do { _ = try await safety.quarantine(staleOperation); XCTFail("An inode swap blocks removal") }
        catch SelectiveCacheFileSafetyError.changedSinceAcquisition {}

        let partialURL = root.appendingPathComponent(".syncthing.selected.txt.tmp")
        try Data("partial".utf8).write(to: partialURL)
        let partialID = try SelectiveFileIdentity(folderID: folderID, libraryID: libraryID, relativePath: partialURL.lastPathComponent)
        let partialOperation = journaledForQuarantine(makeOperation(identity: partialID,
                                             fingerprint: try await safety.fingerprintForTesting(at: partialURL), generation: 1))
        do { _ = try await safety.quarantine(partialOperation); XCTFail("Syncthing partial files block removal") }
        catch SelectiveCacheFileSafetyError.partialFile {}

        let outside = root.deletingLastPathComponent().appendingPathComponent("outside-safety.txt")
        try Data("outside".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("leaf-link.txt"), withDestinationURL: outside)
        let symlinkID = try SelectiveFileIdentity(folderID: folderID, libraryID: libraryID, relativePath: "leaf-link.txt")
        let symlinkOperation = journaledForQuarantine(makeOperation(identity: symlinkID,
                                             fingerprint: try await safety.fingerprintForTesting(at: outside), generation: 1))
        do { _ = try await safety.quarantine(symlinkOperation); XCTFail("Leaf symlinks are refused") }
        catch SelectiveCacheFileSafetyError.symlinkOrTraversal, SelectiveCacheFileSafetyError.fileOperationFailed {}

        let unsafeIgnoreSafety = SelectiveCacheFileSafety(bindings: bindings, leases: leases, quarantineIsIgnored: { _ in false })
        let currentFingerprint = try await unsafeIgnoreSafety.fingerprintForTesting(at: selected)
        let currentOperation = journaledForQuarantine(makeOperation(identity: identity, fingerprint: currentFingerprint, generation: 2))
        do { _ = try await unsafeIgnoreSafety.quarantine(currentOperation); XCTFail("Unproven quarantine ignore blocks move") }
        catch SelectiveCacheFileSafetyError.unsafeQuarantine {}
    }

    func testRemovalLeaseBlocksRepointUntilRestorationCompletes() async throws {
        let root = TestScratch.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let libraryID = UUID()
        let folderID = "binding-lease"
        let fileURL = root.appendingPathComponent("selected.bin")
        try Data("owned cache".utf8).write(to: fileURL)
        let identity = try SelectiveFileIdentity(folderID: folderID, libraryID: libraryID, relativePath: "selected.bin")
        let bindings = TestManagedBindingProvider(folder: folderID, library: libraryID, root: root)
        let safety = SelectiveCacheFileSafety(bindings: bindings, quarantineIsIgnored: { _ in true })
        let operation = journaledForQuarantine(makeOperation(identity: identity,
                                      fingerprint: try await safety.fingerprintForTesting(at: fileURL), generation: 1))
        let quarantineName = try await safety.quarantine(operation)
        var quarantined = operation
        quarantined.quarantineName = quarantineName

        await bindings.setCurrent(false)
        let retainedBinding = await bindings.isCurrent(SelectiveManagedLibraryBinding(
            folderID: folderID, libraryID: libraryID, rootURL: root, bindingGeneration: 1
        ))
        XCTAssertTrue(retainedBinding, "A rebind request waits while an operation owns the binding")
        try await safety.restoreWithoutOverwrite(quarantined)
        let releasedBinding = await bindings.isCurrent(SelectiveManagedLibraryBinding(
            folderID: folderID, libraryID: libraryID, rootURL: root, bindingGeneration: 1
        ))
        XCTAssertFalse(releasedBinding, "The deferred rebind applies only after restoration and lease release")
        XCTAssertEqual(try Data(contentsOf: fileURL), Data("owned cache".utf8))
    }

    func testUnlinkRechecksTheQuarantineDirectoryEntryAfterAnInjectedNameSwap() async throws {
        let root = TestScratch.makeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let libraryID = UUID()
        let folderID = "unlink-race"
        let fileURL = root.appendingPathComponent("selected.bin")
        try Data("acquired bytes".utf8).write(to: fileURL)
        let identity = try SelectiveFileIdentity(folderID: folderID, libraryID: libraryID, relativePath: "selected.bin")
        let bindings = TestManagedBindingProvider(folder: folderID, library: libraryID, root: root)
        let operationID = UUID()
        let quarantineRelative = SelectiveQuarantinePolicy.relativeName(for: operationID)
        let quarantineLeaf = URL(fileURLWithPath: quarantineRelative).lastPathComponent
        let quarantineURL = root.appendingPathComponent(quarantineRelative)
        let displacedURL = quarantineURL.deletingLastPathComponent().appendingPathComponent("displaced-original")
        let didSwap = LockedBoolean()
        let safety = SelectiveCacheFileSafety(bindings: bindings, quarantineIsIgnored: { _ in true },
                                               beforeFinalUnlinkCheck: {
            guard !didSwap.getAndSetTrue() else { return }
            try? FileManager.default.moveItem(at: quarantineURL, to: displacedURL)
            try? Data("replacement inode".utf8).write(to: quarantineURL)
        })
        let operation = journaledForQuarantine(makeOperation(id: operationID, identity: identity,
                                      fingerprint: try await safety.fingerprintForTesting(at: fileURL), generation: 1))
        let name = try await safety.quarantine(operation)
        var quarantined = operation
        quarantined.quarantineName = name

        do {
            try await safety.unlinkVerifiedQuarantine(quarantined)
            XCTFail("A replacement at the quarantine name must be preserved")
        } catch SelectiveCacheFileSafetyError.changedSinceAcquisition {}
        XCTAssertEqual(try Data(contentsOf: quarantineURL), Data("replacement inode".utf8))
        XCTAssertEqual(try Data(contentsOf: displacedURL), Data("acquired bytes".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    private func fingerprint(_ text: String) -> SelectiveAcquiredFingerprint {
        let digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        return SelectiveAcquiredFingerprint(size: Int64(text.utf8.count), modifiedNanoseconds: 1,
                                            device: 1, inode: 2, sha256: digest, origin: .peerDownload)
    }

    private func makeOperation(identity: SelectiveFileIdentity, fingerprint: SelectiveAcquiredFingerprint,
                               generation: Int64, createdAt: Date = Date()) -> SelectiveCacheOperation {
        makeOperation(id: UUID(), identity: identity, fingerprint: fingerprint, generation: generation, createdAt: createdAt)
    }

    private func makeOperation(id: UUID, identity: SelectiveFileIdentity, fingerprint: SelectiveAcquiredFingerprint,
                               generation: Int64, createdAt: Date = Date()) -> SelectiveCacheOperation {
        SelectiveCacheOperation(id: id, identity: identity, generation: generation, fingerprint: fingerprint,
                                stage: .prepared, quarantineName: nil, createdAt: createdAt, updatedAt: createdAt)
    }

    /// The journal records the quarantine name on `paused -> quarantining`
    /// before any move, so crash recovery always knows where the file went.
    /// `SelectiveCacheFileSafety.quarantine` refuses an operation without it.
    private func journaledForQuarantine(_ operation: SelectiveCacheOperation) -> SelectiveCacheOperation {
        var journaled = operation
        journaled.quarantineName = SelectiveQuarantinePolicy.relativeName(for: operation.id)
        return journaled
    }

    private func operationWithNewFingerprint(_ operation: SelectiveCacheOperation,
                                             fingerprint: SelectiveAcquiredFingerprint) -> SelectiveCacheOperation {
        SelectiveCacheOperation(id: operation.id, identity: operation.identity, generation: operation.generation,
                                fingerprint: fingerprint, stage: operation.stage,
                                quarantineName: operation.quarantineName, createdAt: operation.createdAt,
                                updatedAt: operation.updatedAt)
    }

    private func sqliteExec(_ url: URL, _ sql: String) throws {
        var database: OpaquePointer?
        guard sqlite3_open(url.path, &database) == SQLITE_OK, let database else { throw TestSQLiteError.open }
        defer { sqlite3_close(database) }
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw TestSQLiteError.query }
    }

    private func readUserVersion(_ url: URL) throws -> Int32 {
        try readInt(url, "PRAGMA user_version")
    }

    private func readInt(_ url: URL, _ sql: String) throws -> Int32 {
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let database else { throw TestSQLiteError.open }
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw TestSQLiteError.query }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw TestSQLiteError.query }
        return sqlite3_column_int(statement, 0)
    }

    private func readText(_ url: URL, _ sql: String) throws -> String {
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let database else { throw TestSQLiteError.open }
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw TestSQLiteError.query }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { throw TestSQLiteError.query }
        return String(cString: text)
    }
}

private final class LockedBoolean: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func getAndSetTrue() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let old = value
        value = true
        return old
    }
}

private enum TestSQLiteError: Error { case open, query }

private extension SelectiveFileSelection {
    var mapIdentity: SelectiveFileIdentity { identity }
}

private actor TestManagedBindingProvider: SelectiveManagedLibraryBindingProviding {
    private let binding: SelectiveManagedLibraryBinding
    private var current = true
    private var sourceOriginal = false
    private var mutationLeaseIDs: Set<UUID> = []
    private var deferredCurrent: Bool?
    init(folder: String, library: UUID, root: URL) {
        binding = SelectiveManagedLibraryBinding(folderID: folder, libraryID: library, rootURL: root,
                                                 bindingGeneration: 1)
    }
    func binding(for identity: SelectiveFileIdentity) async throws -> SelectiveManagedLibraryBinding { binding }
    func isCurrent(_ candidate: SelectiveManagedLibraryBinding) async -> Bool { current && candidate == binding }
    func isSourceOriginal(_ identity: SelectiveFileIdentity, binding: SelectiveManagedLibraryBinding) async -> Bool { sourceOriginal }
    func acquireMutationLease(for identity: SelectiveFileIdentity,
                              binding candidate: SelectiveManagedLibraryBinding) async throws -> SelectiveManagedLibraryMutationLease? {
        guard current, candidate == binding, identity.folderID == binding.folderID, identity.libraryID == binding.libraryID else { return nil }
        let id = UUID()
        mutationLeaseIDs.insert(id)
        return SelectiveManagedLibraryMutationLease { [weak self] in await self?.releaseMutationLease(id) }
    }
    func setCurrent(_ value: Bool) {
        if mutationLeaseIDs.isEmpty { current = value }
        else { deferredCurrent = value }
    }
    func setSourceOriginal(_ value: Bool) { sourceOriginal = value }
    private func releaseMutationLease(_ id: UUID) {
        mutationLeaseIDs.remove(id)
        if mutationLeaseIDs.isEmpty, let deferredCurrent {
            current = deferredCurrent
            self.deferredCurrent = nil
        }
    }
}
