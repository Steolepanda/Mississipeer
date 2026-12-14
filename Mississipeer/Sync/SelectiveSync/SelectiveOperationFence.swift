import CryptoKit
import Foundation

/// Compact mirror stored beside global folder configuration. Per-file intent
/// and transaction stages remain in SelectiveStateStore; the fence only blocks
/// every runtime start/configuration writer while one operation is in flight.
struct SelectiveOperationFence: Codable, Hashable, Sendable {
    static let currentVersion = 1

    let version: Int
    let operationID: UUID
    let folderID: String
    let generation: Int64
    let journalCreatedAtUnixSeconds: Int64
    let checksum: String

    init(operation: SelectiveCacheOperation) {
        version = Self.currentVersion
        operationID = operation.id
        folderID = operation.identity.folderID
        generation = operation.generation
        journalCreatedAtUnixSeconds = Int64(operation.createdAt.timeIntervalSince1970.rounded(.down))
        checksum = Self.checksum(version: Self.currentVersion, operationID: operation.id,
                                 folderID: operation.identity.folderID, generation: operation.generation,
                                 journalCreatedAtUnixSeconds: Int64(operation.createdAt.timeIntervalSince1970.rounded(.down)))
    }

    init(version: Int, operationID: UUID, folderID: String, generation: Int64,
         journalCreatedAtUnixSeconds: Int64, checksum: String) {
        self.version = version
        self.operationID = operationID
        self.folderID = folderID
        self.generation = generation
        self.journalCreatedAtUnixSeconds = journalCreatedAtUnixSeconds
        self.checksum = checksum
    }

    private static func checksum(version: Int, operationID: UUID, folderID: String,
                                 generation: Int64, journalCreatedAtUnixSeconds: Int64) -> String {
        let material = "\(version)|\(operationID.uuidString.lowercased())|\(folderID)|\(generation)|\(journalCreatedAtUnixSeconds)"
        return SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private var expectedChecksum: String {
        Self.checksum(version: version, operationID: operationID, folderID: folderID,
                      generation: generation, journalCreatedAtUnixSeconds: journalCreatedAtUnixSeconds)
    }

    func matches(_ operation: SelectiveCacheOperation) -> Bool {
        version == Self.currentVersion && operationID == operation.id
            && folderID == operation.identity.folderID && generation == operation.generation
            && journalCreatedAtUnixSeconds == Int64(operation.createdAt.timeIntervalSince1970.rounded(.down))
            && checksum == expectedChecksum
    }
}

enum SelectiveFenceDisposition: Equatable, Sendable {
    case idle
    case resume(SelectiveOperationStage)
    case releaseCompletedFence
    case holdPausedAndExcluded(SelectiveFenceMismatch)
}

enum SelectiveFenceMismatch: String, Sendable {
    case fenceWithoutJournal
    case unfinishedJournalWithoutFence
    case identityMismatch
    case unsupportedFenceVersion
    case journalNotResumable
}

enum SelectiveOperationFencePolicy {
    /// Two-store ordering deliberately fails closed for every ambiguous pair.
    /// Only a journal that records released operation-owned pause is safe with
    /// no fence. `.complete` still owns a pause and therefore fails closed.
    static func disposition(journal: SelectiveCacheOperation?, fence: SelectiveOperationFence?) -> SelectiveFenceDisposition {
        switch (journal, fence) {
        case (nil, nil): return .idle
        case (nil, .some): return .holdPausedAndExcluded(.fenceWithoutJournal)
        case (.some(let operation), nil):
            return operation.stage == .pauseReleased ? .idle : .holdPausedAndExcluded(.unfinishedJournalWithoutFence)
        case (.some(let operation), .some(let fence)):
            guard fence.version == SelectiveOperationFence.currentVersion else {
                return .holdPausedAndExcluded(.unsupportedFenceVersion)
            }
            guard fence.matches(operation) else {
                return .holdPausedAndExcluded(.identityMismatch)
            }
            if operation.stage == .pauseReleased { return .releaseCompletedFence }
            if operation.stage == .blocked { return .holdPausedAndExcluded(.journalNotResumable) }
            return .resume(operation.stage)
        }
    }
}

enum SelectiveOperationBoundary: Sendable, Equatable {
    case persistJournal
    case persistConfigurationFence
    case applyExclusion
    case awaitSuccessfulScan
    case acquireOwnedPause
    case quarantineFile
    case stopOwnedEngine
    case dropLocalMetadata
    case unlinkQuarantine
    case persistCompletion
    case releaseOwnedPause
    case clearConfigurationFence
}

enum SelectiveOperationOrderingPolicy {
    /// The only valid successful path. The caller persists each boundary's
    /// completion before requesting the next side effect; a crash leaves the
    /// folder paused and excluded until the store and configuration fence agree.
    static let removalSequence: [SelectiveOperationBoundary] = [
        .persistJournal,
        .persistConfigurationFence,
        .applyExclusion,
        .awaitSuccessfulScan,
        .acquireOwnedPause,
        .quarantineFile,
        .stopOwnedEngine,
        .dropLocalMetadata,
        .unlinkQuarantine,
        .persistCompletion,
        .releaseOwnedPause,
        .clearConfigurationFence
    ]
}

actor SelectiveOwnedOperationGate {
    static let shared = SelectiveOwnedOperationGate()
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Never>
    }
    private var activeID: UUID?
    private var waiters: [Waiter] = []

