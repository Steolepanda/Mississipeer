#if os(macOS)
import CryptoKit
import Darwin
import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

final class AgentSyncTests: XCTestCase {
    func testParserRejectsAmbiguousSelectionsUnsafePathsAndIgnoredFlags() throws {
        let id = UUID().uuidString
        for args in [
            ["status", "--folder", id, "--path", "/tmp"],
            ["checkpoint", "--folder", id, "--file", "../x"],
            ["checkpoint", "--folder", id, "--file", "x", "--file", "x"],
            ["pause", "--folder", id, "--file", "x"],
            ["wait-until-synced", "--revision", AgentSyncKey.of("r"), "--timeout", "nan"],
            ["resume", "--folder", id, "--timeout", "0"]
        ] { XCTAssertThrowsError(try AgentCLICommand.parse(args)) }
        let command = try AgentCLICommand.parse(["wait-until-synced", "--revision", AgentSyncKey.of("r"), "--local-only", "--json"])
        isTrue(command.localOnly)
        equal(command.timeout, 300)
        equal(AgentSyncService.pollInterval, 5)
        equal(try AgentCLICommand.parse(["pause", "--folder", id]).timeout, 30)
    }

    func testCheckpointScansExactPathsAndStoresPrivateRevision() async throws {
        let f = try await AgentTestFixture.make()
        let id = try await f.capture(checkpoint: true)
        equal(await f.api.scannedPaths(), ["file.txt"])
        let revision = try await f.revisions.load(id)
        equal(revision.files[0].path, "file.txt")
        let permissions = try FileManager.default.attributesOfItem(atPath: f.tokenDirectory.appendingPathComponent(id + ".json").path)
        equal((permissions[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let result = try await f.service.wait(id: id, localOnly: false, timeout: 1)
        equal(result.state, "synced")
    }

    func testStatusFindsContainingFolderAndNeverMatchesAdjacentPrefix() async throws {
        let f = try await AgentTestFixture.make()
        equal(try await f.service.resolveFolder(path: f.root.appendingPathComponent("sub/file.swift").path), f.folder)
        await fails(.unknownFolder) { _ = try await f.service.resolveFolder(path: f.root.path + "-other") }
    }

    func testTemporaryOrUnknownAvailabilityCannotAcknowledgeRevision() async throws {
        let f = try await AgentTestFixture.make()
        let token = try await f.revisions.load(try await f.capture())
        for temporary: Bool? in [true, nil] {
            await f.api.availability(temporary: temporary)
            equal(try await f.service.check(token, localOnly: false).state, "waiting")
        }
    }

    func testHundredPercentCompletionCannotAcknowledgeUnreceivedRevision() async throws {
        let f = try await AgentTestFixture.make()
        let token = try await f.revisions.load(try await f.capture())
        await f.api.availability(available: false)
        let report = try await f.service.check(token, localOnly: false)
        equal(report.state, "waiting")
        isTrue(report.acknowledgedPeers.isEmpty)
    }

    func testOfflinePausedAndNonSharingPeersDoNotCount() async throws {
        let f = try await AgentTestFixture.make()
        let token = try await f.revisions.load(try await f.capture())
        for state in ["paused", "notSharing", "unknown"] {
            await f.api.peerState(state)
            equal(try await f.service.check(token, localOnly: false).state, "waiting")
            isTrue(try await f.service.status(folder: f.folder, paths: ["file.txt"], page: 1)
                .folders[0].files[0].acknowledgedPeers.isEmpty)
        }
        await f.api.peerState("valid", connected: false)
        equal(try await f.service.check(token, localOnly: false).state, "waiting")
        isTrue(try await f.service.status(folder: f.folder, paths: ["file.txt"], page: 1)
            .folders[0].files[0].acknowledgedPeers.isEmpty)
    }

    func testSupersededVersionFailsEvenWhenFolderIsIdleAndPeerIsComplete() async throws {
        let f = try await AgentTestFixture.make()
        let token = try await f.revisions.load(try await f.capture())
        await f.api.version(["ABC:2"])
        await fails(.superseded) { _ = try await f.service.check(token, localOnly: false) }
    }

    func testFinalRevalidationRejectsRevisionChangedDuringAcknowledgementReads() async throws {
        let f = try await AgentTestFixture.make()
        let token = try await f.revisions.load(try await f.capture())
        await f.api.changeOnCompletion()
        await fails(.superseded) { _ = try await f.service.check(token, localOnly: false) }
    }

    func testIncomingRevisionWaitsForLocalIndexAndRequiresBytes() async throws {
        let f = try await AgentTestFixture.make()
        await f.api.localMissing(true)
        let id = try await f.capture()
        let token = try await f.revisions.load(id)
        isFalse(try await f.service.check(token, localOnly: true).localReady)
        await f.api.localMissing(false)
        equal(try await f.service.check(token, localOnly: true).state, "synced")
    }

    func testSameSizeEditWithRestoredTimestampCannotReuseAcknowledgement() async throws {
        let f = try await AgentTestFixture.make()
        let token = try await f.revisions.load(try await f.capture())
        let path = f.root.appendingPathComponent("file.txt")
        let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
        try Data("world".utf8).write(to: path)
        try FileManager.default.setAttributes([.modificationDate: attributes[.modificationDate]!], ofItemAtPath: path.path)
        await fails(.unindexedChange) { _ = try await f.service.check(token, localOnly: false) }
        await fails(.unindexedChange) { _ = try await f.capture(checkpoint: true) }
    }

    func testNoPeerWaitRequiresExplicitLocalOnly() async throws {
        let f = try await AgentTestFixture.make(peers: false)
        let id = try await f.capture()
        await fails(.noPeers) { _ = try await f.service.wait(id: id, localOnly: false, timeout: 1) }
        equal(try await f.service.wait(id: id, localOnly: true, timeout: 1).state, "synced")
    }

    func testPeerRemovalOrFolderRepointingInvalidatesToken() async throws {
        let f = try await AgentTestFixture.make()
        let token = try await f.revisions.load(try await f.capture())
        _ = try await f.configuration.update { $0.folders[0].sharedWithSyncthingDeviceIDs = [] }
        await f.api.removePeers()
        await fails(.membershipChanged) { _ = try await f.service.check(token, localOnly: false) }
        _ = try await f.configuration.update { $0.folders[0].localURL = f.root.deletingLastPathComponent() }
        await fails(.configurationChanged) { _ = try await f.service.check(token, localOnly: true) }
    }

    func testDeletionRevisionRequiresLocalAbsence() async throws {
        let f = try await AgentTestFixture.make()
        await f.api.deleted()
        let id = try await f.capture()
        let token = try await f.revisions.load(id)
        await fails(.unindexedChange) { _ = try await f.service.check(token, localOnly: true) }
        try FileManager.default.removeItem(at: f.root.appendingPathComponent("file.txt"))
        equal(try await f.service.check(token, localOnly: true).state, "synced")
    }

    func testEmptyAndMultipleBlockFileBytesMatchPinnedHashAlgorithm() throws {
        let root = TestScratch.makeDirectory()
        for bytes in [Data(), Data(repeating: 7, count: 128 * 1024 + 19)] {
            try bytes.write(to: root.appendingPathComponent("f"))
            let target = AgentSyncRevision.File(path: "f", version: ["ABC:1"], deleted: false,
                size: Int64(bytes.count), blocksHash: AgentTestFixture.blocksHash(bytes),
                blockCount: max(1, (bytes.count + 128 * 1024 - 1) / (128 * 1024)))
            isTrue(try AgentSyncFileBytes.matches(target, under: root))
        }
        // A shrunk file may retain a larger block size. Inferring from size
        // alone would split these bytes differently and reject valid content.
        let bytes = Data(repeating: 9, count: 128 * 1024 + 19)
        try bytes.write(to: root.appendingPathComponent("f"))
        let retained = AgentSyncRevision.File(path: "f", version: ["ABC:2"], deleted: false,
            size: Int64(bytes.count), blocksHash: AgentTestFixture.blocksHash(bytes, blockSize: 256 * 1024), blockCount: 1)
        isTrue(try AgentSyncFileBytes.matches(retained, under: root))
    }

    func testFileFingerprintRejectsSymlinksAndNonRegularFiles() throws {
        let root = TestScratch.makeDirectory()
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("link").path, withDestinationPath: "/etc/hosts")
        let target = AgentSyncRevision.File(path: "link", version: ["ABC:1"], deleted: false, size: 0, blocksHash: Data(repeating: 0, count: 32))
        XCTAssertThrowsError(try AgentSyncFileBytes.matches(target, under: root))
        let pipe = root.appendingPathComponent("fifo")
        equal(mkfifo(pipe.path, 0o600), 0)
        var fifo = target
        fifo.path = "fifo"
        XCTAssertThrowsError(try AgentSyncFileBytes.matches(fifo, under: root))
    }

    func testPausePersistsBeforeDaemonPatchAndResumeUsesSameStore() async throws {
        let f = try await AgentTestFixture.make()
        await f.api.observePauseStore(f.configuration)
        isTrue(try await f.service.setPaused(folder: f.folder, paused: true, timeout: 1).applied)
        isTrue(await f.api.persistedBeforePatch())
        let otherStore = SyncConfigurationStore(fileURL: f.configurationURL)
        isTrue(try await otherStore.load().folders[0].isPaused)
        isTrue(try await f.service.setPaused(folder: f.folder, paused: false, timeout: 1).applied)
        isFalse(try await otherStore.load().folders[0].isPaused)
    }

    func testFailedPauseRetainsIntentAndInvalidDeadlineDoesNotWrite() async throws {
        let f = try await AgentTestFixture.make()
        await fails(.usage) { _ = try await f.service.setPaused(folder: f.folder, paused: true, timeout: .nan) }
        isFalse(try await f.configuration.load().folders[0].isPaused)
        await f.api.failPause()
        do { _ = try await f.service.setPaused(folder: f.folder, paused: true, timeout: 1); XCTFail("expected failure") }
        catch {}
        isTrue(try await f.configuration.load().folders[0].isPaused)
    }

    func testWaitDeadlineCancelsHeldNetworkOperation() async throws {
        let f = try await AgentTestFixture.make()
        let id = try await f.capture()
        await f.api.holdReads()
        let start = ContinuousClock.now
        await fails(.timeout) { _ = try await f.service.wait(id: id, localOnly: false, timeout: 0.05) }
        XCTAssertLessThan(start.duration(to: .now), .seconds(1))
    }

    func testStatusRedactsErrorsPathsDeviceIDsAndPendingNames() async throws {
        let f = try await AgentTestFixture.make()
        await f.api.reportErrors()
        let report = try await f.service.status(folder: f.folder, paths: ["file.txt"], page: 2)
        let json = String(decoding: try JSONEncoder.agentJSON.encode(report), as: UTF8.self)
        for secret in [AgentTestFixture.peer, AgentTestFixture.local, f.root.path, "/private", "file.txt", "secret-key"] {
            isFalse(json.contains(secret), secret)
        }
        equal(report.folders[0].errorCount, 1)
        equal(report.folders[0].pendingPage, 2)
        equal(report.folders[0].peers[0].pendingItems, 0)
    }

    func testPauseDeadlineIncludesInitialRuntimeReadAndDoesNotPersistOnTimeout() async throws {
        let f = try await AgentTestFixture.make()
        await f.api.holdReads()
        await fails(.timeout) { _ = try await f.service.setPaused(folder: f.folder, paused: true, timeout: 0.05) }
        isFalse(try await f.configuration.load().folders[0].isPaused)
    }

    func testRevisionBoundsAndSafePathsAreCheckedBeforeStorage() async throws {
        let f = try await AgentTestFixture.make()
        let id = try await f.capture()
        var token = try await f.revisions.load(id)
        token.files[0].path = "../escaped"
        XCTAssertThrowsError(try token.validate())
        token.files[0].path = "file.txt"
        for index in 0..<512 {
            try Data().write(to: f.tokenDirectory.appendingPathComponent("reserved-\(index)"))
        }
        token.files[0].version = ["ABC:2"]
        await fails(.revisionStoreFull) { _ = try await f.revisions.save(token) }
        await fails(.unsafePath) { try await f.revisions.requireOutsideSyncedRoots([f.tokenDirectory.deletingLastPathComponent()]) }
    }

    func testEmptyPinnedRESTCollectionsDecodeNullAsNoWork() throws {
        let need = try JSONDecoder().decode(SyncthingNeedDTO.self,
            from: Data(#"{"progress":null,"queued":null,"rest":null,"page":1,"perpage":100}"#.utf8))
        isTrue(need.allEntries.isEmpty)
        let errors = try JSONDecoder().decode(SyncthingFolderErrorsDTO.self, from: Data(#"{"errors":null}"#.utf8))
        isTrue(errors.errors.isEmpty)
    }

    func testRevisionStoreRejectsTamperingNewerSchemaAndSymlink() async throws {
        let f = try await AgentTestFixture.make()
        let id = try await f.capture()
        let path = f.tokenDirectory.appendingPathComponent(id + ".json")
        var token = try await f.revisions.load(id)
        token.schemaVersion = 2
        XCTAssertThrowsError(try token.validate())
        token.schemaVersion = 1
        token.files[0].version = ["ABC:2"]
        try JSONEncoder.agentJSON.encode(token).write(to: path)
        await fails(.invalidRevision) { _ = try await f.revisions.load(id) }
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createSymbolicLink(atPath: path.path, withDestinationPath: "/etc/hosts")
        await fails(.invalidRevision) { _ = try await f.revisions.load(id) }
    }

    // MARK: Holds (DEC-0040)

    func testHoldPausesWithoutTouchingTheOwnersPauseAndLastReleaseResumes() async throws {
        let f = try await AgentTestFixture.make()
        let first = try await f.service.hold(folder: f.folder, session: "a", agent: "One", timeout: 5)
        equal(first?.applied, true)
        let second = try await f.service.hold(folder: f.folder, session: "b", agent: "Two", timeout: 5)
        equal(second?.applied, true)
        equal(try await f.configuration.load().folders[0].isPaused, false)
        equal(try await f.service.status(folder: f.folder, paths: [], page: 1).folders[0].agentHolds, 2)
        equal(try await f.service.release(session: "a", timeout: 5).folders, [])
        isTrue(await f.api.paused)
        await fails(.folderHeld) { _ = try await f.service.setPaused(folder: f.folder, paused: false, timeout: 5) }
        isTrue(await f.api.paused)
        equal(try await f.service.release(session: "b", timeout: 5).folders, [f.folder])
        isFalse(await f.api.paused)
        await fails(.holdNotFound) { _ = try await f.service.renew(session: "b") }
        equal(try await f.service.release(session: "b", timeout: 5).applied, true)
    }

    func testReleaseLeavesAFolderTheOwnerPaused() async throws {
        let f = try await AgentTestFixture.make()
        _ = try await f.service.setPaused(folder: f.folder, paused: true, timeout: 5)
        _ = try await f.service.hold(folder: f.folder, session: "a", agent: "One", timeout: 5)
        _ = try await f.service.release(session: "a", timeout: 5)
        isTrue(await f.api.paused)
    }

    func testAHoldTheEngineRefusesIsSavedButNeverReportedAsApplied() async throws {
        let f = try await AgentTestFixture.make()
        await f.api.failPause()
        let report = try await f.service.hold(folder: f.folder, session: "a", agent: "One", timeout: 5)
        equal(report?.applied, false)
        equal(report?.error, .unavailable)
        isTrue(f.configuration.holds.isHeld(f.folder))
    }

    func testClaudeHookHoldsForATurnAndRespectsSyncNow() async throws {
        let f = try await AgentTestFixture.make()
        func send(_ event: String, at now: Date = Date()) async throws {
            try await f.service.handleHook(
                AgentHookInput(session_id: "s1", cwd: f.root.path, hook_event_name: event), projectDirectory: nil, now: now)
        }
        try await send("UserPromptSubmit")
        isTrue(await f.api.paused)
        let started = try f.configuration.holds.load().holds[0].renewedAt
        try await send("PreToolUse", at: started.addingTimeInterval(59))
        equal(try f.configuration.holds.load().holds[0].renewedAt, started)
        try await send("PreToolUse", at: started.addingTimeInterval(60))
        equal(try f.configuration.holds.load().holds[0].renewedAt, started.addingTimeInterval(60))
        try await send("Stop")
        isFalse(await f.api.paused)

        try await send("PreToolUse") // work that carries on without a new prompt
        isTrue(f.configuration.holds.isHeld(f.folder))
        try f.configuration.holds.overrideHolds(on: f.folder)
        try await send("PreToolUse")
        isFalse(f.configuration.holds.isHeld(f.folder), "Sync Now wins until the next prompt")
        try await send("UserPromptSubmit")
        isTrue(f.configuration.holds.isHeld(f.folder))
        try await send("SessionEnd")
        try await send("SomethingNew")
        isFalse(f.configuration.holds.isHeld(f.folder))
    }

    func testHoldArgumentsAreChecked() throws {
        let id = UUID().uuidString
        for args in [["hold"], ["renew"], ["release"], ["hold", "--folder", id, "--hold", "bad key"],
                     ["renew", "--hold", "a", "--timeout", "5"], ["hold", "--folder", id, "--file", "x"],
                     ["pause", "--folder", id, "--agent", "x"]] {
            XCTAssertThrowsError(try AgentCLICommand.parse(args), "\(args)")
        }
        equal(try AgentCLICommand.parse(["hold", "--folder", id, "--agent", "Me"]).agent, "Me")
        equal(try AgentCLICommand.parse(["claude-hook"]).name, "claude-hook")
    }

    private func equal<T: Equatable>(_ actual: T, _ expected: T, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual, expected, file: file, line: line)
    }
    private func isTrue(_ condition: Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(condition, message, file: file, line: line)
    }
    private func isFalse(_ condition: Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(condition, message, file: file, line: line)
    }

    private func fails(_ expected: AgentSyncFailure, _ operation: () async throws -> Void,
                       file: StaticString = #filePath, line: UInt = #line) async {
        do { try await operation(); XCTFail("expected \(expected)", file: file, line: line) }
        catch { equal(error as? AgentSyncFailure, expected, file: file, line: line) }
    }
}

private struct AgentTestFixture {
    static let local = "AEAQCAI-BAEAQCA-AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC"
    static let peer = "AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC-CAIBAEA-QCAIBA7"
    var folder: UUID
    var root: URL
    var configurationURL: URL
    var tokenDirectory: URL
    var configuration: SyncConfigurationStore
    var api: AgentTestAPI
    var revisions: AgentSyncRevisionStore
    var service: AgentSyncService

    static func blocksHash(_ data: Data, blockSize: Int = 128 * 1024) -> Data {
        var aggregate = SHA256()
        if data.isEmpty { aggregate.update(data: Data(SHA256.hash(data: data))) }
        for start in stride(from: 0, to: data.count, by: blockSize) {
            aggregate.update(data: Data(SHA256.hash(data: data[start..<min(data.count, start + blockSize)])))
        }
        return Data(aggregate.finalize())
    }

    static func make(peers: Bool = true) async throws -> Self {
        let base = TestScratch.makeDirectory()
        let root = base.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let data = Data("hello".utf8)
        try data.write(to: root.appendingPathComponent("file.txt"))
        let id = UUID()
        let configURL = base.appendingPathComponent("configuration.json")
        let configuration = SyncConfigurationStore(fileURL: configURL)
        try await configuration.save(SyncConfiguration(folders: [ManagedSyncFolderRecord(id: id,
            syncthingFolderID: "agent-test", libraryID: nil, name: "Private", localURL: root,
            mode: .sendReceive, sharedWithSyncthingDeviceIDs: peers ? [peer] : [], isControlFolder: false, createdAt: Date())]))
        let raw = SyncthingFileRecordDTO(name: "file.txt", type: "FILE_INFO_TYPE_FILE", size: 5,
            deleted: false, ignored: false, invalid: false, sequence: 1, version: ["ABC:1"], blocksHash: blocksHash(data), mustRescan: false, numBlocks: 1)
        let api = AgentTestAPI(root: root, peers: peers, record: raw)
        let directory = base.appendingPathComponent("AgentRevisions")
        let revisions = AgentSyncRevisionStore(directory: directory)
        let service = AgentSyncService(configurationStore: configuration, api: api, revisions: revisions)
        return Self(folder: id, root: root, configurationURL: configURL, tokenDirectory: directory,
                    configuration: configuration, api: api, revisions: revisions, service: service)
    }
    func capture(checkpoint: Bool = false) async throws -> String {
        try await service.capture(folder: folder, paths: ["file.txt"], peers: [], checkpoint: checkpoint)
    }
}

private actor AgentTestAPI: AgentSyncthingAPI {
    var root: URL
    var hasPeers: Bool
    var record: SyncthingFileRecordDTO
    var temporary: Bool? = false
    var available = true
    var connected = true
    var remoteState = "valid"
    var missingLocal = false
    var paused = false
    var paths: [String] = []
    var errors = false
    var pauseStore: SyncConfigurationStore?
    var sawPersisted = false
    var pauseFails = false
    var holding = false
    var changeAfterCompletion = false

    init(root: URL, peers: Bool, record: SyncthingFileRecordDTO) { self.root = root; hasPeers = peers; self.record = record }
    func systemStatus() async throws -> SyncthingSystemStatusDTO {
        if holding { try await Task.sleep(for: .seconds(30)) }
        return SyncthingSystemStatusDTO(myID: AgentTestFixture.local)
    }
    func folders() -> [SyncthingFolderConfigurationDTO] {
        [SyncthingFolderConfigurationDTO(id: "agent-test", label: "Private", path: root.path, type: "sendreceive",
            devices: (hasPeers ? [AgentTestFixture.local, AgentTestFixture.peer] : [AgentTestFixture.local]).map(SyncthingFolderDeviceDTO.init), paused: paused)]
    }
    func connections() -> SyncthingConnectionsDTO {
        SyncthingConnectionsDTO(connections: [AgentTestFixture.peer: SyncthingConnectionDTO(connected: connected)])
    }
    func folderStatus(id: String) -> SyncthingFolderStatusDTO {
        SyncthingFolderStatusDTO(state: "idle", needBytes: 0, needFiles: 0, errors: errors ? 1 : 0)
    }
    func folderErrors(id: String) -> [SyncthingFolderErrorDTO] {
        errors ? [SyncthingFolderErrorDTO(path: "/private/file.txt", error: "secret-key at /private")] : []
    }
    func need(folderID: String, page: Int, perPage: Int) -> SyncthingNeedDTO {
        SyncthingNeedDTO(progress: [], queued: [], rest: [SyncthingNeedEntryDTO(name: "/private/file.txt", size: 1)])
    }
    func fileInfo(folderID: String, relativePath: String) -> SyncthingFileDTO {
        SyncthingFileDTO(availability: available ? [SyncthingFileAvailabilityDTO(id: AgentTestFixture.peer, fromTemporary: temporary)] : [],
                        global: record, local: missingLocal ? nil : record)
    }
    func completion(folderID: String, deviceID: String) -> SyncthingCompletionDTO {
        if changeAfterCompletion { record.version = ["ABC:2"] }
        return SyncthingCompletionDTO(completion: 100, needBytes: 0, needItems: 0, needDeletes: 0, remoteState: remoteState)
    }
    func scan(folderID: String, relativePaths: [String]) { paths = relativePaths }
    func setFolderPaused(id: String, paused: Bool) async throws {
        if let pauseStore { sawPersisted = try await pauseStore.load().folders[0].isPaused == paused }
        if pauseFails { throw AgentSyncFailure.unavailable }
        self.paused = paused
    }
    func scannedPaths() -> [String] { paths }
    func availability(available: Bool = true, temporary: Bool? = false) { self.available = available; self.temporary = temporary }
    func peerState(_ state: String, connected: Bool = true) { remoteState = state; self.connected = connected }
    func version(_ vector: [String]) { record.version = vector }
    func localMissing(_ missing: Bool) { missingLocal = missing }
    func removePeers() { hasPeers = false }
    func deleted() { record.deleted = true; record.size = 0; record.blocksHash = nil; record.numBlocks = 0 }
    func observePauseStore(_ store: SyncConfigurationStore) { pauseStore = store }
    func persistedBeforePatch() -> Bool { sawPersisted }
    func failPause() { pauseFails = true }
    func holdReads() { holding = true }
    func reportErrors() { errors = true }
    func changeOnCompletion() { changeAfterCompletion = true }
}
#endif