    func acquire() async -> UUID {
        let id = UUID()
        guard activeID != nil else { activeID = id; return id }
        await withCheckedContinuation { continuation in
            waiters.append(Waiter(id: id, continuation: continuation))
        }
        return id
    }

    func release(_ id: UUID) {
        guard activeID == id else { return }
        if waiters.isEmpty {
            activeID = nil
        } else {
            let next = waiters.removeFirst()
            activeID = next.id
            next.continuation.resume()
        }
    }
}

protocol SelectiveOperationRuntime: Sendable {
    func validateBindingAndIntent(identity: SelectiveFileIdentity, generation: Int64) async -> Bool
    func hasUserPause(folderID: String) async -> Bool
    func applyExclusion(for identity: SelectiveFileIdentity, generation: Int64) async throws
    func awaitSuccessfulActiveScan(folderID: String, generation: Int64) async throws
    func isQuarantineSubtreeIgnored(folderID: String, relativeDirectory: String) async -> Bool
    func acquireOwnedPause(folderID: String, operationID: UUID) async throws
    func releaseOwnedPause(folderID: String, operationID: UUID) async throws
    func stopExactOwnedEngine(folderID: String, operationID: UUID) async throws
    func isExactOwnedEngineStopped(folderID: String) async -> Bool
    func dropLocalMetadata(folderID: String, exactRelativePaths: [String]) async throws
    func installOperationFence(_ fence: SelectiveOperationFence?) async throws
}

protocol SelectiveQuarantineBoundary: Sendable {
    func quarantine(_ operation: SelectiveCacheOperation) async throws -> String
    func unlinkVerifiedQuarantine(_ operation: SelectiveCacheOperation) async throws
    func restoreWithoutOverwrite(_ operation: SelectiveCacheOperation) async throws
}

/// Injectable transaction orchestration. The production adapter is deliberately
/// deferred until runtime/fence extraction is complete; tests use deterministic
/// fake boundaries to cover each crash point without stopping a user peer.
actor SelectiveCacheRemovalCoordinator {
    private let store: SelectiveStateStore
    private let runtime: any SelectiveOperationRuntime
    private let quarantine: any SelectiveQuarantineBoundary
    private let operationGate: SelectiveOwnedOperationGate

    init(store: SelectiveStateStore, runtime: any SelectiveOperationRuntime,
         quarantine: any SelectiveQuarantineBoundary,
         operationGate: SelectiveOwnedOperationGate = .shared) {
        self.store = store
        self.runtime = runtime
        self.quarantine = quarantine
        self.operationGate = operationGate
    }

    func remove(_ operation: SelectiveCacheOperation) async throws {
        let gateID = await operationGate.acquire()
        do {
            try Task.checkCancellation()
            try await performRemoval(operation)
            await operationGate.release(gateID)
        } catch {
            await operationGate.release(gateID)
            throw error
        }
    }

    private func performRemoval(_ operation: SelectiveCacheOperation) async throws {
        guard operation.fingerprint.isRemovablePeerCache else { throw SelectiveRemovalError.ineligibleFile }
        guard await runtime.validateBindingAndIntent(identity: operation.identity, generation: operation.generation) else {
            throw SelectiveRemovalError.bindingOrIntentChanged
        }
        guard !(await runtime.hasUserPause(folderID: operation.identity.folderID)) else {
            throw SelectiveRemovalError.userPaused
        }
        try await store.begin(operation)
        var currentOperation = operation
        var stage = operation.stage
        var pauseOwned = false
        do {
            try await runtime.installOperationFence(SelectiveOperationFence(operation: operation))
            try await validate(operation)
            try await runtime.applyExclusion(for: operation.identity, generation: operation.generation)
            try await validate(operation)
            _ = try await advance(operation.id, from: stage, to: .exclusionApplied); stage = .exclusionApplied
            try await validate(operation)
            try await runtime.awaitSuccessfulActiveScan(folderID: operation.identity.folderID, generation: operation.generation)
            try await validate(operation)
            guard await runtime.isQuarantineSubtreeIgnored(
                folderID: operation.identity.folderID,
                relativeDirectory: SelectiveQuarantinePolicy.directoryName
            ) else { throw SelectiveRemovalError.quarantineNotIgnored }
            _ = try await advance(operation.id, from: stage, to: .scanCompleted); stage = .scanCompleted
            try await validate(operation)
            guard !(await runtime.hasUserPause(folderID: operation.identity.folderID)) else {
                throw SelectiveRemovalError.userPaused
            }
            try await runtime.acquireOwnedPause(folderID: operation.identity.folderID, operationID: operation.id)
            pauseOwned = true
            try await validate(operation)
            _ = try await advance(operation.id, from: stage, to: .paused); stage = .paused
            try await validate(operation)
            let plannedQuarantineName = SelectiveQuarantinePolicy.relativeName(for: operation.id)
            currentOperation = try await advance(operation.id, from: stage, to: .quarantining,
                                                 quarantineName: plannedQuarantineName)
            stage = .quarantining
            try await validate(operation)
            let quarantineName = try await quarantine.quarantine(currentOperation)
            guard quarantineName == plannedQuarantineName else { throw SelectiveRemovalError.quarantineNameChanged }
            currentOperation = try await advance(operation.id, from: stage, to: .quarantined,
                                                 quarantineName: quarantineName)
            stage = .quarantined
            try await validate(operation)
            try await runtime.stopExactOwnedEngine(folderID: operation.identity.folderID, operationID: operation.id)
            guard await runtime.isExactOwnedEngineStopped(folderID: operation.identity.folderID) else {
                throw SelectiveRemovalError.engineNotStopped
            }
            try await validate(operation)
            try await runtime.dropLocalMetadata(folderID: operation.identity.folderID, exactRelativePaths: [operation.identity.relativePath])
            try await validate(operation)
            currentOperation = try await advance(operation.id, from: stage, to: .metadataDropped); stage = .metadataDropped
            try await validate(operation)
            try await quarantine.unlinkVerifiedQuarantine(currentOperation)
            try await validate(operation)
            currentOperation = try await advance(operation.id, from: stage, to: .complete); stage = .complete
            try await validate(operation, allowCompleted: true)
            if pauseOwned {
                try await runtime.releaseOwnedPause(folderID: operation.identity.folderID, operationID: operation.id)
                pauseOwned = false
            }
            currentOperation = try await advance(operation.id, from: stage, to: .pauseReleased); stage = .pauseReleased
            try await validate(operation, allowCompleted: true)
            try await runtime.installOperationFence(nil)
        } catch {
            if stage == .quarantined || stage == .quarantining {
                do {
                    try await quarantine.restoreWithoutOverwrite(currentOperation)
                    _ = try? await advance(operation.id, from: stage, to: .restoreRequired)
                } catch {
                    _ = try? await advance(operation.id, from: stage, to: .blocked)
                }
            }
            // Install/retain the compact fence and operation-owned pause on all
            // incomplete paths. Neither action clears an independent user pause.
            try? await runtime.installOperationFence(SelectiveOperationFence(operation: operation))
            if !pauseOwned {
                try? await runtime.acquireOwnedPause(folderID: operation.identity.folderID, operationID: operation.id)
            }
            throw error
        }
    }

    private func advance(_ id: UUID, from: SelectiveOperationStage, to: SelectiveOperationStage,
                         quarantineName: String? = nil) async throws -> SelectiveCacheOperation {
        try await store.advanceOperation(id: id, from: from, to: to, quarantineName: quarantineName)
    }

    private func validate(_ operation: SelectiveCacheOperation, allowCompleted: Bool = false) async throws {
        guard let persisted = try await store.operation(id: operation.id),
              persisted.identity == operation.identity,
              persisted.generation == operation.generation,
              persisted.fingerprint == operation.fingerprint else {
            throw SelectiveRemovalError.bindingOrIntentChanged
        }
        guard await runtime.validateBindingAndIntent(identity: operation.identity, generation: operation.generation)
        else { throw SelectiveRemovalError.bindingOrIntentChanged }
        if !allowCompleted, persisted.stage.isTerminal { throw SelectiveRemovalError.operationFenced }
    }
}

enum SelectiveRemovalError: Error, Equatable {
    case ineligibleFile
    case engineNotStopped
    case folderBindingChanged
    case intentChanged
    case operationFenced
    case userPaused
    case quarantineNotIgnored
    case bindingOrIntentChanged
    case quarantineNameChanged
}
