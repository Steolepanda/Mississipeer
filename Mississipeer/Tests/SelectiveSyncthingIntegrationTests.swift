#if os(macOS)
import CryptoKit
import Foundation
import PeerSyncKit
import SQLite3
import XCTest
@testable import Mississipeer

final class SelectiveSyncthingIntegrationTests: XCTestCase {
    private var ownedPeers: [SelectiveSyncthingPeer] = []
    private var privateScratchRoots: [URL] = []

    override func tearDown() async throws {
        var cleanupError: Error?
        for peer in ownedPeers.reversed() {
            do {
                try await peer.terminateConfirmed()
            } catch {
                cleanupError = cleanupError ?? error
            }
        }

        if cleanupError == nil {
            for root in privateScratchRoots.reversed() {
                do {
                    try FileManager.default.removeItem(at: root)
                } catch {
                    cleanupError = cleanupError ?? error
                }
            }
        }
        ownedPeers.removeAll()
        privateScratchRoots.removeAll()
        try await super.tearDown()
        if let cleanupError { throw cleanupError }
    }

    func testSQLiteVersionWitnessNormalizesRESTShortIDsWithoutCollisions() {
        XCTAssertTrue(versionCountersMatch(databaseVersion: "0000000000000001:2", restVersion: ["AAAAAAA:2"]))
        XCTAssertTrue(versionCountersMatch(
            databaseVersion: "0000000000000001:2,0123456789abcdef:7",
            restVersion: ["AERUKZ4:7", "AAAAAAA:2"]
        ), "SQLite full IDs normalize big-endian to REST's seven-character Base32 prefix independent of counter order")
        XCTAssertTrue(versionCountersMatch(databaseVersion: "ffffffffffffffff:9", restVersion: ["7777777:9"]))
        XCTAssertFalse(versionCountersMatch(databaseVersion: "0123456789abcdef:7", restVersion: ["AERUKZ4:8"]))
        XCTAssertFalse(versionCountersMatch(
            databaseVersion: "0000000000000001:2,0000000000000002:3",
            restVersion: ["AAAAAAA:2", "AAAAAAA:3"]
        ), "Colliding seven-character prefixes must fail closed")
        XCTAssertFalse(versionCountersMatch(databaseVersion: "invalid", restVersion: ["AAAAAAA:2"]))
    }

    func testGlobalBrowseIgnoreSelectionPriorityAndPausedRelaunch() async throws {
        try await requireOptIn()
        let scratch = try privateScratchDirectory()

        let sourceFiles: [(String, Data)] = [
            ("root.txt", Data("root-indexed".utf8)),
            ("nested/selected.txt", Data("selected-content".utf8)),
            ("nested/sibling.txt", Data("sibling-content".utf8)),
            ("nested/deeper/hidden.txt", Data("depth-limited".utf8)),
            ("nested/slow-a.bin", deterministicData(count: 24 * 1_024 * 1_024, seed: 31)),
            ("nested/slow-b.bin", deterministicData(count: 4 * 1_024 * 1_024, seed: 47)),
            ("nested/slow-c.bin", deterministicData(count: 4 * 1_024 * 1_024, seed: 59)),
            ("nested/slow-d.bin", deterministicData(count: 4 * 1_024 * 1_024, seed: 71))
        ]
        let pair = try await makePair(
            scratch: scratch,
            folderID: "selective-probe",
            sourceFiles: sourceFiles,
            sourceFolderType: "sendonly",
            receiverMaxReceiveKbps: 32,
            receiverPullerMaxPendingKiB: 128,
            receiverCopiers: 1,
            receiverOrder: "largestFirst"
        )
        let sourceHashes = try hashFiles(sourceFiles, under: pair.sourceFolder)

        try await pair.waitForConnection()
        try await pair.source.client.scan(folderID: pair.folderID)
        try await waitUntil("remote index became available") {
            let browse = try? await pair.receiver.client.browse(folderID: pair.folderID, levels: 0)
            return browse?.contains(where: { $0.name == "root.txt" }) == true
        }

        let currentOptions = try await pair.receiver.client.options()
        XCTAssertEqual(currentOptions.globalAnnounceEnabled, false)
        XCTAssertEqual(currentOptions.localAnnounceEnabled, false)
        XCTAssertEqual(currentOptions.relaysEnabled, false)
        XCTAssertEqual(currentOptions.natEnabled, false)
        XCTAssertEqual(currentOptions.limitBandwidthInLan, true)
        XCTAssertEqual(Set(currentOptions.listenAddresses ?? []), ["tcp://127.0.0.1:\(pair.receiver.syncPort)"])
        let priorityFolder = try await pair.receiver.client.folders().first(where: { $0.id == pair.folderID })
        XCTAssertEqual(priorityFolder?.pullerMaxPendingKiB, 128, "The priority fixture caps outstanding blocks to leave an observable queued tail")
        XCTAssertEqual(priorityFolder?.copiers, 1)
        XCTAssertEqual(priorityFolder?.order, "largestFirst")

        let depthZero = try await pair.receiver.client.browse(folderID: pair.folderID, levels: 0)
        XCTAssertTrue(depthZero.contains(where: { $0.name == "root.txt" }))
        let depthZeroNested = try XCTUnwrap(depthZero.first(where: { $0.name == "nested" }))
        XCTAssertTrue(depthZeroNested.children?.isEmpty ?? true)
        let depthOne = try await pair.receiver.client.browse(folderID: pair.folderID, levels: 1)
        let nested = try XCTUnwrap(depthOne.first(where: { $0.name == "nested" }))
        let nestedNames = Set(nested.children?.map(\.name) ?? [])
        XCTAssertTrue(nestedNames.contains("selected.txt"))
        XCTAssertTrue(nestedNames.contains("sibling.txt"))
        let deeper = try XCTUnwrap(nested.children?.first(where: { $0.name == "deeper" }))
        XCTAssertTrue(deeper.children?.isEmpty ?? true)

        let ignoredFile = try await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt")
        XCTAssertNotNil(ignoredFile.global)
        try assertNeverAcquiredLocalRecord(
            ignoredFile,
            at: pair.receiverFolder.appendingPathComponent("nested/selected.txt")
        )

        let selectedPatterns = ["!nested/selected.txt", "nested/", "*"]
        _ = try await pair.receiver.client.setIgnores(folderID: pair.folderID, patterns: selectedPatterns)
        let selectedPathURL = pair.receiverFolder.appendingPathComponent("nested/selected.txt")
        try await waitUntil("selected file bytes and exact live local index record arrived") {
            guard let data = try? Data(contentsOf: selectedPathURL),
                  SHA256.hash(data: data) == SHA256.hash(data: sourceFiles[1].1),
                  let file = try? await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt"),
                  let local = file.local else { return false }
            return local.name == "nested/selected.txt"
                && local.size == Int64(sourceFiles[1].1.count)
                && local.version != nil
                && local.version == file.global?.version
                && local.deleted != true
                && local.ignored != true
                && local.invalid != true
        }
        let acquiredSelected = try await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt")
        let acquiredSelectedLocal = try XCTUnwrap(acquiredSelected.local)
        XCTAssertEqual(acquiredSelectedLocal.name, "nested/selected.txt")
        XCTAssertGreaterThan(acquiredSelectedLocal.size ?? 0, 0)
        XCTAssertNotEqual(acquiredSelectedLocal.ignored, true)
        let acquiredSelectedVersion = try XCTUnwrap(acquiredSelectedLocal.version)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pair.receiverFolder.appendingPathComponent("nested/sibling.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pair.receiverFolder.appendingPathComponent("nested/deeper/hidden.txt").path))

        let queuePatterns = [
            "!nested/selected.txt",
            "!nested/slow-a.bin",
            "!nested/slow-b.bin",
            "!nested/slow-c.bin",
            "!nested/slow-d.bin",
            "nested/",
            "*"
        ]
        _ = try await pair.receiver.client.setIgnores(folderID: pair.folderID, patterns: queuePatterns)
        let queueIgnoreState = try await pair.receiver.client.loadIgnores(folderID: pair.folderID)
        XCTAssertEqual(queueIgnoreState.ignore, queuePatterns)
        try await pair.receiver.client.scan(folderID: pair.folderID)
        var needSummary = "unavailable"
        var capturedQueuedNeed: SyncthingNeedDTO?
        do {
            try await waitUntil("selected items entered active and queued transfer sections") {
                guard let need = try? await pair.receiver.client.need(folderID: pair.folderID, perPage: 100) else { return false }
                let status = try? await pair.receiver.client.folderStatus(id: pair.folderID)
                let sample = try? await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "nested/slow-a.bin")
                let slowFilesPresent = ["slow-a.bin", "slow-b.bin", "slow-c.bin", "slow-d.bin"].map {
                    FileManager.default.fileExists(atPath: pair.receiverFolder.appendingPathComponent("nested/\($0)").path)
                }
                let ignoredText = sample?.local?.ignored.map { String($0) } ?? "unknown"
                let localName = sample?.local?.name ?? "unknown"
                needSummary = "progress=\(need.progress.map(\.name)); queued=\(need.queued.map(\.name)); rest=\(need.rest.map(\.name)); needFiles=\(status?.needFiles.map { String($0) } ?? "unknown"); localName=\(localName); localIgnored=\(ignoredText); slowFilesPresent=\(slowFilesPresent); ignoreCount=\(queueIgnoreState.ignore.count); expandedCount=\(queueIgnoreState.expanded?.count ?? -1)"
                let names = Set(need.allEntries.map(\.name))
                let hasQueueTail = ["nested/slow-a.bin", "nested/slow-b.bin", "nested/slow-c.bin", "nested/slow-d.bin"].allSatisfy(names.contains)
                    && !need.progress.isEmpty
                    && need.queued.count >= 2
                if hasQueueTail { capturedQueuedNeed = need }
                return hasQueueTail
            }
        } catch {
            XCTFail("Pinned-daemon need snapshot: \(needSummary)")
            throw error
        }
        let needBeforePriority = try XCTUnwrap(capturedQueuedNeed)
        XCTAssertGreaterThanOrEqual(needBeforePriority.progress.count, 1)
        XCTAssertGreaterThanOrEqual(needBeforePriority.queued.count, 2)
        let queuedBeforePriority = needBeforePriority.queued.map(\.name)
        let targetForPriority = try XCTUnwrap(queuedBeforePriority.last)
        let filePriority = try await pair.receiver.client.prioritize(folderID: pair.folderID, relativePath: targetForPriority)
        XCTAssertEqual(filePriority.queued.first?.name, targetForPriority)
        let needAfterPriority = try await pair.receiver.client.need(folderID: pair.folderID, perPage: 100)
        XCTAssertEqual(needAfterPriority.queued.first?.name, targetForPriority)
        XCTAssertEqual(
            needAfterPriority.queued.dropFirst().map(\.name),
            queuedBeforePriority.filter { $0 != targetForPriority },
            "A prioritized file moves ahead of queued siblings"
        )

        let queuedBeforeDirectoryPriority = needAfterPriority.queued.map(\.name)
        let directoryPriorityStatus: Int
        do {
            _ = try await pair.receiver.client.prioritize(folderID: pair.folderID, relativePath: "nested")
            directoryPriorityStatus = 200
        } catch let SyncthingAPIError.http(status, _) {
            directoryPriorityStatus = status
        }
        XCTAssertEqual(directoryPriorityStatus, 200)
        let needAfterDirectoryPriority = try await pair.receiver.client.need(folderID: pair.folderID, perPage: 100)
        XCTAssertEqual(
            needAfterDirectoryPriority.queued.map(\.name),
            queuedBeforeDirectoryPriority,
            "A directory request must be compared against its queued descendants"
        )

        let sourcePeerID = try await pair.source.client.systemStatus().myID
        var previousReceiveBytes: Int64?
        var activePullObservation = "unavailable"
        do {
            try await waitUntil("folder state is syncing, a file is assigned to progress, and received bytes increase") {
                guard let need = try? await pair.receiver.client.need(folderID: pair.folderID, perPage: 100),
                      let status = try? await pair.receiver.client.folderStatus(id: pair.folderID),
                      let connections = try? await pair.receiver.client.connections(),
                      let connection = connections.connections[sourcePeerID],
                      connection.connected,
                      let receivedBytes = connection.inBytesTotal else { return false }
                let bytesAdvanced = previousReceiveBytes.map { receivedBytes > $0 } ?? false
                previousReceiveBytes = receivedBytes
                activePullObservation = "state=\(status.state ?? "unknown"); progressCount=\(need.progress.count); receivedBytesAdvanced=\(bytesAdvanced)"
                return status.state == "syncing" && !need.progress.isEmpty && bytesAdvanced
            }
        } catch {
            XCTFail("Pinned-daemon active pull observation: \(activePullObservation)")
            throw error
        }
        let pauseEventCursor = try await latestEventID(from: pair.receiver)
        try await pair.receiver.client.setFolderPaused(id: pair.folderID, paused: true)
        try await waitForFolderPausedEvent(from: pair.receiver, folderID: pair.folderID, after: pauseEventCursor)
        try await waitForPausedQuiescence(from: pair.receiver, folderID: pair.folderID)

        let durablePatterns = ["*"]
        _ = try await pair.receiver.client.setIgnores(folderID: pair.folderID, patterns: durablePatterns)
        let preRestartIgnoreState = try await pair.receiver.client.loadIgnores(folderID: pair.folderID)
        XCTAssertEqual(preRestartIgnoreState.ignore, durablePatterns)
        try await pair.receiver.restart()
        try await waitForPausedStartup(from: pair.receiver, folderID: pair.folderID)
        let restartedStatus = try await pair.receiver.client.folderStatus(id: pair.folderID)
        XCTAssertTrue(restartedStatus.state == nil || restartedStatus.state == "", "Syncthing publishes an empty state when a persisted paused folder runner is absent")
        let restartedIgnoreState = try await pair.receiver.client.loadIgnores(folderID: pair.folderID)
        XCTAssertEqual(restartedIgnoreState.ignore, durablePatterns)

        let selectedURL = try XCTUnwrap(SyncthingRelativePathSafety.existingRegularFileURL(
            "nested/selected.txt",
            under: pair.receiverFolder
        ))
        try FileManager.default.removeItem(at: selectedURL)
        for (path, expectedHash) in sourceHashes {
            XCTAssertEqual(try hashFile(pair.sourceFolder.appendingPathComponent(path)), expectedHash)
        }

        try await pair.receiver.client.setFolderPaused(id: pair.folderID, paused: false)
        try await pair.receiver.client.scan(folderID: pair.folderID)
        try await waitUntil("ignored local copy remained absent") {
            guard !FileManager.default.fileExists(atPath: selectedURL.path),
                  let status = try? await pair.receiver.client.folderStatus(id: pair.folderID) else { return false }
            return status.state == "idle"
        }
        let stillGlobal = try await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt")
        XCTAssertNotNil(stillGlobal.global)
        try assertPreviouslyAcquiredIgnoredAbsent(
            stillGlobal,
            relativePath: "nested/selected.txt",
            expectedVersion: acquiredSelectedVersion,
            at: selectedURL
        )

        _ = try await pair.receiver.client.setIgnores(folderID: pair.folderID, patterns: selectedPatterns)
        try await pair.receiver.client.scan(folderID: pair.folderID)
        try await waitUntil("reselected file arrived with its original hash") {
            guard let expectedHash = sourceHashes["nested/selected.txt"],
                  let data = try? Data(contentsOf: pair.receiverFolder.appendingPathComponent("nested/selected.txt")) else { return false }
            return SHA256.hash(data: data) == expectedHash
        }
        try await pair.source.client.scan(folderID: pair.folderID)
        try await waitUntil("reselection retained the source's advertised version") {
            guard let selected = try? await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt"),
                  let source = try? await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt") else { return false }
            return selected.global?.version == source.global?.version
                && selected.global?.deleted != true
                && source.global?.deleted != true
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: pair.receiverFolder.appendingPathComponent("nested/sibling.txt").path))
        XCTAssertEqual(Set(sourceHashes.keys), Set(sourceFiles.map(\.0)))
        for (path, expectedHash) in sourceHashes {
            XCTAssertEqual(try hashFile(pair.sourceFolder.appendingPathComponent(path)), expectedHash)
        }
        _ = directoryPriorityStatus // Recorded by this opt-in probe; evidence records the pinned-daemon result.
    }

    /// DEC-0031: the production patterns from `SelectiveIgnorePatterns` download
    /// exactly the chosen items (anchored, escaped, directories with contents),
    /// never touch the source, and "Download Everything" fetches the rest.
    func testChosenPatternsDownloadOnlyChosenItemsAndDownloadEverything() async throws {
        try await requireOptIn()
        let scratch = try privateScratchDirectory()
        let sourceFiles: [(String, Data)] = [
            ("same.txt", Data("root-same".utf8)),
            ("nested/same.txt", Data("nested-same".utf8)),
            ("nested/notes [draft]*.txt", Data("glob-name".utf8)),
            ("nested/notes x.txt", Data("glob-neighbour".utf8)),
            ("Albums/2024/track.bin", deterministicData(count: 64 * 1_024, seed: 7)),
            ("Albums/cover.bin", deterministicData(count: 8 * 1_024, seed: 11)),
            ("Albums 2/other.bin", Data("prefix-neighbour".utf8))
        ]
        let pair = try await makePair(scratch: scratch, folderID: "selective-chosen", sourceFiles: sourceFiles, sourceFolderType: "sendreceive")
        let sourceHashes = try hashFiles(sourceFiles, under: pair.sourceFolder)
        try await pair.waitForConnection()
        try await pair.source.client.scan(folderID: pair.folderID)
        try await waitUntil("remote index became available") {
            let browse = try? await pair.receiver.client.browse(folderID: pair.folderID, levels: 0)
            return browse?.contains(where: { $0.name == "Albums" }) == true
        }
        let receiverFolder = pair.receiverFolder
        func present(_ path: String) -> Bool { FileManager.default.fileExists(atPath: receiverFolder.appendingPathComponent(path).path) }

        // Nothing chosen: nothing arrives, but the whole tree is browsable.
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse(sourceFiles.contains { present($0.0) })
        let rootListing = try await pair.receiver.client.browse(folderID: pair.folderID, levels: 0)
        XCTAssertEqual(Set(rootListing.map(\.name)), ["same.txt", "nested", "Albums", "Albums 2"])

        let chosen = SelectiveIgnorePatterns.adding(["nested/same.txt", "nested/notes [draft]*.txt", "Albums"], to: [])
        _ = try await pair.receiver.client.setIgnores(folderID: pair.folderID, patterns: SelectiveIgnorePatterns.patterns(selectedPaths: chosen))
        try await waitUntil("chosen items arrived") {
            present("nested/same.txt") && present("nested/notes [draft]*.txt")
                && present("Albums/2024/track.bin") && present("Albums/cover.bin")
        }
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse(present("same.txt"), "An anchored choice does not match a same-named file elsewhere")
        XCTAssertFalse(present("nested/notes x.txt"), "Glob characters in a chosen name are literal")
        XCTAssertFalse(present("Albums 2/other.bin"), "A chosen directory does not match a name that only shares its prefix")
        // The priority call is accepted for a chosen file (it throws otherwise).
        _ = try await pair.receiver.client.prioritize(folderID: pair.folderID, relativePath: "Albums/cover.bin")

        // Download Everything: no patterns, everything arrives.
        _ = try await pair.receiver.client.setIgnores(folderID: pair.folderID, patterns: [])
        try await waitUntil("every file arrived after Download Everything") {
            sourceFiles.allSatisfy { present($0.0) }
        }
        XCTAssertEqual(try hashFiles(sourceFiles, under: receiverFolder), sourceHashes)
        XCTAssertEqual(try hashFiles(sourceFiles, under: pair.sourceFolder), sourceHashes, "The source is never changed")
        for (path, _) in sourceFiles {
            let info = try await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: path)
            XCTAssertNotEqual(info.global?.deleted, true, "\(path) was never announced as deleted")
        }
    }

    /// DEC-0032: Remove Download in both joined-folder modes, using the same
    /// check, ignore, confirm and remove steps as the app. The source must never
    /// lose a file or see it deleted, and choosing it again must bring it back.
    func testOnlineOnlyRemovalNeverDeletesOnPeersAndReselects() async throws {
        try await requireOptIn()
        for receiverType in ["receiveonly", "sendreceive"] {
            try await assertOnlineOnlyRemoval(receiverType: receiverType)
        }
    }

    private func assertOnlineOnlyRemoval(receiverType: String) async throws {
        let scratch = try privateScratchDirectory()
        let sourceFiles: [(String, Data)] = [
            ("Albums/a.bin", deterministicData(count: 48 * 1_024, seed: 21)),
            ("Albums/b.bin", deterministicData(count: 16 * 1_024, seed: 22)),
            ("keep.txt", Data("stays chosen".utf8))
        ]
        let pair = try await makePair(
            scratch: scratch, folderID: "online-only-\(receiverType)", sourceFiles: sourceFiles,
            sourceFolderType: "sendreceive", receiverFolderType: receiverType
        )
        let sourceHashes = try hashFiles(sourceFiles, under: pair.sourceFolder)
        try await pair.waitForConnection()
        try await pair.source.client.scan(folderID: pair.folderID)
        let receiverFolder = pair.receiverFolder
        let receiverID = try await pair.receiver.client.systemStatus().myID
        let sourceID = try await pair.source.client.systemStatus().myID
        let client = pair.receiver.client
        func present(_ path: String) -> Bool { FileManager.default.fileExists(atPath: receiverFolder.appendingPathComponent(path).path) }
        func sourceGlobal(_ path: String) async throws -> SyncthingFileRecordDTO? {
            try await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: path).global
        }
        func waitUntilSafeToRemove(_ paths: [String]) async throws {
            try await waitUntil("\(receiverType): receiver copies match the source") {
                guard let files = try? SelectiveEviction.localFiles(under: paths, root: receiverFolder),
                      files.count == paths.count else { return false }
                return (try? await SelectiveEviction.verify(files, folderID: pair.folderID, localDeviceID: receiverID, trustedHolders: [sourceID], daemon: client)) != nil
            }
        }

        var selection = (selected: ["Albums", "keep.txt"], onlineOnly: [String]())
        _ = try await client.setIgnores(folderID: pair.folderID, patterns: SelectiveIgnorePatterns.patterns(selectedPaths: selection.selected))
        try await waitUntilSafeToRemove(sourceFiles.map(\.0))
        let versionBefore = try await sourceGlobal("Albums/a.bin")?.version

        // Remove one file's download.
        selection = SelectiveIgnorePatterns.makingOnlineOnly(["Albums/a.bin"], selected: selection.selected, onlineOnly: selection.onlineOnly)
        let files = try SelectiveEviction.localFiles(under: ["Albums/a.bin"], root: receiverFolder)
        try await SelectiveEviction.verify(files, folderID: pair.folderID, localDeviceID: receiverID, trustedHolders: [sourceID], daemon: client)
        _ = try await client.setIgnores(folderID: pair.folderID, patterns: SelectiveIgnorePatterns.patterns(
            selectedPaths: selection.selected, onlineOnlyPaths: selection.onlineOnly))
        try await SelectiveEviction.waitUntilRecordedAsIgnored(files, folderID: pair.folderID, scanPaths: ["Albums/a.bin"], daemon: client)
        XCTAssertEqual(SelectiveEviction.removeUnchanged(files), [])
        try await client.scan(folderID: pair.folderID)
        try await pair.source.client.scan(folderID: pair.folderID)
        try await Task.sleep(for: .seconds(2))

        XCTAssertFalse(present("Albums/a.bin"), "\(receiverType): the local copy is gone")
        XCTAssertTrue(present("Albums/b.bin") && present("keep.txt"), "\(receiverType): nothing else is touched")
        let receiverRecord = try await client.fileInfo(folderID: pair.folderID, relativePath: "Albums/a.bin").local
        XCTAssertEqual(receiverRecord?.ignored, true)
        XCTAssertNotEqual(receiverRecord?.deleted, true, "\(receiverType): recorded as not here, never as deleted")
        let afterRemoval = try await sourceGlobal("Albums/a.bin")
        XCTAssertNotEqual(afterRemoval?.deleted, true)
        XCTAssertEqual(afterRemoval?.version, versionBefore, "\(receiverType): the source's version is unchanged")
        // Why only the source is trusted: the pinned engine still lists a device
        // that keeps a file online only as holding it.
        let holders = try await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "Albums/a.bin").availability ?? []
        XCTAssertTrue(holders.contains { $0.id == receiverID },
                      "\(receiverType): if this changes, the engine's holder list may have become trustworthy; review DEC-0032")
        XCTAssertEqual(try hashFiles(sourceFiles, under: pair.sourceFolder), sourceHashes, "\(receiverType): the source keeps every file")

        // Choose it again: it comes back, and nothing is deleted anywhere.
        selection = SelectiveIgnorePatterns.choosing(["Albums/a.bin"], selected: selection.selected, onlineOnly: selection.onlineOnly)
        XCTAssertEqual(selection.onlineOnly, [])
        _ = try await client.setIgnores(folderID: pair.folderID, patterns: SelectiveIgnorePatterns.patterns(
            selectedPaths: selection.selected, onlineOnlyPaths: selection.onlineOnly))
        try await waitUntil("\(receiverType): the chosen file came back") { present("Albums/a.bin") }
        try await waitUntilSafeToRemove(["Albums/a.bin"])
        XCTAssertEqual(try hashFile(receiverFolder.appendingPathComponent("Albums/a.bin")), sourceHashes["Albums/a.bin"])
        let afterReselect = try await sourceGlobal("Albums/a.bin")
        XCTAssertNotEqual(afterReselect?.deleted, true)
        XCTAssertEqual(afterReselect?.version, versionBefore, "\(receiverType): choosing again never wins over the source")

        // Remove a whole directory.
        selection = SelectiveIgnorePatterns.makingOnlineOnly(["Albums"], selected: selection.selected, onlineOnly: selection.onlineOnly)
        XCTAssertEqual(selection.selected, ["keep.txt"])
        let directoryFiles = try SelectiveEviction.localFiles(under: ["Albums"], root: receiverFolder)
        XCTAssertEqual(directoryFiles.count, 2)
        try await SelectiveEviction.verify(directoryFiles, folderID: pair.folderID, localDeviceID: receiverID, trustedHolders: [sourceID], daemon: client)
        _ = try await client.setIgnores(folderID: pair.folderID, patterns: SelectiveIgnorePatterns.patterns(
            selectedPaths: selection.selected, onlineOnlyPaths: selection.onlineOnly))
        try await SelectiveEviction.waitUntilRecordedAsIgnored(directoryFiles, folderID: pair.folderID, scanPaths: ["Albums"], daemon: client)
        XCTAssertEqual(SelectiveEviction.removeUnchanged(directoryFiles), [])
        SelectiveEviction.removeEmptyDirectories(under: ["Albums"], root: receiverFolder)
        try await client.scan(folderID: pair.folderID)
        try await pair.source.client.scan(folderID: pair.folderID)
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse(present("Albums"), "\(receiverType): the emptied directory is removed here")
        XCTAssertTrue(present("keep.txt"))
        XCTAssertEqual(try hashFiles(sourceFiles, under: pair.sourceFolder), sourceHashes, "\(receiverType): the source keeps every file")
        for (path, _) in sourceFiles {
            let global = try await sourceGlobal(path)
            XCTAssertNotEqual(global?.deleted, true, "\(receiverType): \(path) was never deleted")
        }
        let directoryGlobal = try await sourceGlobal("Albums")
        XCTAssertNotEqual(directoryGlobal?.deleted, true, "\(receiverType): the directory was never deleted")
    }

    func testIgnoredEvictionModesPreserveRemoteHashAndReselectWhereReceiveAllowed() async throws {
        try await requireOptIn()
        let scratch = try privateScratchDirectory()

        let cases: [(String, String)] = [
            ("mode-sendonly", "sendonly"),
            ("mode-receiveonly", "receiveonly"),
            ("mode-sendreceive", "sendreceive")
        ]
        let sourceRoot = scratch.appendingPathComponent("source-folders", isDirectory: true)
        let receiverRoot = scratch.appendingPathComponent("receiver-folders", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: receiverRoot, withIntermediateDirectories: true)

        var caseFiles: [(String, String, URL, URL, Data, Data)] = []
        for (folderID, folderMode) in cases {
            let sourceFolder = sourceRoot.appendingPathComponent(folderID, isDirectory: true)
            let receiverFolder = receiverRoot.appendingPathComponent(folderID, isDirectory: true)
            let payload = Data("remote-source-\(folderID)".utf8)
            let updatedPayload = Data("remote-source-updated-version-\(folderID)".utf8)
            try FileManager.default.createDirectory(at: sourceFolder.appendingPathComponent("nested", isDirectory: true), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: receiverFolder, withIntermediateDirectories: true)
            try payload.write(to: sourceFolder.appendingPathComponent("nested/selected.txt"))
            try Data("*\n".utf8).write(to: receiverFolder.appendingPathComponent(".stignore"))
            caseFiles.append((folderID, folderMode, sourceFolder, receiverFolder, payload, updatedPayload))
        }

        let sourcePeer = try await makePeer(root: scratch.appendingPathComponent("source-peer", isDirectory: true))
        let receiverPeer = try await makePeer(root: scratch.appendingPathComponent("receiver-peer", isDirectory: true))
        try sourcePeer.launch()
        try receiverPeer.launch()
        try await sourcePeer.waitForHealth()
        try await receiverPeer.waitForHealth()
        try await assertIsolated(sourcePeer)
        try await assertIsolated(receiverPeer)

        let sourceID = try await sourcePeer.client.systemStatus().myID
        let receiverID = try await receiverPeer.client.systemStatus().myID
        try await sourcePeer.client.putDevice(SyncthingDeviceConfigurationDTO(
            deviceID: receiverID,
            name: "Selective receiver",
            addresses: ["tcp://127.0.0.1:\(receiverPeer.syncPort)"]
        ))
        try await receiverPeer.client.putDevice(SyncthingDeviceConfigurationDTO(
            deviceID: sourceID,
            name: "Selective source",
            addresses: ["tcp://127.0.0.1:\(sourcePeer.syncPort)"]
        ))

        for (folderID, _, sourceFolder, receiverFolder, _, _) in caseFiles {
            try await receiverPeer.client.putFolder(SyncthingFolderConfigurationDTO(
                id: folderID,
                label: folderID,
                path: receiverFolder.path,
                type: "receiveonly",
                devices: []
            ))
            _ = try await receiverPeer.client.setIgnores(folderID: folderID, patterns: ["*"])
            try await sourcePeer.client.putFolder(SyncthingFolderConfigurationDTO(
                id: folderID,
                label: folderID,
                path: sourceFolder.path,
                type: "sendreceive",
                devices: [SyncthingFolderDeviceDTO(deviceID: receiverID)]
            ))
            try await receiverPeer.client.putFolder(SyncthingFolderConfigurationDTO(
                id: folderID,
                label: folderID,
                path: receiverFolder.path,
                type: "receiveonly",
                devices: [SyncthingFolderDeviceDTO(deviceID: sourceID)]
            ))
        }

        try await waitUntil("all mode folders connected") {
            let remote = try? await sourcePeer.client.connections()
            let local = try? await receiverPeer.client.connections()
            return remote?.connections[receiverID]?.connected == true && local?.connections[sourceID]?.connected == true
        }
        for (folderID, folderMode, sourceFolder, receiverFolder, payload, updatedPayload) in caseFiles {
            try await sourcePeer.client.scan(folderID: folderID)
            try await waitUntil("global source file became visible") {
                guard let info = try? await receiverPeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt") else { return false }
                return info.global?.size == Int64(payload.count)
            }
            _ = try await receiverPeer.client.setIgnores(
                folderID: folderID,
                patterns: ["!nested/selected.txt", "nested/", "*"]
            )
            try await waitUntil("mode test file arrived before changing folder direction") {
                guard let data = try? Data(contentsOf: receiverFolder.appendingPathComponent("nested/selected.txt")) else { return false }
                return data == payload
            }
            try await waitUntil("receiver indexed the acquired file before changing folder direction") {
                guard let info = try? await receiverPeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt") else { return false }
                return info.local?.name == "nested/selected.txt"
                    && info.local?.size == Int64(payload.count)
                    && info.local?.version != nil
            }
            let initialReceiverInfo = try await receiverPeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt")
            let initialLocal = initialReceiverInfo.local
            let initialLocalSummary = "nameMatches=\(initialLocal?.name == "nested/selected.txt"); sizeMatches=\(initialLocal?.size == Int64(payload.count)); deleted=\(initialLocal?.deleted == true); ignored=\(initialLocal?.ignored == true); invalid=\(initialLocal?.invalid == true); versionCount=\(initialLocal?.version?.count ?? -1)"
            print("Selective \(folderID) initial acquired fileInfo observation: bytesPresent=true; localRecord{\(initialLocalSummary)}")

            guard let currentFolder = try await receiverPeer.client.folders().first(where: { $0.id == folderID }) else {
                XCTFail("Test folder configuration disappeared")
                continue
            }
            var targetFolder = currentFolder
            targetFolder.type = folderMode
            try await receiverPeer.client.putFolder(targetFolder)

            let pauseEventCursor = try await latestEventID(from: receiverPeer)
            try await receiverPeer.client.setFolderPaused(id: folderID, paused: true)
            try await waitForFolderPausedEvent(from: receiverPeer, folderID: folderID, after: pauseEventCursor)
            try await waitForPausedQuiescence(from: receiverPeer, folderID: folderID)
            let configuredPause = try await receiverPeer.client.folders().first(where: { $0.id == folderID })
            XCTAssertEqual(configuredPause?.paused, true, "The persisted folder config records the pause before eviction")
            _ = try await receiverPeer.client.setIgnores(folderID: folderID, patterns: ["*"])
            let reloadedIgnoreState = try await receiverPeer.client.loadIgnores(folderID: folderID)
            XCTAssertEqual(reloadedIgnoreState.ignore, ["*"])
            try await receiverPeer.restart()
            try await waitForPausedStartup(from: receiverPeer, folderID: folderID)
            let restartedFolderState = try await receiverPeer.client.folderStatus(id: folderID)
            XCTAssertTrue(restartedFolderState.state == nil || restartedFolderState.state == "", "No runner state is published for a persisted paused folder")
            let ignoresAfterRestart = try await receiverPeer.client.loadIgnores(folderID: folderID)
            XCTAssertEqual(ignoresAfterRestart.ignore, ["*"])

            try updatedPayload.write(to: sourceFolder.appendingPathComponent("nested/selected.txt"))
            try await sourcePeer.client.scan(folderID: folderID)
            try await waitUntil("source indexed the concurrent remote edit") {
                guard let info = try? await sourcePeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt") else { return false }
                return info.global?.size == Int64(updatedPayload.count)
                    && !(info.global?.version?.isEmpty ?? true)
                    && info.global?.deleted != true
            }
            let updatedSourceInfo = try await sourcePeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt")
            let updatedSourceGlobal = try XCTUnwrap(updatedSourceInfo.global)
            let updatedSourceVersion = try XCTUnwrap(updatedSourceGlobal.version)
            XCTAssertFalse(updatedSourceVersion.isEmpty)
            let evictionRemoteIndexCursor = try await latestRemoteIndexEventID(from: sourcePeer)
            let selectedURL = try XCTUnwrap(SyncthingRelativePathSafety.existingRegularFileURL(
                "nested/selected.txt",
                under: receiverFolder
            ))
            try FileManager.default.removeItem(at: selectedURL)
            try await receiverPeer.client.setFolderPaused(id: folderID, paused: false)
            try await receiverPeer.client.scan(folderID: folderID)
            if folderMode == "sendonly" {
                try await sourcePeer.client.scan(folderID: folderID)
                try await waitUntil("send-only local eviction left the source latest file intact") {
                    guard let sourceInfo = try? await sourcePeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt"),
                          let sourceBytes = try? Data(contentsOf: sourceFolder.appendingPathComponent("nested/selected.txt")) else { return false }
                    return sourceInfo.global?.version == updatedSourceVersion
                        && sourceInfo.global?.size == Int64(updatedPayload.count)
                        && sourceInfo.global?.deleted != true
                        && sourceInfo.local?.name == "nested/selected.txt"
                        && sourceBytes == updatedPayload
                        && !FileManager.default.fileExists(atPath: selectedURL.path)
                }
            } else {
                try await waitUntil("latest remote version survived excluded local eviction") {
                guard let info = try? await receiverPeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt") else { return false }
                return info.global?.version == updatedSourceVersion
                    && info.global?.size == Int64(updatedPayload.count)
                    && info.global?.deleted != true
                    && !FileManager.default.fileExists(atPath: selectedURL.path)
                }
            }
            try await receiverPeer.restart()
            try await receiverPeer.client.scan(folderID: folderID)
            try await sourcePeer.client.scan(folderID: folderID)
            if folderMode == "sendonly" {
                try await waitUntil("send-only paused restart preserved source and missing local state") {
                    guard let receiverInfo = try? await receiverPeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt"),
                          let sourceInfo = try? await sourcePeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt"),
                          let sourceBytes = try? Data(contentsOf: sourceFolder.appendingPathComponent("nested/selected.txt")) else { return false }
                    return receiverInfo.global?.deleted != true
                        && sourceInfo.global?.version == updatedSourceVersion
                        && sourceInfo.global?.size == Int64(updatedPayload.count)
                        && sourceInfo.global?.deleted != true
                        && sourceInfo.local?.name == "nested/selected.txt"
                        && sourceBytes == updatedPayload
                        && !FileManager.default.fileExists(atPath: selectedURL.path)
                }
            } else {
                var reconciliationObservation = "unavailable"
                do {
                    try await waitUntil("\(folderMode) source and receiver reconciled after restart without a remote deletion") {
                        guard let receiverInfo = try? await receiverPeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt"),
                              let sourceInfo = try? await sourcePeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt") else { return false }
                        let sourceBytes = try? Data(contentsOf: sourceFolder.appendingPathComponent("nested/selected.txt"))
                        let receiverGlobalMatches = receiverInfo.global?.version == updatedSourceVersion
                            && receiverInfo.global?.size == Int64(updatedPayload.count)
                            && receiverInfo.global?.deleted != true
                        let sourceGlobalMatches = sourceInfo.global?.version == updatedSourceVersion
                            && sourceInfo.global?.size == Int64(updatedPayload.count)
                            && sourceInfo.global?.deleted != true
                        let receiverBytesRemainAbsent = !FileManager.default.fileExists(atPath: selectedURL.path)
                        reconciliationObservation = "receiverGlobalMatches=\(receiverGlobalMatches); receiverBytesAbsent=\(receiverBytesRemainAbsent); sourceGlobalMatches=\(sourceGlobalMatches); sourceBytesMatch=\(sourceBytes == updatedPayload)"
                        return receiverGlobalMatches
                            && receiverBytesRemainAbsent
                            && sourceGlobalMatches
                            && sourceBytes == updatedPayload
                    }
                } catch {
                    XCTFail("\(folderMode) restart reconciliation observation: \(reconciliationObservation)")
                    throw error
                }
            }
            let latestGlobalAfterRestart = try await receiverPeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt")
            if folderMode != "sendonly" {
                let local = latestGlobalAfterRestart.local
                let localState = "nameMatches=\(local?.name == "nested/selected.txt"); sizeZero=\(local?.size == 0); deleted=\(local?.deleted == true); ignored=\(local?.ignored == true); invalid=\(local?.invalid == true); versionCount=\(local?.version?.count ?? -1)"
                let receivedUpdates = try await remoteIndexUpdateItemCount(
                    from: sourcePeer,
                    folderID: folderID,
                    deviceID: receiverID,
                    after: evictionRemoteIndexCursor
                )
                print("Selective \(folderMode) ignored-eviction after restart: localRecord{\(localState)}; sourceReceivedIndexItems=\(receivedUpdates)")
            }
            if folderMode != "sendonly" {
                XCTAssertEqual(latestGlobalAfterRestart.global?.size, Int64(updatedPayload.count))
                XCTAssertEqual(latestGlobalAfterRestart.global?.version, updatedSourceVersion)
            } else {
                XCTAssertNotEqual(latestGlobalAfterRestart.global?.deleted, true)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: selectedURL.path))

            let remoteData = try Data(contentsOf: sourceFolder.appendingPathComponent("nested/selected.txt"))
            XCTAssertEqual(SHA256.hash(data: remoteData), SHA256.hash(data: updatedPayload))
            let globalAfterEviction = try await receiverPeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt")
            XCTAssertNotNil(globalAfterEviction.global)
            XCTAssertFalse(FileManager.default.fileExists(atPath: selectedURL.path))
            XCTAssertNotEqual(globalAfterEviction.global?.deleted, true)
            let evictedLocal = globalAfterEviction.local
            let evictedLocalSummary = "nameMatches=\(evictedLocal?.name == "nested/selected.txt"); sizeZero=\(evictedLocal?.size == 0); deleted=\(evictedLocal?.deleted == true); ignored=\(evictedLocal?.ignored == true); invalid=\(evictedLocal?.invalid == true); versionCount=\(evictedLocal?.version?.count ?? -1)"
            print("Selective \(folderMode) acquired-ignored-absent observation: localRecord{\(evictedLocalSummary)}; bytesAbsent=true; globalDeleted=\(globalAfterEviction.global?.deleted == true)")

            if folderMode == "sendonly" {
                let remoteIndexCursor = try await latestRemoteIndexEventID(from: sourcePeer)
                _ = try await receiverPeer.client.setIgnores(
                    folderID: folderID,
                    patterns: ["!nested/selected.txt", "nested/", "*"]
                )
                try await receiverPeer.client.scan(folderID: folderID)
                try await sourcePeer.client.scan(folderID: folderID)
                try await waitUntil("send-only and source folders completed the post-unignore scans") {
                    let sourceStatus = try? await sourcePeer.client.folderStatus(id: folderID)
                    let receiverStatus = try? await receiverPeer.client.folderStatus(id: folderID)
                    return sourceStatus?.state == "idle" && receiverStatus?.state == "idle"
                }
                let receiverAfterUnignore = try await receiverPeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt")
                let sourceAfterUnignore = try await sourcePeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt")
                let sourceBytesAfterUnignore = try Data(contentsOf: sourceFolder.appendingPathComponent("nested/selected.txt"))
                let sourceVersionUnchanged = sourceAfterUnignore.global?.version == updatedSourceVersion
                let sourceStillNotDeleted = sourceAfterUnignore.global?.deleted != true
                let sourceHashUnchanged = SHA256.hash(data: sourceBytesAfterUnignore) == SHA256.hash(data: updatedPayload)
                let receiverVersionUnchanged = receiverAfterUnignore.global?.version == updatedSourceVersion
                let receiverStillNotDeleted = receiverAfterUnignore.global?.deleted != true
                let receiverHasNoLocalBytes = !FileManager.default.fileExists(atPath: selectedURL.path)
                let unignoredLocal = receiverAfterUnignore.local
                let emittedEmptyVersionTombstone = unignoredLocal?.name == "nested/selected.txt"
                    && unignoredLocal?.deleted == true
                    && (unignoredLocal?.version?.isEmpty ?? false)
                    && unignoredLocal?.size == 0
                let receivedIndexItems = try await waitForRemoteIndexUpdate(
                    from: sourcePeer,
                    folderID: folderID,
                    deviceID: receiverID,
                    after: remoteIndexCursor
                )
                let sourceReceivedRecord = try readRemoteFileRecord(
                    from: sourcePeer,
                    folderID: folderID,
                    deviceID: receiverID,
                    relativePath: "nested/selected.txt"
                )
                let localRecordSummary = "nameMatches=\(unignoredLocal?.name == "nested/selected.txt"); sizeZero=\(unignoredLocal?.size == 0); deleted=\(unignoredLocal?.deleted == true); ignored=\(unignoredLocal?.ignored == true); invalid=\(unignoredLocal?.invalid == true); versionCount=\(unignoredLocal?.version?.count ?? -1)"
                print("Selective send-only raw-unignore negative feasibility: sourceVersionUnchanged=\(sourceVersionUnchanged); sourceNotDeleted=\(sourceStillNotDeleted); sourceBytesUnchanged=\(sourceHashUnchanged); receiverVersionUnchanged=\(receiverVersionUnchanged); receiverNotDeleted=\(receiverStillNotDeleted); receiverHasNoLocalBytes=\(receiverHasNoLocalBytes); emptyVersionTombstone=\(emittedEmptyVersionTombstone); sourceReceivedIndexItems=\(receivedIndexItems); sourceStoredReceiverRecordCount=\(sourceReceivedRecord.count); sourceStoredReceiverDeleted=\(sourceReceivedRecord.deleted); sourceStoredReceiverInvalid=\(sourceReceivedRecord.invalid); sourceStoredReceiverEmptyVersion=\(sourceReceivedRecord.emptyVersion); localRecord{\(localRecordSummary)}")
                XCTAssertTrue(sourceVersionUnchanged && sourceStillNotDeleted && sourceHashUnchanged, "The unsafe local tombstone must not have removed or changed the source's winning content")
                XCTAssertTrue(receiverStillNotDeleted, "The winning receiver global record remains the source's live file")
                XCTAssertTrue(emittedEmptyVersionTombstone, "Raw unignore of a previously acquired, absent path produces the unsafe empty-version deletion record")
                XCTAssertGreaterThan(receivedIndexItems, 0, "The source receives an index update after the unsafe local record is created")
                XCTAssertEqual(sourceReceivedRecord.count, 1, "The source index database contains the receiver's exact file record")
                XCTAssertTrue(sourceReceivedRecord.deleted && sourceReceivedRecord.emptyVersion, "The source's per-device index row confirms that raw unignore transmitted the empty-version deletion")
                XCTAssertFalse(sourceReceivedRecord.invalid, "The received tombstone does not carry the local-invalid flag")
                XCTAssertTrue(receiverHasNoLocalBytes, "Send-only reselect must not reacquire a peer item")
                let sendOnlyIgnores = try await receiverPeer.client.loadIgnores(folderID: folderID)
                XCTAssertEqual(sendOnlyIgnores.ignore, ["!nested/selected.txt", "nested/", "*"])
            } else {
                _ = try await receiverPeer.client.setIgnores(
                    folderID: folderID,
                    patterns: ["!nested/selected.txt", "nested/", "*"]
                )
                try await receiverPeer.client.scan(folderID: folderID)
                try await waitUntil("excluded item was reselected") {
                    guard let data = try? Data(contentsOf: selectedURL) else { return false }
                    return SHA256.hash(data: data) == SHA256.hash(data: updatedPayload)
                }
                try await receiverPeer.client.scan(folderID: folderID)
                try await sourcePeer.client.scan(folderID: folderID)
                try await waitUntil("latest selected content reconciled on both peers") {
                    guard let receiverInfo = try? await receiverPeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt"),
                          let sourceInfo = try? await sourcePeer.client.fileInfo(folderID: folderID, relativePath: "nested/selected.txt"),
                          let receiverBytes = try? Data(contentsOf: selectedURL),
                          let sourceBytes = try? Data(contentsOf: sourceFolder.appendingPathComponent("nested/selected.txt")) else { return false }
                    return receiverInfo.global?.version == updatedSourceVersion
                        && receiverInfo.global?.size == Int64(updatedPayload.count)
                        && receiverInfo.global?.deleted != true
                        && sourceInfo.global?.version == updatedSourceVersion
                        && sourceInfo.global?.size == Int64(updatedPayload.count)
                        && sourceInfo.global?.deleted != true
                        && receiverBytes == updatedPayload
                        && sourceBytes == updatedPayload
                }
            }
        }
    }

    func testPausedPerFolderResetTwoWayDoesNotProveSafeCausalReconciliation() async throws {
        try await requireOptIn()
        let scratch = try privateScratchDirectory()

        let selected = Data("source-selected-original".utf8)
        let retainedOriginal = Data("source-retained-original".utf8)
        let retainedUpdated = Data("source-retained-concurrent-edit".utf8)
        let unrelated = Data("unrelated-managed-folder-content".utf8)
        let appHistoryURL = scratch.appendingPathComponent("app-history.sqlite")
        let appHistoryDatabase = SQLiteAppDatabase(fileURL: appHistoryURL)
        let historyLibraryID = UUID()
        let historyItemID = UUID()
        let historyItem = MediaItem(
            id: historyItemID,
            libraryID: historyLibraryID,
            source: .localFolder,
            title: "Synthetic playback history",
            artist: nil,
            albumTitle: nil,
            fileName: "history.mp3",
            relativePath: "history.mp3",
            mediaKind: .music,
            playbackKind: .audio,
            duration: 120,
            fileSize: 1,
            fileModificationDate: nil,
            contentHash: nil,
            localURL: nil,
            remoteURL: nil,
            artworkURL: nil,
            isAvailableLocally: false,
            hostedByDeviceIDs: [],
            lastPlayedAt: nil,
            playbackPosition: 0
        )
        let historyLibrary = Library(
            id: historyLibraryID,
            name: "Synthetic playback history",
            source: .localFolder,
            rootURL: nil,
            securityScopedBookmark: nil,
            mediaItemIDs: [historyItemID],
            hostedByDeviceIDs: [],
            lastIndexedAt: nil
        )
        try await appHistoryDatabase.replaceMediaIndex(for: historyLibrary, with: [historyItem])
        var historyCheckpoint = PlaybackState.empty
        historyCheckpoint.mediaItemID = historyItemID
        historyCheckpoint.position = 37
        historyCheckpoint.duration = 120
        historyCheckpoint.rate = 1.25
        try await appHistoryDatabase.savePlaybackState(historyCheckpoint, for: historyItemID)
        let pair = try await makePair(
            scratch: scratch,
            folderID: "reset-candidate-target",
            sourceFiles: [
                ("selected.txt", selected),
                ("retained.txt", retainedOriginal)
            ],
            sourceFolderType: "sendreceive",
            receiverFolderType: "sendreceive"
        )
        try await pair.waitForConnection()

        let sourceID = try await pair.source.client.systemStatus().myID
        let receiverID = try await pair.receiver.client.systemStatus().myID
        let selectedURL = pair.receiverFolder.appendingPathComponent("selected.txt")
        let retainedURL = pair.receiverFolder.appendingPathComponent("retained.txt")
        _ = try await pair.receiver.client.setIgnores(
            folderID: pair.folderID,
            patterns: ["!selected.txt", "!retained.txt", "*"]
        )
        try await pair.source.client.scan(folderID: pair.folderID)
        try await waitUntil("target files are acquired before the reset candidate") {
            guard let selectedBytes = try? Data(contentsOf: selectedURL),
                  let retainedBytes = try? Data(contentsOf: retainedURL) else { return false }
            return selectedBytes == selected && retainedBytes == retainedOriginal
        }

        let unrelatedID = "reset-candidate-unrelated"
        let unrelatedSourceFolder = scratch.appendingPathComponent("unrelated-source-folder", isDirectory: true)
        let unrelatedReceiverFolder = scratch.appendingPathComponent("unrelated-receiver-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: unrelatedSourceFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: unrelatedReceiverFolder, withIntermediateDirectories: true)
        try unrelated.write(to: unrelatedSourceFolder.appendingPathComponent("unrelated.txt"))
        try Data("*\n".utf8).write(to: unrelatedReceiverFolder.appendingPathComponent(".stignore"))
        try await pair.source.client.putFolder(SyncthingFolderConfigurationDTO(
            id: unrelatedID,
            label: "Unrelated managed test folder",
            path: unrelatedSourceFolder.path,
            type: "sendreceive",
            devices: [SyncthingFolderDeviceDTO(deviceID: receiverID)]
        ))
        try await pair.receiver.client.putFolder(SyncthingFolderConfigurationDTO(
            id: unrelatedID,
            label: "Unrelated managed test folder",
            path: unrelatedReceiverFolder.path,
            type: "receiveonly",
            devices: [SyncthingFolderDeviceDTO(deviceID: sourceID)]
        ))
        _ = try await pair.receiver.client.setIgnores(folderID: unrelatedID, patterns: ["!unrelated.txt", "*"])
        try await pair.source.client.scan(folderID: unrelatedID)
        let unrelatedReceiverURL = unrelatedReceiverFolder.appendingPathComponent("unrelated.txt")
        try await waitUntil("unrelated managed folder is indexed and acquired") {
            guard let bytes = try? Data(contentsOf: unrelatedReceiverURL) else { return false }
            return bytes == unrelated
        }
        let unrelatedInfoBeforeReset = try await pair.receiver.client.fileInfo(folderID: unrelatedID, relativePath: "unrelated.txt")
        let unrelatedVersionBeforeReset = try XCTUnwrap(unrelatedInfoBeforeReset.global?.version)

        let receiverFoldersBeforeReset = try await pair.receiver.client.folders()
        XCTAssertEqual(receiverFoldersBeforeReset.first(where: { $0.id == pair.folderID })?.type, "sendreceive")
        let pauseCursor = try await latestEventID(from: pair.receiver)
        try await pair.receiver.client.setFolderPaused(id: pair.folderID, paused: true)
        try await waitForFolderPausedEvent(from: pair.receiver, folderID: pair.folderID, after: pauseCursor)
        try await waitForPausedQuiescence(from: pair.receiver, folderID: pair.folderID)

        let sourceRetainedURL = pair.sourceFolder.appendingPathComponent("retained.txt")
        let retainedReceiverModificationDate = try XCTUnwrap(
            try FileManager.default.attributesOfItem(atPath: retainedURL.path)[.modificationDate] as? Date
        )
        let sourceSelectedBeforeReset = try await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "selected.txt")
        let sourceSelectedVersionBeforeReset = try XCTUnwrap(sourceSelectedBeforeReset.global?.version)
        try retainedUpdated.write(to: sourceRetainedURL)
        try FileManager.default.setAttributes(
            [.modificationDate: retainedReceiverModificationDate.addingTimeInterval(-3_600)],
            ofItemAtPath: sourceRetainedURL.path
        )
        let sourceModificationDate = try XCTUnwrap(
            try FileManager.default.attributesOfItem(atPath: sourceRetainedURL.path)[.modificationDate] as? Date
        )
        XCTAssertLessThan(sourceModificationDate, retainedReceiverModificationDate, "The newer source version deliberately has an older mtime than the retained receiver copy")
        var updatedRetainedVersion: [String]?
        try await pair.source.client.scan(folderID: pair.folderID)
        try await waitUntil("source indexed the concurrent retained-file edit") {
            guard let info = try? await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "retained.txt") else { return false }
            let indexed = info.global?.size == Int64(retainedUpdated.count)
                && info.global?.deleted != true
                && (try? Data(contentsOf: sourceRetainedURL)) == retainedUpdated
            if indexed { updatedRetainedVersion = info.global?.version }
            return indexed
        }
        let expectedRetainedVersion = try XCTUnwrap(updatedRetainedVersion)
        XCTAssertEqual(try Data(contentsOf: retainedURL), retainedOriginal, "The paused receiver retains its acquired bytes until recovery")

        let resetStartedAt = Date()
        let resetStatus = try await pair.receiver.resetFolderForFeasibilityTest(folderID: pair.folderID)
        XCTAssertEqual(resetStatus, 200, "The public per-folder reset endpoint accepts the paused test folder")
        try await pair.receiver.waitForExit()
        try pair.receiver.launch()
        try await pair.receiver.waitForHealth()
        try await pair.waitForConnection()
        let receiverIDAfterReset = try await pair.receiver.client.systemStatus().myID
        XCTAssertEqual(receiverIDAfterReset, receiverID, "A per-folder reset must preserve peer identity")
        try await waitForPausedStartup(from: pair.receiver, folderID: pair.folderID)
        let resetRestartSeconds = Date().timeIntervalSince(resetStartedAt)
        let foldersAfterReset = try await pair.receiver.client.folders()
        XCTAssertEqual(foldersAfterReset.first(where: { $0.id == pair.folderID })?.paused, true)
        XCTAssertEqual(foldersAfterReset.first(where: { $0.id == unrelatedID })?.id, unrelatedID)
        XCTAssertEqual(try Data(contentsOf: unrelatedReceiverURL), unrelated)
        let unrelatedInfoAfterReset = try await pair.receiver.client.fileInfo(folderID: unrelatedID, relativePath: "unrelated.txt")
        XCTAssertEqual(unrelatedInfoAfterReset.global?.version, unrelatedVersionBeforeReset, "Resetting one folder leaves another folder's index intact")
        XCTAssertEqual(unrelatedInfoAfterReset.local?.name, "unrelated.txt")
        let reopenedAppHistoryDatabase = SQLiteAppDatabase(fileURL: appHistoryURL)
        let appHistoryAfterReset = try await reopenedAppHistoryDatabase.loadSnapshot()
        XCTAssertEqual(appHistoryAfterReset.playbackStates[historyItemID]?.position, 37, "The daemon index reset does not clear the separate app playback history")
        XCTAssertEqual(appHistoryAfterReset.playbackStates[historyItemID]?.rate, 1.25)

        let selectedURLAfterReset = try XCTUnwrap(SyncthingRelativePathSafety.existingRegularFileURL(
            "selected.txt",
            under: pair.receiverFolder
        ))
        try FileManager.default.removeItem(at: selectedURLAfterReset)
        _ = try await pair.receiver.client.setIgnores(folderID: pair.folderID, patterns: ["!retained.txt", "*"])
        let sourceRemoteIndexCursor = try await latestRemoteIndexEventID(from: pair.source)
        let receiverRemoteIndexCursor = try await latestRemoteIndexEventID(from: pair.receiver)
        try await pair.receiver.client.setFolderPaused(id: pair.folderID, paused: false)
        try await pair.receiver.client.scan(folderID: pair.folderID)
        try await pair.source.client.scan(folderID: pair.folderID)
        let reindexStartedAt = Date()
        var resetReconciliationObservation = "unavailable"
        try await pair.waitForConnection()
        let sourceReceivedItems = try await waitForRemoteIndexUpdate(
            from: pair.source,
            folderID: pair.folderID,
            deviceID: receiverID,
            after: sourceRemoteIndexCursor
        )
        let receiverReceivedItems = try await waitForRemoteIndexUpdate(
            from: pair.receiver,
            folderID: pair.folderID,
            deviceID: sourceID,
            after: receiverRemoteIndexCursor
        )
        var previousSettledSignature: String?
        var consecutiveSettledSamples = 0
        try await waitUntil("connected peers received both retained-file indexes and stayed settled across consecutive checks") {
            let sourceStatus = try? await pair.source.client.folderStatus(id: pair.folderID)
            let receiverStatus = try? await pair.receiver.client.folderStatus(id: pair.folderID)
            let sourceNeed = try? await pair.source.client.need(folderID: pair.folderID, perPage: 100)
            let receiverNeed = try? await pair.receiver.client.need(folderID: pair.folderID, perPage: 100)
            let sourceConnected = (try? await pair.source.client.connections().connections[receiverID]?.connected) == true
            let receiverConnected = (try? await pair.receiver.client.connections().connections[sourceID]?.connected) == true
            guard sourceConnected
                && receiverConnected
                && sourceStatus?.state == "idle"
                && receiverStatus?.state == "idle"
                && sourceNeed?.progress.isEmpty == true
                && sourceNeed?.queued.isEmpty == true
                && receiverNeed?.progress.isEmpty == true
                && receiverNeed?.queued.isEmpty == true,
                let sourceInfo = try? await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "retained.txt"),
                let receiverInfo = try? await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "retained.txt"),
                let sourceBytes = try? Data(contentsOf: sourceRetainedURL),
                let receiverBytes = try? Data(contentsOf: retainedURL) else {
                consecutiveSettledSamples = 0
                previousSettledSignature = nil
                resetReconciliationObservation = "sourceConnected=\(sourceConnected); receiverConnected=\(receiverConnected); sourceState=\(sourceStatus?.state ?? "unknown"); receiverState=\(receiverStatus?.state ?? "unknown"); sourceProgress=\(sourceNeed?.progress.count ?? -1); sourceQueued=\(sourceNeed?.queued.count ?? -1); receiverProgress=\(receiverNeed?.progress.count ?? -1); receiverQueued=\(receiverNeed?.queued.count ?? -1)"
                return false
            }
            let signature = [
                sourceInfo.global?.version?.joined(separator: ",") ?? "missing-source-version",
                receiverInfo.global?.version?.joined(separator: ",") ?? "missing-receiver-version",
                String(sourceBytes == retainedUpdated),
                String(sourceBytes == retainedOriginal),
                String(receiverBytes == retainedUpdated),
                String(receiverBytes == retainedOriginal)
            ].joined(separator: "|")
            if signature == previousSettledSignature {
                consecutiveSettledSamples += 1
            } else {
                previousSettledSignature = signature
                consecutiveSettledSamples = 1
            }
            resetReconciliationObservation = "sourceConnected=true; receiverConnected=true; sourceState=idle; receiverState=idle; sourceProgress=0; sourceQueued=0; receiverProgress=0; receiverQueued=0; stableSamples=\(consecutiveSettledSamples)"
            return consecutiveSettledSamples >= 3
        }
        let retainedReconcileSeconds = Date().timeIntervalSince(reindexStartedAt)
        let sourceRetainedAfterReset = try await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "retained.txt")
        let receiverRetainedAfterReset = try await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "retained.txt")
        let sourceRetainedBytesAfterReset = try Data(contentsOf: sourceRetainedURL)
        let receiverRetainedBytesAfterReset = try Data(contentsOf: retainedURL)
        let sourceStoredReceiverRecord = try readRemoteFileRecord(
            from: pair.source,
            folderID: pair.folderID,
            deviceID: receiverID,
            relativePath: "retained.txt"
        )
        let receiverStoredSourceRecord = try readRemoteFileRecord(
            from: pair.receiver,
            folderID: pair.folderID,
            deviceID: sourceID,
            relativePath: "retained.txt"
        )
        let sourceSelectedBytesAfterReset = try Data(contentsOf: pair.sourceFolder.appendingPathComponent("selected.txt"))
        let sourceSelectedAfterReset = try await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "selected.txt")
        let sourceRetainedVersionMatchesExpected = sourceRetainedAfterReset.global?.version == expectedRetainedVersion
        let receiverRetainedVersionMatchesExpected = receiverRetainedAfterReset.global?.version == expectedRetainedVersion
        let sourceMainMatchesExpected = sourceRetainedBytesAfterReset == retainedUpdated && sourceRetainedVersionMatchesExpected
        let receiverMainMatchesExpected = receiverRetainedBytesAfterReset == retainedUpdated && receiverRetainedVersionMatchesExpected
        let sourceRemoteRowMatchesReceiverLocal = sourceStoredReceiverRecord.version != nil
            && versionCountersMatch(
                databaseVersion: sourceStoredReceiverRecord.version,
                restVersion: receiverRetainedAfterReset.local?.version
            )
        let receiverRemoteRowMatchesSourceLocal = receiverStoredSourceRecord.version != nil
            && versionCountersMatch(
                databaseVersion: receiverStoredSourceRecord.version,
                restVersion: sourceRetainedAfterReset.local?.version
            )
        let sourceHasConflictCopyOfEdit = try containsConflictCopy(
            for: "retained.txt",
            matching: retainedUpdated,
            under: pair.sourceFolder
        )
        let receiverHasConflictCopyOfEdit = try containsConflictCopy(
            for: "retained.txt",
            matching: retainedUpdated,
            under: pair.receiverFolder
        )
        let candidateSafelyReconciled = sourceMainMatchesExpected
            && receiverMainMatchesExpected
            && sourceRemoteRowMatchesReceiverLocal
            && receiverRemoteRowMatchesSourceLocal
            && !sourceStoredReceiverRecord.deleted
            && !sourceStoredReceiverRecord.invalid
            && !sourceStoredReceiverRecord.emptyVersion
            && !receiverStoredSourceRecord.deleted
            && !receiverStoredSourceRecord.invalid
            && !receiverStoredSourceRecord.emptyVersion
        let sourceSelectedVersionPreserved = sourceSelectedAfterReset.global?.version == sourceSelectedVersionBeforeReset
        let selectedStillAbsent = !FileManager.default.fileExists(atPath: selectedURLAfterReset.path)
        XCTAssertGreaterThan(sourceReceivedItems, 0)
        XCTAssertGreaterThan(receiverReceivedItems, 0)
        XCTAssertEqual(sourceStoredReceiverRecord.count, 1)
        XCTAssertEqual(receiverStoredSourceRecord.count, 1)
        XCTAssertTrue(sourceRemoteRowMatchesReceiverLocal, "The source's exact SQLite peer row matches the receiver's local vector after normalization")
        XCTAssertTrue(receiverRemoteRowMatchesSourceLocal, "The receiver's exact SQLite peer row matches the source's local vector after normalization")
        XCTAssertFalse(candidateSafelyReconciled, "A whole-folder reset is rejected while exact peer rows and stable scans do not prove retained-file reconciliation")
        XCTAssertNotEqual(sourceRetainedAfterReset.global?.deleted, true)
        XCTAssertNotEqual(receiverRetainedAfterReset.global?.deleted, true)
        XCTAssertTrue(selectedStillAbsent)
        XCTAssertEqual(sourceSelectedBytesAfterReset, selected, "The separate source-originated file remains physically intact")
        XCTAssertTrue(sourceSelectedVersionPreserved, "The source-originated file's global version remains intact")
        let finalSourceSelectedInfo = try await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "selected.txt")
        XCTAssertNotEqual(finalSourceSelectedInfo.global?.deleted, true, "The source-originated file and its winning index survive candidate reset and reselection")
        let finalTargetConfig = try await pair.receiver.client.folders().first(where: { $0.id == pair.folderID })
        XCTAssertEqual(finalTargetConfig?.id, pair.folderID)
        let resetOutcome = candidateSafelyReconciled ? "fully-reconciled" : "not-fully-reconciled"
        print("Selective per-folder reset Two-Way negative feasibility: endpointAccepted=true; deviceIdentityStable=true; unrelatedFolderIndexStable=true; bothPeerIndexesReceived=true; stableIdleSamples=3; outcome=\(resetOutcome); sourceMainMatchesExpected=\(sourceMainMatchesExpected); receiverMainMatchesExpected=\(receiverMainMatchesExpected); sourceConflictContainsEdit=\(sourceHasConflictCopyOfEdit); receiverConflictContainsEdit=\(receiverHasConflictCopyOfEdit); sourceRemoteRowMatchesReceiverLocal=\(sourceRemoteRowMatchesReceiverLocal); receiverRemoteRowMatchesSourceLocal=\(receiverRemoteRowMatchesSourceLocal); sourceVersionMatchesExpected=\(sourceRetainedVersionMatchesExpected); receiverVersionMatchesExpected=\(receiverRetainedVersionMatchesExpected); sourceStoredReceiverCount=\(sourceStoredReceiverRecord.count); sourceStoredReceiverDeleted=\(sourceStoredReceiverRecord.deleted); sourceStoredReceiverInvalid=\(sourceStoredReceiverRecord.invalid); sourceStoredReceiverEmptyVersion=\(sourceStoredReceiverRecord.emptyVersion); receiverStoredSourceCount=\(receiverStoredSourceRecord.count); receiverStoredSourceDeleted=\(receiverStoredSourceRecord.deleted); receiverStoredSourceInvalid=\(receiverStoredSourceRecord.invalid); receiverStoredSourceEmptyVersion=\(receiverStoredSourceRecord.emptyVersion); selectedSourceBytesPreserved=\(sourceSelectedBytesAfterReset == selected); selectedAbsentAtReceiver=\(selectedStillAbsent); resetRestartSeconds=\(String(format: "%.3f", resetRestartSeconds)); settledSeconds=\(String(format: "%.3f", retainedReconcileSeconds)); observations{\(resetReconciliationObservation)}")
    }

    func testPausedRunnerStopsObservedScanBeforeReceiverCopyRemoval() async throws {
        try await requireOptIn()
        let scratch = try privateScratchDirectory()

        let selectedPayload = Data("scan-barrier-selected-content".utf8)
        let pair = try await makePair(
            scratch: scratch,
            folderID: "scan-pause-probe",
            sourceFiles: [("nested/selected.txt", selectedPayload)],
            sourceFolderType: "sendonly"
        )
        try await pair.waitForConnection()
        try await pair.source.client.scan(folderID: pair.folderID)
        try await waitUntil("source selected item became globally available") {
            guard let info = try? await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt") else { return false }
            return info.global?.size == Int64(selectedPayload.count)
        }
        _ = try await pair.receiver.client.setIgnores(
            folderID: pair.folderID,
            patterns: ["!nested/selected.txt", "!scan-noise/", "!scan-noise/**", "nested/", "*"]
        )
        let selectedURL = pair.receiverFolder.appendingPathComponent("nested/selected.txt")
        try await waitUntil("selected remote item was acquired before the scan probe") {
            guard let data = try? Data(contentsOf: selectedURL) else { return false }
            return data == selectedPayload
        }
        let sourceSelected = try await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt")
        let sourceVersion = try XCTUnwrap(sourceSelected.global?.version)

        let scanNoise = pair.receiverFolder.appendingPathComponent("scan-noise", isDirectory: true)
        try FileManager.default.createDirectory(at: scanNoise, withIntermediateDirectories: true)
        let noise = Data(repeating: 0x5a, count: 4_096)
        for index in 0..<12_000 {
            try noise.write(to: scanNoise.appendingPathComponent("item-\(index).bin"))
        }

        let scanRequest = Task { try await pair.receiver.client.scan(folderID: pair.folderID) }
        do {
            try await waitUntil(
                "receiver reported an active folder scan with no file pull in progress",
                interval: .milliseconds(40)
            ) {
                let status = try? await pair.receiver.client.folderStatus(id: pair.folderID)
                let need = try? await pair.receiver.client.need(folderID: pair.folderID, perPage: 100)
                return status?.state == "scanning" && need?.progress.isEmpty == true
            }
        } catch {
            scanRequest.cancel()
            _ = await scanRequest.result
            throw error
        }

        let pauseEventCursor = try await latestEventID(from: pair.receiver)
        try await pair.receiver.client.setFolderPaused(id: pair.folderID, paused: true)
        try await waitForFolderPausedEvent(from: pair.receiver, folderID: pair.folderID, after: pauseEventCursor)
        try await waitForPausedQuiescence(from: pair.receiver, folderID: pair.folderID)
        scanRequest.cancel()
        _ = await scanRequest.result

        _ = try await pair.receiver.client.setIgnores(folderID: pair.folderID, patterns: ["*"])
        let removable = try XCTUnwrap(SyncthingRelativePathSafety.existingRegularFileURL(
            "nested/selected.txt",
            under: pair.receiverFolder
        ))
        try FileManager.default.removeItem(at: removable)
        try await pair.receiver.client.setFolderPaused(id: pair.folderID, paused: false)
        try await waitUntil("paused scan probe left the selected receiver copy absent") {
            !FileManager.default.fileExists(atPath: removable.path)
        }
        try await pair.source.client.scan(folderID: pair.folderID)
        try await waitUntil("scan-case eviction preserved the latest source version and bytes") {
            guard let source = try? await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt"),
                  let receiver = try? await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt"),
                  let bytes = try? Data(contentsOf: pair.sourceFolder.appendingPathComponent("nested/selected.txt")) else { return false }
            return source.global?.version == sourceVersion
                && receiver.global?.version == sourceVersion
                && source.global?.deleted != true
                && receiver.global?.deleted != true
                && bytes == selectedPayload
                && !FileManager.default.fileExists(atPath: removable.path)
        }
    }

    func testPerFileMetadataDropPrototypePreservesSafeSelectionAcrossModes() async throws {
        try await requireOptIn()
        let prototypeMarker = TestScratch.projectRoot.appendingPathComponent(".build/run-selective-metadata-prototype")
        let prototypeExecutable = TestScratch.projectRoot.appendingPathComponent(".build/selective-metadata-prototype")
        guard FileManager.default.fileExists(atPath: prototypeMarker.path),
              FileManager.default.isExecutableFile(atPath: prototypeExecutable.path) else {
            throw XCTSkip("The disposable authenticated-source metadata prototype is not installed in this test checkout.")
        }

        for folderMode in ["sendonly", "receiveonly", "sendreceive"] {
            let baseScratch = try privateScratchDirectory()
            let scratch = baseScratch.appendingPathComponent(folderMode, isDirectory: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            do {
                let selected = Data("metadata-drop-selected-original".utf8)
                let retainedOriginal = Data("metadata-drop-retained-original".utf8)
                let retainedUpdated = Data("metadata-drop-retained-concurrent-edit".utf8)
                let sibling = Data("metadata-drop-unselected-sibling".utf8)
                let pair = try await makePair(
                    scratch: scratch,
                    folderID: "metadata-drop-\(folderMode)",
                    sourceFiles: [
                        ("nested/selected.txt", selected),
                        ("retained.txt", retainedOriginal),
                        ("nested/sibling.txt", sibling)
                    ],
                    sourceFolderType: "sendonly",
                    receiverFolderType: "receiveonly"
                )
                try await pair.waitForConnection()

                let sourceID = try await pair.source.client.systemStatus().myID
                let receiverID = try await pair.receiver.client.systemStatus().myID
                let selectedURL = pair.receiverFolder.appendingPathComponent("nested/selected.txt")
                let retainedURL = pair.receiverFolder.appendingPathComponent("retained.txt")
                let selectedPatterns = ["!nested/selected.txt", "!retained.txt", "nested/", "*"]
                _ = try await pair.receiver.client.setIgnores(folderID: pair.folderID, patterns: selectedPatterns)
                try await pair.source.client.scan(folderID: pair.folderID)
                try await waitUntil("prototype selected and retained files acquired in \(folderMode)") {
                    guard let selectedBytes = try? Data(contentsOf: selectedURL),
                          let retainedBytes = try? Data(contentsOf: retainedURL) else { return false }
                    return selectedBytes == selected && retainedBytes == retainedOriginal
                }
                XCTAssertFalse(FileManager.default.fileExists(atPath: pair.receiverFolder.appendingPathComponent("nested/sibling.txt").path))

                let receiverConfigurations = try await pair.receiver.client.folders()
                var receiverConfiguration = try XCTUnwrap(receiverConfigurations.first(where: { $0.id == pair.folderID }))
                receiverConfiguration.type = folderMode
                try await pair.receiver.client.putFolder(receiverConfiguration)
                try await waitUntil("receiver retained requested folder mode before eviction") {
                    let folders = try? await pair.receiver.client.folders()
                    return folders?.first(where: { $0.id == pair.folderID })?.type == folderMode
                }
                try await pair.waitForConnection()

                // First let a real ignore scan mark the formerly acquired local row stale;
                // measure whether the daemon leaves its cached bytes in place.
                let ignoredPatterns = ["!retained.txt", "nested/", "*"]
                let sourceIgnoredPeerCursor = try await latestRemoteIndexEventID(from: pair.source)
                _ = try await pair.receiver.client.setIgnores(folderID: pair.folderID, patterns: ignoredPatterns)
                try await pair.receiver.client.scan(folderID: pair.folderID)
                var staleIgnoreObservation = "unavailable"
                do {
                    try await waitUntil("ignore scan records selected bytes as locally ignored in \(folderMode)") {
                        let bytesPresent = FileManager.default.fileExists(atPath: selectedURL.path)
                        let status = try? await pair.receiver.client.folderStatus(id: pair.folderID)
                        let local = try? self.readLocalFileRecord(
                            from: pair.receiver,
                            folderID: pair.folderID,
                            relativePath: "nested/selected.txt"
                        )
                        staleIgnoreObservation = "state=\(status?.state ?? "unknown"); bytesPresent=\(bytesPresent); localCount=\(local?.count ?? -1); ignored=\(local?.ignored ?? false); invalid=\(local?.invalid ?? false); versionPresent=\(local?.version != nil)"
                        return status?.state == "idle"
                            && local?.count == 1
                            && local?.ignored == true
                            && local?.invalid == true
                            && local?.version != nil
                    }
                } catch {
                    XCTFail("Stale ignore-row observation: \(staleIgnoreObservation)")
                    throw error
                }
                let ignoredLocalBeforePause = try readLocalFileRecord(
                    from: pair.receiver,
                    folderID: pair.folderID,
                    relativePath: "nested/selected.txt"
                )
                XCTAssertTrue(ignoredLocalBeforePause.ignored)
                XCTAssertTrue(ignoredLocalBeforePause.invalid)
                let selectedBytesPresentAfterIgnore = FileManager.default.fileExists(atPath: selectedURL.path)
                if selectedBytesPresentAfterIgnore {
                    XCTAssertEqual(try Data(contentsOf: selectedURL), selected)
                }
                try await waitUntil("source stores the receiver's ignored peer row in \(folderMode)") {
                    guard let record = try? self.readRemoteFileRecord(
                        from: pair.source,
                        folderID: pair.folderID,
                        deviceID: receiverID,
                        relativePath: "nested/selected.txt"
                    ) else { return false }
                    return record.count == 1 && record.invalid
                }
                let sourceIgnoredPeerRow = try readRemoteFileRecord(
                    from: pair.source,
                    folderID: pair.folderID,
                    deviceID: receiverID,
                    relativePath: "nested/selected.txt"
                )
                XCTAssertTrue(sourceIgnoredPeerRow.invalid, "The source's retained receiver row reflects Syncthing's ignored/invalid wire state")
                let sourceIgnoreIndexItems = try await remoteIndexUpdateItemCount(
                    from: pair.source,
                    folderID: pair.folderID,
                    deviceID: receiverID,
                    after: sourceIgnoredPeerCursor
                )
                XCTAssertGreaterThan(sourceIgnoreIndexItems, 0)

                let pauseCursor = try await latestEventID(from: pair.receiver)
                try await pair.receiver.client.setFolderPaused(id: pair.folderID, paused: true)
                try await waitForFolderPausedEvent(from: pair.receiver, folderID: pair.folderID, after: pauseCursor)
                try await waitForPausedQuiescence(from: pair.receiver, folderID: pair.folderID)
                let ignoresWhilePaused = try await pair.receiver.client.loadIgnores(folderID: pair.folderID)
                XCTAssertEqual(ignoresWhilePaused.ignore, ignoredPatterns)

                let receiverRetainedMtime = try XCTUnwrap(
                    try FileManager.default.attributesOfItem(atPath: retainedURL.path)[.modificationDate] as? Date
                )
                let sourceRetainedURL = pair.sourceFolder.appendingPathComponent("retained.txt")
                try retainedUpdated.write(to: sourceRetainedURL)
                try FileManager.default.setAttributes(
                    [.modificationDate: receiverRetainedMtime.addingTimeInterval(-3_600)],
                    ofItemAtPath: sourceRetainedURL.path
                )
                let sourceRetainedMtime = try XCTUnwrap(
                    try FileManager.default.attributesOfItem(atPath: sourceRetainedURL.path)[.modificationDate] as? Date
                )
                XCTAssertLessThan(sourceRetainedMtime, receiverRetainedMtime)
                var expectedRetainedVersion: [String]?
                try await pair.source.client.scan(folderID: pair.folderID)
                try await waitUntil("source indexed a concurrent retained-file edit in \(folderMode)") {
                    guard let info = try? await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "retained.txt"),
                          let bytes = try? Data(contentsOf: sourceRetainedURL) else { return false }
                    let indexed = info.global?.size == Int64(retainedUpdated.count)
                        && info.global?.deleted != true
                        && bytes == retainedUpdated
                    if indexed { expectedRetainedVersion = info.global?.version }
                    return indexed
                }
                let expectedRetainedVector = try XCTUnwrap(expectedRetainedVersion)
                let selectedSourceBefore = try await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt")
                let sourceSelectedVersionBefore = try XCTUnwrap(selectedSourceBefore.global?.version)
                let receiverSelectedLocalBefore = try readLocalFileRecord(
                    from: pair.receiver,
                    folderID: pair.folderID,
                    relativePath: "nested/selected.txt"
                )
                let receiverRetainedLocalBefore = try readLocalFileRecord(
                    from: pair.receiver,
                    folderID: pair.folderID,
                    relativePath: "retained.txt"
                )
                XCTAssertEqual(receiverSelectedLocalBefore.count, 1)
                XCTAssertNil(receiverSelectedLocalBefore.remoteSequence)
                XCTAssertTrue(receiverSelectedLocalBefore.ignored)
                XCTAssertTrue(receiverSelectedLocalBefore.invalid)
                XCTAssertEqual(receiverRetainedLocalBefore.count, 1)
                XCTAssertNil(receiverRetainedLocalBefore.remoteSequence)
                try await waitUntil("source retains the selected file's valid peer row before metadata drop") {
                    let record = try? readRemoteFileRecord(
                        from: pair.source,
                        folderID: pair.folderID,
                        deviceID: receiverID,
                        relativePath: "nested/selected.txt"
                    )
                    return record?.count == 1
                        && record?.deleted == false
                        && record?.emptyVersion == false
                        && self.versionCountersMatch(databaseVersion: record?.version, restVersion: selectedSourceBefore.global?.version)
                }
                let sourceStoredReceiverSelectedBefore = try readRemoteFileRecord(
                    from: pair.source,
                    folderID: pair.folderID,
                    deviceID: receiverID,
                    relativePath: "nested/selected.txt"
                )
                let receiverStoredSourceRetainedBefore = try readRemoteFileRecord(
                    from: pair.receiver,
                    folderID: pair.folderID,
                    deviceID: sourceID,
                    relativePath: "retained.txt"
                )
                XCTAssertEqual(receiverStoredSourceRetainedBefore.count, 1)

                let journalURL = scratch.appendingPathComponent("metadata-eviction-journal.json")
                try writePrototypeJournal(path: "nested/selected.txt", stage: "intent", to: journalURL)
                if FileManager.default.fileExists(atPath: selectedURL.path) {
                    let safelyResolvedSelectedURL = try XCTUnwrap(SyncthingRelativePathSafety.existingRegularFileURL(
                        "nested/selected.txt",
                        under: pair.receiverFolder
                    ))
                    try FileManager.default.removeItem(at: safelyResolvedSelectedURL)
                }
                XCTAssertFalse(FileManager.default.fileExists(atPath: selectedURL.path))
                try await pair.receiver.restart() // Simulates restart after unlink and before metadata drop.
                try await pair.waitForConnection()
                try await waitForPausedStartup(from: pair.receiver, folderID: pair.folderID)
                XCTAssertEqual(try readPrototypeJournal(from: journalURL).stage, "intent")
                let foldersAfterUnlinkRestart = try await pair.receiver.client.folders()
                XCTAssertEqual(foldersAfterUnlinkRestart.first(where: { $0.id == pair.folderID })?.type, folderMode)
                let ignoresAfterUnlinkRestart = try await pair.receiver.client.loadIgnores(folderID: pair.folderID)
                XCTAssertEqual(ignoresAfterUnlinkRestart.ignore, ["!retained.txt", "nested/", "*"])
                XCTAssertFalse(FileManager.default.fileExists(atPath: selectedURL.path))

                try await pair.receiver.client.shutdown()
                try await pair.receiver.waitForExit()
                let helperOutput = try await pair.receiver.runSelectiveMetadataDrop(
                    scratchRoot: scratch,
                    folderID: pair.folderID,
                    sourceDeviceID: sourceID,
                    selectedPath: "nested/selected.txt",
                    retainedPath: "retained.txt"
                )
                XCTAssertEqual(
                    helperOutput,
                    "selectedLocalBefore=true; selectedLocalIgnored=true; selectedLocalAfter=false; selectedWasHighest=true; retainedLocalBefore=true; retainedLocalAfter=true; retainedVersionUnchanged=true; selectedGlobalPresent=true; selectedGlobalDeleted=false; localIndexIDUnchanged=true; sourceIndexIDUnchanged=true; localIndexidsSequenceUnchanged=true; sourceIndexidsSequenceUnchanged=true"
                )
                try writePrototypeJournal(path: "nested/selected.txt", stage: "metadataDropped", to: journalURL)
                try pair.receiver.launch()
                try await pair.receiver.waitForHealth()
                try await pair.waitForConnection()
                try await waitForPausedStartup(from: pair.receiver, folderID: pair.folderID)
                XCTAssertEqual(try readPrototypeJournal(from: journalURL).stage, "metadataDropped")
                let receiverIDAfterMetadataDrop = try await pair.receiver.client.systemStatus().myID
                XCTAssertEqual(receiverIDAfterMetadataDrop, receiverID)
                let receiverLocalSelectedAfterDrop = try readLocalFileRecord(
                    from: pair.receiver,
                    folderID: pair.folderID,
                    relativePath: "nested/selected.txt"
                )
                let receiverLocalRetainedAfterDrop = try readLocalFileRecord(
                    from: pair.receiver,
                    folderID: pair.folderID,
                    relativePath: "retained.txt"
                )
                XCTAssertEqual(receiverLocalSelectedAfterDrop.count, 0)
                XCTAssertEqual(receiverLocalRetainedAfterDrop.count, 1)
                XCTAssertEqual(receiverLocalRetainedAfterDrop.sequence, receiverRetainedLocalBefore.sequence)
                XCTAssertEqual(receiverLocalRetainedAfterDrop.version, receiverRetainedLocalBefore.version)
                let receiverStoredSourceRetainedAfterDrop = try readRemoteFileRecord(
                    from: pair.receiver,
                    folderID: pair.folderID,
                    deviceID: sourceID,
                    relativePath: "retained.txt"
                )
                XCTAssertEqual(receiverStoredSourceRetainedAfterDrop.count, 1)
                XCTAssertEqual(receiverStoredSourceRetainedAfterDrop.sequence, receiverStoredSourceRetainedBefore.sequence)
                XCTAssertEqual(receiverStoredSourceRetainedAfterDrop.version, receiverStoredSourceRetainedBefore.version)
                let sourceStoredReceiverSelectedAfterDrop = try readRemoteFileRecord(
                    from: pair.source,
                    folderID: pair.folderID,
                    deviceID: receiverID,
                    relativePath: "nested/selected.txt"
                )
                XCTAssertEqual(sourceStoredReceiverSelectedAfterDrop.count, 1)
                XCTAssertEqual(sourceStoredReceiverSelectedAfterDrop.sequence, sourceStoredReceiverSelectedBefore.sequence)
                XCTAssertEqual(sourceStoredReceiverSelectedAfterDrop.remoteSequence, sourceStoredReceiverSelectedBefore.remoteSequence)
                XCTAssertFalse(sourceStoredReceiverSelectedAfterDrop.deleted)
                XCTAssertFalse(sourceStoredReceiverSelectedAfterDrop.emptyVersion)
                XCTAssertEqual(sourceStoredReceiverSelectedAfterDrop.version, sourceStoredReceiverSelectedBefore.version)

                let sourceIndexCursor = try await latestRemoteIndexEventID(from: pair.source)
                _ = try await pair.receiver.client.setIgnores(folderID: pair.folderID, patterns: selectedPatterns)
                let ignoreAfterSelection = try await pair.receiver.client.loadIgnores(folderID: pair.folderID)
                XCTAssertEqual(ignoreAfterSelection.ignore, selectedPatterns)
                try await pair.receiver.client.setFolderPaused(id: pair.folderID, paused: false)
                try await pair.receiver.client.scan(folderID: pair.folderID)
                try await pair.source.client.scan(folderID: pair.folderID)

                if folderMode == "sendonly" {
                    try await waitUntil("send-only metadata-drop selection stays absent without a delete") {
                        guard !FileManager.default.fileExists(atPath: selectedURL.path),
                              let receiver = try? await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt"),
                              let source = try? await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt"),
                              let receiverStatus = try? await pair.receiver.client.folderStatus(id: pair.folderID),
                              let sourceStatus = try? await pair.source.client.folderStatus(id: pair.folderID) else { return false }
                        return receiver.global?.deleted != true
                            && receiver.global?.version == sourceSelectedVersionBefore
                            && source.global?.deleted != true
                            && source.global?.version == sourceSelectedVersionBefore
                            && receiverStatus.state == "idle"
                            && sourceStatus.state == "idle"
                    }
                } else {
                    try await waitUntil("selected file reselected without affecting sibling in \(folderMode)") {
                        guard let selectedBytes = try? Data(contentsOf: selectedURL),
                              selectedBytes == selected,
                              !FileManager.default.fileExists(atPath: pair.receiverFolder.appendingPathComponent("nested/sibling.txt").path),
                              let receiverSelected = try? await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt"),
                              let sourceSelected = try? await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt") else { return false }
                        return receiverSelected.local?.size == Int64(selected.count)
                            && receiverSelected.global?.version == sourceSelectedVersionBefore
                            && receiverSelected.global?.deleted != true
                            && sourceSelected.global?.version == sourceSelectedVersionBefore
                            && sourceSelected.global?.deleted != true
                    }
                    if folderMode == "receiveonly" || folderMode == "sendreceive" {
                        try await waitUntil("retained backdated edit is received in \(folderMode)") {
                            guard let bytes = try? Data(contentsOf: retainedURL),
                                  let info = try? await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "retained.txt") else { return false }
                            return bytes == retainedUpdated && info.global?.version == expectedRetainedVector
                        }
                    }
                }

                let sourceIndexItems = try await remoteIndexUpdateItemCount(
                    from: pair.source,
                    folderID: pair.folderID,
                    deviceID: receiverID,
                    after: sourceIndexCursor
                )
                let finalSourceSelected = try await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt")
                let finalReceiverSelected = try await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "nested/selected.txt")
                let finalSourceRemoteRow = try readRemoteFileRecord(
                    from: pair.source,
                    folderID: pair.folderID,
                    deviceID: receiverID,
                    relativePath: "nested/selected.txt"
                )
                let finalReceiverLocalRow = try readLocalFileRecord(
                    from: pair.receiver,
                    folderID: pair.folderID,
                    relativePath: "nested/selected.txt"
                )
                XCTAssertEqual(finalSourceSelected.global?.version, sourceSelectedVersionBefore)
                XCTAssertNotEqual(finalSourceSelected.global?.deleted, true)
                XCTAssertEqual(finalSourceRemoteRow.count, 1)
                XCTAssertFalse(finalSourceRemoteRow.deleted)
                XCTAssertFalse(finalSourceRemoteRow.emptyVersion)
                if folderMode == "sendonly" {
                    XCTAssertTrue(finalSourceRemoteRow.invalid, "Send Only cannot reselect; source retains the prior invalid peer row without a tombstone")
                    XCTAssertEqual(finalReceiverLocalRow.count, 0)
                    XCTAssertFalse(FileManager.default.fileExists(atPath: selectedURL.path))
                    XCTAssertEqual(finalSourceRemoteRow.sequence, sourceStoredReceiverSelectedBefore.sequence)
                    XCTAssertEqual(finalSourceRemoteRow.remoteSequence, sourceStoredReceiverSelectedBefore.remoteSequence)
                    XCTAssertEqual(finalSourceRemoteRow.version, sourceStoredReceiverSelectedBefore.version)
                } else {
                    XCTAssertFalse(finalSourceRemoteRow.invalid)
                    XCTAssertGreaterThan(finalSourceRemoteRow.sequence ?? 0, sourceStoredReceiverSelectedBefore.sequence ?? 0)
                    XCTAssertEqual(finalReceiverLocalRow.count, 1)
                    XCTAssertGreaterThan(finalReceiverLocalRow.sequence ?? 0, receiverSelectedLocalBefore.sequence ?? 0)
                    XCTAssertTrue(versionCountersMatch(
                        databaseVersion: finalSourceRemoteRow.version,
                        restVersion: finalReceiverSelected.local?.version
                    ), "The source's received row is a valid copy of the reselected local vector")
                    XCTAssertEqual(finalSourceRemoteRow.remoteSequence, finalReceiverLocalRow.sequence)
                    XCTAssertGreaterThan(sourceIndexItems, 0, "The source observed a reselected live peer index row")
                }
                let finalReceiverRetainedLocal = try readLocalFileRecord(
                    from: pair.receiver,
                    folderID: pair.folderID,
                    relativePath: "retained.txt"
                )
                let finalReceiverRetainedRemote = try readRemoteFileRecord(
                    from: pair.receiver,
                    folderID: pair.folderID,
                    deviceID: sourceID,
                    relativePath: "retained.txt"
                )
                XCTAssertEqual(finalReceiverRetainedLocal.count, 1)
                XCTAssertEqual(finalReceiverRetainedRemote.count, 1)
                XCTAssertFalse(finalReceiverRetainedRemote.deleted)
                XCTAssertFalse(finalReceiverRetainedRemote.invalid)
                XCTAssertFalse(finalReceiverRetainedRemote.emptyVersion)
                if folderMode == "receiveonly" || folderMode == "sendreceive" {
                    XCTAssertTrue(versionCountersMatch(
                        databaseVersion: finalReceiverRetainedRemote.version,
                        restVersion: expectedRetainedVector
                    ))
                    XCTAssertEqual(finalReceiverRetainedLocal.version, finalReceiverRetainedRemote.version)
                }
                XCTAssertEqual(try Data(contentsOf: sourceRetainedURL), retainedUpdated)
                XCTAssertEqual(try readPrototypeJournal(from: journalURL).stage, "metadataDropped")
                try writePrototypeJournal(path: "nested/selected.txt", stage: "complete", to: journalURL)
                print("Selective per-file metadata-drop prototype \(folderMode): staleLocalIgnored=true; selectedBytesPresentAfterIgnore=\(selectedBytesPresentAfterIgnore); stalePeerInvalid=true; stalePeerIndexItems=\(sourceIgnoreIndexItems); selectedRowDropped=true; retainedLocalSequencePreservedAcrossMetadataDrop=true; retainedRemoteRowPreserved=true; retainedConcurrentSourceEditPreserved=true; selectedSourceLive=true; receiverSelected=\(folderMode == "sendonly" ? "absent" : "reselected"); sourceReceivedIndexItems=\(sourceIndexItems); sourceSelectedPeerRowInvalid=\(finalSourceRemoteRow.invalid); sourceSelectedPeerRowDeleted=\(finalSourceRemoteRow.deleted); sourceSelectedPeerRowEmptyVersion=\(finalSourceRemoteRow.emptyVersion); sourcePeerRowSequenceAdvanced=\(finalSourceRemoteRow.sequence.map { $0 > (sourceStoredReceiverSelectedBefore.sequence ?? 0) } ?? false); selectedLocalSequenceAdvanced=\(finalReceiverLocalRow.sequence.map { $0 > (receiverSelectedLocalBefore.sequence ?? 0) } ?? false); journalStages=intent/metadataDropped/complete")
            }
        }
    }

    // MARK: Finder tags (DEC-0045)

    /// A Mac announces a file's tag list; a peer configured as an iPhone (the
    /// engine scans and applies no attributes) copies it from the engine's
    /// record onto its own copy, and nothing it does is announced back.
    func testFinderTagsReachAPeerThatScansNoAttributes() async throws {
        try await requireOptIn()
        let scratch = try privateScratchDirectory()
        let sourceFiles: [(String, Data)] = [
            ("tagged.txt", Data("tagged".utf8)),
            ("plain.txt", Data("plain".utf8)),
            ("Album/inside.txt", Data("inside".utf8))
        ]
        let pair = try await makePair(
            scratch: scratch, folderID: "finder-tags", sourceFiles: sourceFiles,
            sourceFolderType: "sendreceive", receiverFolderType: "receiveonly"
        )
        let red = try FinderTagSyncTests.tagList(["Red\n6", "Work"])
        try setTagAttribute(red, on: pair.sourceFolder.appendingPathComponent("tagged.txt"))
        try setTagAttribute(red, on: pair.sourceFolder.appendingPathComponent("Album"))
        _ = try await pair.receiver.client.setIgnores(folderID: pair.folderID, patterns: [])
        try await pair.waitForConnection()
        try await pair.source.client.scan(folderID: pair.folderID)
        try await waitUntilInSync(pair, paths: sourceFiles.map(\.0))
        XCTAssertNil(FinderTagMirror.currentValue(at: pair.receiverFolder.appendingPathComponent("tagged.txt")),
                     "Before DEC-0045 the engine carried no tags")
        let plainBefore = try await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "plain.txt").global?.version
        let taggedBefore = try await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "tagged.txt").global?.version

        // The source becomes a Mac under DEC-0045, the receiver an iPhone.
        var macFolder = try await engineFolder(pair.source, pair.folderID)
        SyncthingCoordinator.applyFinderTagSync(to: &macFolder)
        XCTAssertEqual(macFolder.sendXattrs, true)
        XCTAssertEqual(macFolder.syncXattrs, true)
        var phoneFolder = try await engineFolder(pair.receiver, pair.folderID)
        SyncthingCoordinator.applyFinderTagSync(to: &phoneFolder)
        phoneFolder.sendXattrs = false // as FinderTagSync.options gives on iOS
        phoneFolder.syncXattrs = false
        // The phone's coordinator starts its subscription when its engine starts.
        let mirror = FinderTagMirrorQueue(client: pair.receiver.client)
        _ = await mirror.finishedItems(afterMainEvents: [])
        try await pair.receiver.client.putFolder(phoneFolder)
        try await pair.source.client.putFolder(macFolder)
        let readBack = try await engineFolder(pair.source, pair.folderID)
        XCTAssertEqual(readBack.xattrFilter, macFolder.xattrFilter, "The engine kept the filter as written")
        XCTAssertFalse(SyncthingCoordinator.folderConfigurationNeedsUpdate(current: readBack, desired: macFolder))

        try await waitUntil("the Mac announced a new version of the tagged file", attempts: 600) {
            try? await pair.source.client.scan(folderID: pair.folderID)
            let global = try? await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "tagged.txt").global
            return global?.version != taggedBefore && global?.platform?.darwin?.xattrs.first?.value == red
        }
        try await waitUntilIdle(pair.source, folderID: pair.folderID)
        let plainAfter = try await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "plain.txt")
        XCTAssertEqual(plainAfter.global?.version, plainBefore, "A file without tags keeps its version")
        XCTAssertNil(plainAfter.global?.platform?.darwin, "An unchanged file's record is not rewritten")

        for path in ["tagged.txt", "Album"] {
            try await waitUntil("the phone-like peer took the new version of \(path)", attempts: 600) {
                let local = try? await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: path).local
                return local?.platform?.darwin?.xattrs.first?.value == red
            }
        }
        try await waitUntilInSync(pair, paths: ["tagged.txt", "Album"])
        let phoneRecord = try await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "tagged.txt")
        XCTAssertEqual(phoneRecord.global?.platform?.darwin?.xattrs.map(\.name), [FinderTagSync.attributeName],
                       "Only the tag list was announced")
        XCTAssertNil(FinderTagMirror.currentValue(at: pair.receiverFolder.appendingPathComponent("tagged.txt")),
                     "The engine applied nothing on the phone-like peer")

        // What the iPhone's coordinator does with the engine's events.
        try await mirrorFinishedItems(pair, with: mirror)
        XCTAssertEqual(FinderTagMirror.currentValue(at: pair.receiverFolder.appendingPathComponent("tagged.txt")), red)
        XCTAssertEqual(FinderTagMirror.currentValue(at: pair.receiverFolder.appendingPathComponent("Album")), red)
        XCTAssertNil(FinderTagMirror.currentValue(at: pair.receiverFolder.appendingPathComponent("plain.txt")))
        let colors = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: XCTUnwrap(FinderTagMirror.currentValue(at: pair.receiverFolder.appendingPathComponent("tagged.txt"))),
            format: nil
        ) as? [String])
        XCTAssertEqual(colors, ["Red\n6", "Work"], "What the browser's tag dots read")

        // The phone's copy now differs from before only in an attribute its
        // engine does not look at: a rescan announces nothing and flags nothing.
        try await pair.receiver.client.scan(folderID: pair.folderID)
        try await waitUntilIdle(pair.receiver, folderID: pair.folderID)
        try await assertInSync(pair, paths: ["tagged.txt", "Album", "plain.txt"])
        let sourceGlobal = try await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "tagged.txt").global
        XCTAssertEqual(sourceGlobal?.platform?.darwin?.xattrs.first?.value, red)

        // A changed tag, then a removed one, follow.
        let blue = try FinderTagSyncTests.tagList(["Blue\n4"])
        try setTagAttribute(blue, on: pair.sourceFolder.appendingPathComponent("tagged.txt"))
        try await waitUntil("the phone-like peer received the changed tag", attempts: 600) {
            try? await pair.source.client.scan(folderID: pair.folderID)
            let local = try? await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "tagged.txt").local
            return local?.platform?.darwin?.xattrs.first?.value == blue
        }
        try await mirrorFinishedItems(pair, with: mirror)
        XCTAssertEqual(FinderTagMirror.currentValue(at: pair.receiverFolder.appendingPathComponent("tagged.txt")), blue)

        XCTAssertEqual(removexattr(pair.sourceFolder.appendingPathComponent("tagged.txt").path, FinderTagSync.attributeName, XATTR_NOFOLLOW), 0)
        try await waitUntil("the phone-like peer received the removed tag", attempts: 600) {
            try? await pair.source.client.scan(folderID: pair.folderID)
            let local = try? await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "tagged.txt").local
            return local?.platform?.darwin?.xattrs == []
        }
        try await mirrorFinishedItems(pair, with: mirror)
        XCTAssertNil(FinderTagMirror.currentValue(at: pair.receiverFolder.appendingPathComponent("tagged.txt")))
        XCTAssertEqual(try Data(contentsOf: pair.receiverFolder.appendingPathComponent("tagged.txt")), Data("tagged".utf8))
        try await stopAllowingSlowConnectionClose(pair)
    }

    /// Two Macs both scan and apply the tag list. Each applies the other's tags,
    /// so neither finds its copy different and announces them away.
    func testTwoMacsKeepEachOthersTagsWithoutUndoingThem() async throws {
        try await requireOptIn()
        let scratch = try privateScratchDirectory()
        let sourceFiles: [(String, Data)] = [("photo.bin", Data("photo".utf8))]
        let pair = try await makePair(
            scratch: scratch, folderID: "finder-tags-macs", sourceFiles: sourceFiles,
            sourceFolderType: "sendreceive", receiverFolderType: "sendreceive"
        )
        let green = try FinderTagSyncTests.tagList(["Green\n2"])
        try setTagAttribute(green, on: pair.sourceFolder.appendingPathComponent("photo.bin"))
        for peer in [pair.source, pair.receiver] {
            var folder = try await engineFolder(peer, pair.folderID)
            SyncthingCoordinator.applyFinderTagSync(to: &folder)
            try await peer.client.putFolder(folder)
        }
        _ = try await pair.receiver.client.setIgnores(folderID: pair.folderID, patterns: [])
        try await pair.waitForConnection()
        try await pair.source.client.scan(folderID: pair.folderID)
        try await waitUntil("the second Mac applied the tag", attempts: 600) {
            FinderTagMirror.currentValue(at: pair.receiverFolder.appendingPathComponent("photo.bin")) == green
        }
        try await waitUntilInSync(pair, paths: ["photo.bin"])
        let settled = try await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: "photo.bin").global?.version

        for _ in 0..<3 {
            try await pair.receiver.client.scan(folderID: pair.folderID)
            try await pair.source.client.scan(folderID: pair.folderID)
            try await waitUntilIdle(pair.receiver, folderID: pair.folderID)
            try await waitUntilIdle(pair.source, folderID: pair.folderID)
        }
        try await assertInSync(pair, paths: ["photo.bin"])
        let after = try await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: "photo.bin").global?.version
        XCTAssertEqual(after, settled, "Rescans on both Macs announce nothing new")
        XCTAssertEqual(FinderTagMirror.currentValue(at: pair.sourceFolder.appendingPathComponent("photo.bin")), green)

        // A tag added on the second Mac reaches the first.
        let both = try FinderTagSyncTests.tagList(["Green\n2", "Purple\n3"])
        try setTagAttribute(both, on: pair.receiverFolder.appendingPathComponent("photo.bin"))
        try await waitUntil("the first Mac applied the second Mac's tag", attempts: 600) {
            try? await pair.receiver.client.scan(folderID: pair.folderID)
            return FinderTagMirror.currentValue(at: pair.sourceFolder.appendingPathComponent("photo.bin")) == both
        }
        XCTAssertEqual(try Data(contentsOf: pair.sourceFolder.appendingPathComponent("photo.bin")), Data("photo".utf8))
        let names = try FileManager.default.contentsOfDirectory(atPath: pair.sourceFolder.path)
        XCTAssertFalse(names.contains { $0.contains(".sync-conflict-") }, "A tag change makes no conflict copy")
        try await stopAllowingSlowConnectionClose(pair)
    }

    /// The folder restarts above leave each engine with an extra connection to
    /// the other, and closing one takes the engine 10 s on shutdown, the
    /// teardown's whole limit. Stopping here with more time keeps the run clean.
    private func stopAllowingSlowConnectionClose(_ pair: SelectiveSyncthingPair) async throws {
        for peer in [pair.receiver, pair.source] {
            try? await peer.client.shutdown()
            try await peer.waitForExit(timeout: 30)
        }
    }

    private func setTagAttribute(_ value: Data, on url: URL) throws {
        let result = value.withUnsafeBytes {
            setxattr(url.path, FinderTagSync.attributeName, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        XCTAssertEqual(result, 0)
    }

    private func engineFolder(_ peer: SelectiveSyncthingPeer, _ folderID: String) async throws -> SyncthingFolderConfigurationDTO {
        let folders = try await peer.client.folders()
        return try XCTUnwrap(folders.first { $0.id == folderID })
    }

    // MARK: - Members of a share without its source (DEC-0047)

    /// Starts from three devices as an earlier version left them: both members
    /// joined, and each knows only the source.
    func testShareMembersSyncWithEachOtherWhileTheSourceIsAway() async throws {
        try await requireOptIn()
        let scratch = try privateScratchDirectory()
        let folderID = "ms-members-probe"
        var peers: [SelectiveSyncthingPeer] = []
        var ids: [String] = []
        var roots: [URL] = []
        for name in ["source", "first", "second"] {
            let peer = try await makePeer(root: scratch.appendingPathComponent("\(name)-peer", isDirectory: true))
            try peer.launch()
            try await peer.waitForHealth()
            try await assertIsolated(peer)
            peers.append(peer)
            ids.append(try await peer.client.systemStatus().myID)
            let root = scratch.appendingPathComponent("\(name)-folder", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            roots.append(root)
        }
        let addresses = Dictionary(uniqueKeysWithValues: zip(ids, peers.map { "tcp://127.0.0.1:\($0.syncPort)" }))
        for index in 0..<30 {
            try deterministicData(count: 8 * 1_024, seed: UInt64(index + 1)).write(to: roots[0].appendingPathComponent("old-\(index).bin"))
        }
        try deterministicData(count: 64 * 1_024, seed: 99).write(to: roots[0].appendingPathComponent("later.bin"))
        // The second member chose everything but one file.
        let chosen = (0..<30).map { "old-\($0).bin" }
        try Data((SelectiveIgnorePatterns.patterns(selectedPaths: chosen).joined(separator: "\n") + "\n").utf8)
            .write(to: roots[2].appendingPathComponent(".stignore"))

        // What the earlier version had saved.
        let sourceKey = Curve25519.Signing.PrivateKey()
        let shareID = UUID()
        let invite = try ShareInvite(
            shareID: shareID, permission: .readWrite, syncthingFolderID: folderID, folderName: "Members",
            sourceName: "Source", sourceInstallationID: UUID(), sourceSyncthingDeviceID: ids[0], sourcePrivateKey: sourceKey
        )
        func engine(_ index: Int) -> (ShareEnrollmentEngine<FakeAccess>, FakeAccess) {
            let isSource = index == 0
            let recordID = UUID()
            let enrollments = isSource ? [1, 2].map { member in
                ShareEnrollment(
                    id: UUID(), recipientInstallationID: UUID(), recipientName: "Member", recipientPublicKey: Data(),
                    recipientSyncthingDeviceID: ids[member], intendedPermission: .readWrite, state: .active, joinedAt: Date(),
                    revokedAt: nil, lastProofNonce: nil, lastUpdatedAt: Date()
                )
            } : []
            let share = ManagedShareRecord(
                id: shareID, folderRecordID: recordID, syncthingFolderID: folderID, folderName: "Members", sourceName: "Source",
                sourceInstallationID: invite.sourceInstallationID, sourceSyncthingDeviceID: ids[0],
                readOnlyInvite: nil, readWriteInvite: isSource ? invite : nil, acceptedInvite: isSource ? nil : invite,
                activePermission: .readWrite, acceptsNewRecipients: isSource, generation: 1,
                revokedSyncthingDeviceIDs: [], enrollments: enrollments
            )
            let access = FakeAccess(
                document: FakeDocument(shares: [share], folders: [recordID: ShareEnrollmentFolderFacts(
                    name: "Members", path: roots[index].path, syncthingType: "sendreceive",
                    sharedWithSyncthingDeviceIDs: isSource ? [ids[1], ids[2]] : [ids[0]]
                )]),
                identity: ShareSigningIdentity(
                    installationID: isSource ? invite.sourceInstallationID : UUID(), privateKey: isSource ? sourceKey : Curve25519.Signing.PrivateKey()
                )
            )
            return (ShareEnrollmentEngine(access: access, rest: LoopbackEnrollmentREST(peer: peers[index], addresses: addresses)), access)
        }
        let engines = (0..<3).map(engine)
        for (index, known) in [[1, 2], [0], [0]].enumerated() {
            for other in known {
                try await peers[index].client.putDevice(SyncthingDeviceConfigurationDTO(
                    deviceID: ids[other], name: "", addresses: [addresses[ids[other]]!]
                ))
            }
            try await peers[index].client.putFolder(SyncthingFolderConfigurationDTO(
                id: folderID, label: "Members", path: roots[index].path, type: "sendreceive",
                devices: known.map { SyncthingFolderDeviceDTO(deviceID: ids[$0]) }
            ))
        }
        func passes(_ indices: [Int]) async {
            for index in indices {
                try? await engines[index].0.reconcileRevokedSharePeers()
                try? await engines[index].0.processPendingShareEnrollments()
                try? await engines[index].0.reconcileShareMembers()
            }
        }
        func contents(_ index: Int, _ name: String) -> Data? { try? Data(contentsOf: roots[index].appendingPathComponent(name)) }
        func connected(_ index: Int, _ other: Int) async -> Bool {
            (try? await peers[index].client.connections())?.connections[ids[other]]?.connected == true
        }
        func members(_ index: Int) async throws -> Set<String> {
            Set(try await peers[index].client.folders().first { $0.id == folderID }?.devices.map(\.deviceID) ?? [])
        }

        try await waitUntil("the members have the source's files", attempts: 600) {
            contents(1, "later.bin") != nil && chosen.allSatisfy { contents(1, $0) != nil && contents(2, $0) != nil }
        }
        for index in 1...2 { try await waitUntilIdle(peers[index], folderID: folderID) }
        let areStrangers = await connected(1, 2)
        XCTAssertFalse(areStrangers, "Before the update the members do not know each other")
        func fileNumbers(_ index: Int) throws -> [Int?] {
            try chosen.map {
                try FileManager.default.attributesOfItem(atPath: roots[index].appendingPathComponent($0).path)[.systemFileNumber] as? Int
            }
        }
        let before = [try fileNumbers(1), try fileNumbers(2)]
        let versionsBefore = try await peers[1].client.fileInfo(folderID: folderID, relativePath: "old-0.bin").global?.version

        // The update: only the background passes run. Nobody joins again.
        try await waitUntil("the members meet", attempts: 120, interval: .milliseconds(500)) {
            await passes([0, 1, 2])
            let first = await connected(1, 2), second = await connected(2, 1)
            return first && second
        }
        for index in 0...2 {
            let devices = try await members(index)
            XCTAssertEqual(devices, Set(ids))
            try await waitUntilIdle(peers[index], folderID: folderID)
        }
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual([try fileNumbers(1), try fileNumbers(2)], before, "No file is downloaded again")
        let versionsAfter = try await peers[1].client.fileInfo(folderID: folderID, relativePath: "old-0.bin").global?.version
        XCTAssertEqual(versionsAfter, versionsBefore, "No file gets a new version")
        // Settled: another round changes nothing.
        let labels = try await peers[0].client.folders().map(\.label)
        await passes([0, 1, 2])
        let labelsAgain = try await peers[0].client.folders().map(\.label)
        XCTAssertEqual(labels, labelsAgain)

        // A download removed on one member stays on both other devices.
        let evicted = try SelectiveEviction.localFiles(under: ["old-0.bin"], root: roots[2])
        let evictedData = try XCTUnwrap(contents(0, "old-0.bin"))
        try await waitUntil("the copy is safe to remove") {
            (try? await SelectiveEviction.verify(
                evicted, folderID: folderID, localDeviceID: ids[2], trustedHolders: [ids[0]], daemon: peers[2].client
            )) != nil
        }
        let withoutFirst = Array(chosen.dropFirst())
        _ = try await peers[2].client.setIgnores(folderID: folderID, patterns: SelectiveIgnorePatterns.patterns(selectedPaths: withoutFirst))
        try await SelectiveEviction.waitUntilRecordedAsIgnored(
            evicted, folderID: folderID, scanPaths: ["old-0.bin"], daemon: peers[2].client
        )
        XCTAssertEqual(SelectiveEviction.removeUnchanged(evicted), [])
        try await peers[2].client.scan(folderID: folderID)
        try await Task.sleep(for: .seconds(3))
        for index in 0...1 {
            XCTAssertEqual(contents(index, "old-0.bin"), evictedData)
            let global = try await peers[index].client.fileInfo(folderID: folderID, relativePath: "old-0.bin").global
            XCTAssertNotEqual(global?.deleted, true)
        }

        // The source goes away. The members carry on, in both directions.
        try await peers[0].client.shutdown()
        try await peers[0].waitForExit()
        await passes([1, 2])
        _ = try await peers[2].client.setIgnores(
            folderID: folderID, patterns: SelectiveIgnorePatterns.patterns(selectedPaths: chosen + ["later.bin", "one.txt", "two.txt"])
        )
        try await waitUntil("online-only files download from the other member", attempts: 600) {
            contents(2, "later.bin") == contents(1, "later.bin") && contents(2, "old-0.bin") == evictedData
        }
        try Data("from the first".utf8).write(to: roots[1].appendingPathComponent("one.txt"))
        try await peers[1].client.scan(folderID: folderID)
        try await waitUntil("a new file reaches the second member", attempts: 600) { contents(2, "one.txt") == Data("from the first".utf8) }
        try Data("from the second".utf8).write(to: roots[2].appendingPathComponent("two.txt"))
        try FileManager.default.removeItem(at: roots[2].appendingPathComponent("old-1.bin"))
        try await peers[2].client.scan(folderID: folderID)
        try await waitUntil("a change and a deletion reach the first member", attempts: 600) {
            contents(1, "two.txt") == Data("from the second".utf8) && contents(1, "old-1.bin") == nil
        }

        // The source returns and catches up.
        try peers[0].launch()
        try await peers[0].waitForHealth()
        try await waitUntil("the source catches up", attempts: 900) {
            contents(0, "one.txt") != nil && contents(0, "two.txt") != nil && contents(0, "old-1.bin") == nil
        }
        XCTAssertEqual(contents(0, "later.bin"), contents(2, "later.bin"))

        // The source removes the second member; the first one drops it too.
        engines[0].1.update { document in
            document.shares[0].enrollments[1].state = .revoked
            document.shares[0].revokedSyncthingDeviceIDs = [ids[2]]
            document.removeShareMember(ids[2], fromFolderRecordID: document.shares[0].folderRecordID)
        }
        try await waitUntil("the removed member is dropped everywhere", attempts: 120, interval: .milliseconds(500)) {
            await passes([0, 1, 2])
            let devices = try await members(1)
            return devices == [ids[0], ids[1]]
        }
        let firstKnows = try await peers[1].client.devices().map(\.deviceID)
        XCTAssertFalse(firstKnows.contains(ids[2]))
        try Data("after removal".utf8).write(to: roots[1].appendingPathComponent("two.txt"))
        try await peers[1].client.scan(folderID: folderID)
        try await waitUntil("the source still gets changes", attempts: 600) { contents(0, "two.txt") == Data("after removal".utf8) }
        await passes([0, 1, 2])
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(contents(2, "two.txt"), Data("from the second".utf8), "A removed member gets nothing from the others")
    }

    // MARK: - A group in one file (DEC-0051)

    /// DEC-0060 with two real engines and coordinators: the device a folder was added
    /// on frees space, and the last full copy is never removed, whoever asks.
    func testAnOwnFolderTurnsSelectiveAndTheLastFullCopyStays() async throws {
        try await requireOptIn()
        let scratch = try privateScratchDirectory()
        let folderID = "own-selective"
        var peers: [SelectiveSyncthingPeer] = [], ids: [String] = [], roots: [URL] = []
        for name in ["own", "other"] {
            let peer = try await makePeer(root: scratch.appendingPathComponent("\(name)-peer", isDirectory: true))
            try peer.launch()
            try await peer.waitForHealth()
            try await assertIsolated(peer)
            peers.append(peer)
            ids.append(try await peer.client.systemStatus().myID)
            let root = scratch.appendingPathComponent("\(name)-folder", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            roots.append(SyncPathValidator.canonical(root))
        }
        let files: [(String, Data)] = [
            ("Albums/a.bin", deterministicData(count: 48 * 1_024, seed: 31)),
            ("Albums/b.bin", deterministicData(count: 16 * 1_024, seed: 32)),
            ("keep.txt", Data("stays".utf8))
        ]
        for (path, data) in files {
            let url = roots[0].appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        var stores: [SyncConfigurationStore] = [], coordinators: [SyncthingCoordinator] = []
        let records = [UUID(), UUID()]
        for index in 0...1 {
            try await peers[index].client.putDevice(SyncthingDeviceConfigurationDTO(
                deviceID: ids[1 - index], name: "Peer", addresses: ["tcp://127.0.0.1:\(peers[1 - index].syncPort)"]
            ))
            let state = scratch.appendingPathComponent("state-\(index)", isDirectory: true)
            let store = SyncConfigurationStore(fileURL: state.appendingPathComponent("configuration.json"))
            var configuration = SyncConfiguration()
            configuration.folders = [ManagedSyncFolderRecord(
                id: records[index], syncthingFolderID: folderID, libraryID: nil, name: "Own", localURL: roots[index],
                mode: index == 0 ? .sendOnly : .receiveOnly, sharedWithSyncthingDeviceIDs: [ids[1 - index]],
                isControlFolder: false, createdAt: Date()
            )]
            try await store.save(configuration)
            stores.append(store)
            coordinators.append(SyncthingCoordinator(
                configurationStore: store,
                identityStore: DeviceIdentityStore(localTestIdentityFileURL: state.appendingPathComponent("identity.json")),
                serviceManager: PeerServiceManager(port: peers[index].guiPort), indexer: MockMediaLibraryIndexer(),
                manifestRepository: SignedManifestRepository(
                    directoryURL: state.appendingPathComponent("manifests", isDirectory: true),
                    sequenceStateURL: state.appendingPathComponent("manifest-state.json")
                )
            ))
            await coordinators[index].refresh()
        }
        func contents(_ index: Int, _ path: String) -> Data? { try? Data(contentsOf: roots[index].appendingPathComponent(path)) }
        func saved(_ index: Int) async throws -> ManagedSyncFolderRecord {
            let configuration = try await stores[index].load()
            return try XCTUnwrap(configuration.folders.first { $0.syncthingFolderID == folderID })
        }
        func hears(_ index: Int, _ kind: FolderCopyAnnouncement) async -> Bool {
            guard let pending = try? await peers[index].client.pendingFolders() else { return false }
            return kind.senders(for: folderID, in: pending) == [ids[1 - index]]
        }
        func refreshUntil(_ what: String, _ condition: @escaping () async -> Bool) async throws {
            try await waitUntil(what, attempts: 120, interval: .milliseconds(500)) {
                for coordinator in coordinators { await coordinator.refresh() }
                return await condition()
            }
        }
        /// Skips the 30 s wait after the promise is withdrawn; the test waits for
        /// the other engine to hear it instead.
        func endWait(_ index: Int) async throws {
            let readyAt = try await saved(index).selectiveReadyAt
            XCTAssertNotNil(readyAt)
            XCTAssertNotEqual(readyAt, .max, "The wait has started")
            _ = try await stores[index].update { $0.folders[0].selectiveReadyAt = 1 }
        }
        func expect(_ error: SelectiveEvictionError, _ index: Int, removing path: String) async {
            do {
                try await coordinators[index].makeOnlineOnly(folderID: records[index], relativePaths: [path])
                XCTFail("Device \(index) removed \(path)")
            } catch let thrown { XCTAssertEqual(thrown as? SelectiveEvictionError, error) }
        }
        try await waitUntil("everything arrives", attempts: 600) { files.allSatisfy { contents(1, $0.0) == $0.1 } }

        // Turning it on removes and ignores nothing.
        try await coordinators[0].turnOnSelectiveSync(folderID: records[0])
        let own = try await saved(0)
        XCTAssertTrue(own.isSelective)
        XCTAssertEqual(own.mode, .sendReceive)
        let ignores = try await peers[0].client.loadIgnores(folderID: folderID).ignore
        XCTAssertEqual(ignores, [])
        XCTAssertTrue(files.allSatisfy { contents(0, $0.0) == $0.1 })
        await expect(.settling, 0, removing: "Albums/a.bin")
        do {
            try await coordinators[0].setFolderMode(folderID: records[0], mode: .sendOnly)
            XCTFail("Send Only never downloads")
        } catch { XCTAssertNotNil(error as? SyncConfigurationError) }

        // The other device is asked and answers; now the file can go.
        try await refreshUntil("the other device says it has everything") { await hears(0, .full) }
        try await endWait(0)
        try await coordinators[0].makeOnlineOnly(folderID: records[0], relativePaths: ["Albums/a.bin"])
        XCTAssertNil(contents(0, "Albums/a.bin"))
        XCTAssertEqual(contents(0, "Albums/b.bin"), files[1].1)
        // The list says how much is on this device, not what the engine calls in sync.
        try await refreshUntil("the size on this device leaves out the removed file") {
            guard let shown = await coordinators[0].snapshot().folders.first, let local = shown.localBytes else { return false }
            return shown.totalBytes - local == Int64(files[0].1.count)
        }
        let other = await coordinators[1].snapshot().folders.first
        XCTAssertNotNil(other)
        XCTAssertNil(other?.localBytes, "Read only for selective folders")
        try await peers[1].client.scan(folderID: folderID)
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(files.allSatisfy { contents(1, $0.0) == $0.1 }, "The other device keeps every file")

        // A file added here later still syncs.
        try Data("new".utf8).write(to: roots[0].appendingPathComponent("new.txt"))
        try await peers[0].client.scan(folderID: folderID)
        try await waitUntil("a new file syncs", attempts: 300) { contents(1, "new.txt") == Data("new".utf8) }

        // Both selective: neither may remove, or the last copy could go.
        try await coordinators[1].turnOnSelectiveSync(folderID: records[1])
        try await refreshUntil("the promise is withdrawn") {
            let stillFull = await hears(0, .full), asked = await hears(1, .partial)
            return !stillFull && asked
        }
        try await endWait(1)
        await expect(.noSource, 1, removing: "Albums/a.bin")
        await expect(.noSource, 0, removing: "Albums/b.bin")
        XCTAssertEqual(contents(1, "Albums/a.bin"), files[0].1)

        // Everything again on the first: it counts as a full copy once it is one.
        try await coordinators[0].downloadEverything(folderID: records[0])
        try await refreshUntil("the first device has everything and says so") {
            let isFull = await hears(1, .full)
            if isFull { XCTAssertEqual(contents(0, "Albums/a.bin"), files[0].1, "Promised before the file was here") }
            return isFull
        }
        let restored = try await saved(0)
        XCTAssertFalse(restored.isRestoringFullCopy)

        // Remove All Downloads on the second device.
        try await coordinators[1].makeOnlineOnly(folderID: records[1], relativePaths: [SelectiveIgnorePatterns.wholeFolder])
        XCTAssertTrue(files.allSatisfy { contents(1, $0.0) == nil })
        try await peers[0].client.scan(folderID: folderID)
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(files.allSatisfy { contents(0, $0.0) == $0.1 }, "The first device keeps every file")

        // And back.
        try await coordinators[1].downloadItems(folderID: records[1], relativePaths: ["Albums"], prioritize: false)
        try await waitUntil("chosen files come back", attempts: 600) { contents(1, "Albums/a.bin") == files[0].1 }
        XCTAssertEqual(contents(0, "Albums/a.bin"), files[0].1)
    }

    /// Two real engines and two real coordinators. The source exports a group with a
    /// password; the other Mac, which is not paired, imports it into one place.
    func testAGroupExportedOnOneMacSyncsAfterOneImportOnAnother() async throws {
        try await requireOptIn()
        let scratch = try privateScratchDirectory()
        var peers: [SelectiveSyncthingPeer] = [], ids: [String] = [], stores: [SyncConfigurationStore] = []
        var coordinators: [SyncthingCoordinator] = [], places: [URL] = []
        for name in ["source", "second"] {
            let peer = try await makePeer(root: scratch.appendingPathComponent("\(name)-peer", isDirectory: true))
            try peer.launch()
            try await peer.waitForHealth()
            try await assertIsolated(peer)
            peers.append(peer)
            ids.append(try await peer.client.systemStatus().myID)
            let state = scratch.appendingPathComponent("\(name)-state", isDirectory: true)
            let place = scratch.appendingPathComponent("\(name)-parking", isDirectory: true)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            places.append(SyncPathValidator.canonical(place))
            let store = SyncConfigurationStore(fileURL: state.appendingPathComponent("configuration.json"))
            stores.append(store)
            coordinators.append(SyncthingCoordinator(
                configurationStore: store,
                identityStore: DeviceIdentityStore(localTestIdentityFileURL: state.appendingPathComponent("identity.json")),
                serviceManager: PeerServiceManager(port: peer.guiPort), indexer: MockMediaLibraryIndexer(),
                manifestRepository: SignedManifestRepository(
                    directoryURL: state.appendingPathComponent("manifests", isDirectory: true),
                    sequenceStateURL: state.appendingPathComponent("manifest-state.json")
                )
            ))
        }
        func write(_ data: Data, _ index: Int, _ path: String, modified: Date? = nil) throws {
            let url = places[index].appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
        }
        func contents(_ index: Int, _ path: String) -> Data? { try? Data(contentsOf: places[index].appendingPathComponent(path)) }
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        let shared = deterministicData(count: 300_000, seed: 3)
        try write(Data("package".utf8), 0, "App/Package.swift")
        try write(Data("private".utf8), 0, "App/.git/HEAD")
        try write(shared, 0, "Notes/same.bin", modified: old)
        try write(shared, 1, "Notes/same.bin", modified: old)
        for index in 0..<8 { try write(deterministicData(count: 4_096, seed: UInt64(index + 1)), 0, "Folder \(index)/file.bin") }
        let names = ["App", "Notes"] + (0..<8).map { "Folder \($0)" }
        let fileNumber = try FileManager.default.attributesOfItem(atPath: places[1].appendingPathComponent("Notes/same.bin").path)[.systemFileNumber] as? Int

        // The owner's steps: a group, Export, and Import.
        let group = SyncFolderGroup(id: UUID(), name: "Parking", colorHex: "FF6FB5")
        try await coordinators[0].setFolderGroups([group])
        let addFailures = await coordinators[0].addFolders(names.map { FolderAddition(url: places[0].appendingPathComponent($0), groupID: group.id) })
        XCTAssertEqual(addFailures, [])
        let sourceSnapshot = await coordinators[0].snapshot()
        let request = try XCTUnwrap(FolderExportRequest(group: group, snapshot: sourceSnapshot))
        XCTAssertEqual(request.folders.count, names.count)
        let result = try await coordinators[0].exportFolders(request.folders.map(\.id), named: "Parking", permission: .readWrite)
        XCTAssertEqual(result.skipped, [])
        guard case let .locked(locked) = try FolderExportFile.open(result.file.encoded(password: "panda")) else { return XCTFail("Not locked") }
        let items = try locked.unlock(password: "panda").readableFolders().items
        let plans = FolderAcceptPlan.plans(for: items.map {
            PendingFolder(syncthingFolderID: $0.id, name: $0.name, offeredBySyncthingDeviceID: ids[0])
        }, in: places[1], synced: [])
        XCTAssertEqual(plans.filter(\.hasExistingFiles).map(\.folder.name), ["Notes"])
        let failures = await coordinators[1].importFolders(zip(items, plans).map { item, plan in
            FolderImportJoin(item: item, destination: plan.destination, usesExistingFiles: plan.hasExistingFiles, downloadsEverything: true)
        }) { _ in }
        XCTAssertEqual(failures, [])

        // Loopback has no discovery, so each engine is told where the other is.
        // The source meets the other Mac only through its signed proofs.
        try await peers[1].client.putDevice(SyncthingDeviceConfigurationDTO(
            deviceID: ids[0], name: "Source", addresses: ["tcp://127.0.0.1:\(peers[0].syncPort)"]
        ))
        let access = CoordinatorEnrollmentAccess(
            store: stores[0],
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: scratch.appendingPathComponent("source-state/identity.json"))
        )
        let enrollment = ShareEnrollmentEngine(access: access, rest: LoopbackEnrollmentREST(
            peer: peers[0], addresses: [ids[1]: "tcp://127.0.0.1:\(peers[1].syncPort)"]
        ))
        let started = Date()
        try await waitUntil("every folder arrives", attempts: 100, interval: .milliseconds(500)) {
            try? await enrollment.processPendingShareEnrollments()
            return contents(1, "App/Package.swift") != nil && (0..<8).allSatisfy { contents(1, "Folder \($0)/file.bin") == contents(0, "Folder \($0)/file.bin") }
        }
        print("Exported group of \(names.count) folders arrived after \(Int(Date().timeIntervalSince(started))) s")
        XCTAssertNil(contents(1, "App/.git/HEAD"), "Git data stays where it is")
        for item in items { try await waitUntilIdle(peers[1], folderID: item.id) }
        let after = try FileManager.default.attributesOfItem(atPath: places[1].appendingPathComponent("Notes/same.bin").path)[.systemFileNumber] as? Int
        XCTAssertEqual(after, fileNumber, "A matching copy is not downloaded again")
        let conflicts = try FileManager.default.subpathsOfDirectory(atPath: places[1].path).filter { $0.contains("sync-conflict") }
        XCTAssertEqual(conflicts, [])
        let second = try await stores[1].load()
        XCTAssertTrue(second.folders.filter { !$0.isControlFolder }.allSatisfy { $0.groupID == group.id && !$0.isSelective })
        XCTAssertEqual(second.folderGroups.first { $0.id == group.id }?.name, "Parking")

        // Two-Way: a change made on the second Mac comes back.
        try write(Data("from the second".utf8), 1, "Folder 3/new.txt")
        try await peers[1].client.scan(folderID: XCTUnwrap(items.first { $0.name == "Folder 3" }).id)
        try await waitUntil("a change comes back", attempts: 600) { contents(0, "Folder 3/new.txt") == Data("from the second".utf8) }
    }

    private func waitUntilIdle(_ peer: SelectiveSyncthingPeer, folderID: String) async throws {
        try await waitUntil("\(folderID) is idle", attempts: 600) {
            (try? await peer.client.folderStatus(id: folderID))?.state == "idle"
        }
    }

    private func waitUntilInSync(_ pair: SelectiveSyncthingPair, paths: [String]) async throws {
        try await waitUntil("the receiver holds the current version of \(paths)", attempts: 600) {
            for path in paths {
                guard let file = try? await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: path),
                      let global = file.global?.version, let local = file.local?.version,
                      Set(global) == Set(local) else { return false }
            }
            return true
        }
        try await waitUntilIdle(pair.receiver, folderID: pair.folderID)
    }

    /// The receiver's copy is exactly the version both devices agree on: no
    /// local change on its side, nothing new announced from it.
    private func assertInSync(_ pair: SelectiveSyncthingPair, paths: [String]) async throws {
        for path in paths {
            let receiver = try await pair.receiver.client.fileInfo(folderID: pair.folderID, relativePath: path)
            let source = try await pair.source.client.fileInfo(folderID: pair.folderID, relativePath: path)
            XCTAssertEqual(Set(receiver.local?.version ?? []), Set(receiver.global?.version ?? ["missing"]), path)
            XCTAssertEqual(Set(source.global?.version ?? []), Set(receiver.global?.version ?? ["missing"]), path)
        }
    }

    /// Runs the iPhone path: the mirror's own subscription, then the queue.
    private func mirrorFinishedItems(_ pair: SelectiveSyncthingPair, with mirror: FinderTagMirrorQueue) async throws {
        let items = await mirror.finishedItems(afterMainEvents: []).filter { $0.folderID == pair.folderID }.map {
            FinderTagMirror.Item(folderID: $0.folderID, path: $0.path, root: pair.receiverFolder)
        }
        XCTAssertFalse(items.isEmpty, "The engine reported the items it wrote")
        await mirror.enqueue(items)
        await mirror.waitUntilIdle()
    }

    private func requireOptIn() async throws {
        let marker = TestScratch.projectRoot.appendingPathComponent(".build/run-real-syncthing-integration")
        let enabled = ProcessInfo.processInfo.environment["MISSISSIPPEER_RUN_SYNCTHING_INTEGRATION"] == "1"
            || FileManager.default.fileExists(atPath: marker.path)
        guard enabled else { throw XCTSkip("Run Scripts/test-real-syncthing.sh to enable the pinned-daemon selective-sync suite.") }

        let executable = TestScratch.projectRoot.appendingPathComponent("Mississipeer/Vendor/Syncthing/syncthing")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            XCTFail("The repository's vendored Syncthing binary is unavailable")
            throw SelectiveHarnessError.unavailable
        }
        let version = Process()
        version.executableURL = executable
        version.arguments = ["--version"]
        let pipe = Pipe()
        version.standardOutput = pipe
        version.standardError = FileHandle.nullDevice
        let termination = ProcessTerminationObservation(process: version)
        try version.run()
        do {
            try await termination.wait(timeout: 10)
        } catch {
            try await terminateAndConfirm(version, observation: termination, timeout: 5)
            throw error
        }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        let versionText = String(decoding: output, as: UTF8.self)
        XCTAssertEqual(version.terminationStatus, 0)
        XCTAssertTrue(versionText.contains("v2.1.2"), "Only the repository's pinned v2.1.2 daemon is accepted")
    }

    private func writePrototypeJournal(path: String, stage: String, to url: URL) throws {
        let record = SelectiveEvictionPrototypeJournal(relativePath: path, stage: stage)
        try JSONEncoder().encode(record).write(to: url, options: .atomic)
    }

    private func readPrototypeJournal(from url: URL) throws -> SelectiveEvictionPrototypeJournal {
        try JSONDecoder().decode(SelectiveEvictionPrototypeJournal.self, from: Data(contentsOf: url))
    }

    private func privateScratchDirectory() throws -> URL {
        let directory = TestScratch.makeDirectory().standardizedFileURL
        let scratchRoot = TestScratch.root.standardizedFileURL.path
        guard directory.path.hasPrefix(scratchRoot.hasSuffix("/") ? scratchRoot : scratchRoot + "/") else {
            throw XCTSkip("Private project test scratch could not be created")
        }
        privateScratchRoots.append(directory)
        return directory
    }

    private func makePeer(root: URL) async throws -> SelectiveSyncthingPeer {
        let peer = try SelectiveSyncthingPeer(root: root)
        ownedPeers.append(peer)
        try await peer.prepare()
        return peer
    }

    private func makePair(
        scratch: URL,
        folderID: String,
        sourceFiles: [(String, Data)],
        sourceFolderType: String,
        receiverFolderType: String = "receiveonly",
        receiverMaxReceiveKbps: Int? = nil,
        receiverPullerMaxPendingKiB: Int? = nil,
        receiverCopiers: Int? = nil,
        receiverOrder: String = SyncthingFolderConfigurationDTO.smallestFirstOrder
    ) async throws -> SelectiveSyncthingPair {
        let sourceFolder = scratch.appendingPathComponent("source-folder", isDirectory: true)
        let receiverFolder = scratch.appendingPathComponent("receiver-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: receiverFolder, withIntermediateDirectories: true)
        for (relativePath, data) in sourceFiles {
            let fileURL = sourceFolder.appendingPathComponent(relativePath)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL)
        }
        try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: true)
        try Data("*\n".utf8).write(to: receiverFolder.appendingPathComponent(".stignore"))

        let source = try await makePeer(root: scratch.appendingPathComponent("source-peer", isDirectory: true))
        let receiver = try await makePeer(root: scratch.appendingPathComponent("receiver-peer", isDirectory: true))
        let pair = SelectiveSyncthingPair(
            source: source,
            receiver: receiver,
            sourceFolder: sourceFolder,
            receiverFolder: receiverFolder,
            folderID: folderID,
            sourceFolderType: sourceFolderType,
            receiverMaxReceiveKbps: receiverMaxReceiveKbps
        )
        try source.launch()
        try receiver.launch()
        try await source.waitForHealth()
        try await receiver.waitForHealth()
        try await assertIsolated(source)
        try await assertIsolated(receiver)

        let sourceID = try await source.client.systemStatus().myID
        let receiverID = try await receiver.client.systemStatus().myID
        try await source.client.putDevice(SyncthingDeviceConfigurationDTO(
            deviceID: receiverID,
            name: "Selective receiver",
            addresses: ["tcp://127.0.0.1:\(receiver.syncPort)"]
        ))
        try await receiver.client.putDevice(SyncthingDeviceConfigurationDTO(
            deviceID: sourceID,
            name: "Selective source",
            addresses: ["tcp://127.0.0.1:\(source.syncPort)"],
            maxRecvKbps: receiverMaxReceiveKbps
        ))

        if receiverMaxReceiveKbps != nil {
            var options = try await receiver.client.options()
            options.limitBandwidthInLan = true
            try await receiver.client.patchOptions(options)
            let configuredOptions = try await receiver.client.options()
            XCTAssertEqual(configuredOptions.limitBandwidthInLan, true, "The private receiver enforces device bandwidth limits on loopback")
            let configuredDevices = try await receiver.client.devices()
            XCTAssertEqual(
                configuredDevices.first(where: { $0.deviceID == sourceID })?.maxRecvKbps,
                receiverMaxReceiveKbps,
                "The private receiver retained its synthetic per-peer receive rate limit"
            )
        }

        try await receiver.client.putFolder(SyncthingFolderConfigurationDTO(
            id: folderID,
            label: "Selective probe",
            path: receiverFolder.path,
            type: receiverFolderType,
            devices: [],
            order: receiverOrder,
            pullerMaxPendingKiB: receiverPullerMaxPendingKiB,
            copiers: receiverCopiers
        ))
        _ = try await receiver.client.setIgnores(folderID: folderID, patterns: ["*"])
        try await source.client.putFolder(SyncthingFolderConfigurationDTO(
            id: folderID,
            label: "Selective probe",
            path: sourceFolder.path,
            type: sourceFolderType,
            devices: [SyncthingFolderDeviceDTO(deviceID: receiverID)]
        ))
        try await receiver.client.putFolder(SyncthingFolderConfigurationDTO(
            id: folderID,
            label: "Selective probe",
            path: receiverFolder.path,
            type: receiverFolderType,
            devices: [SyncthingFolderDeviceDTO(deviceID: sourceID)],
            order: receiverOrder,
            pullerMaxPendingKiB: receiverPullerMaxPendingKiB,
            copiers: receiverCopiers
        ))
        return pair
    }

    private func assertIsolated(_ peer: SelectiveSyncthingPeer) async throws {
        let options = try await peer.client.options()
        XCTAssertEqual(options.globalAnnounceEnabled, false)
        XCTAssertEqual(options.localAnnounceEnabled, false)
        XCTAssertEqual(options.relaysEnabled, false)
        XCTAssertEqual(options.natEnabled, false)
        XCTAssertEqual(Set(options.listenAddresses ?? []), ["tcp://127.0.0.1:\(peer.syncPort)"])
    }

    private func latestEventID(from peer: SelectiveSyncthingPeer) async throws -> Int {
        let events = try await peer.client.events(since: 0, timeout: 0)
        return events.map(\.id).max() ?? 0
    }

    private func latestRemoteIndexEventID(from peer: SelectiveSyncthingPeer) async throws -> Int {
        let events = try await peer.client.remoteIndexEvents(since: 0)
        return events.map(\.id).max() ?? 0
    }

    private func waitForRemoteIndexUpdate(
        from peer: SelectiveSyncthingPeer,
        folderID: String,
        deviceID: String,
        after initialCursor: Int
    ) async throws -> Int {
        var cursor = initialCursor
        var itemCount = 0
        try await waitUntil("the source received the receiver's post-unignore remote index") {
            guard let events = try? await peer.client.remoteIndexEvents(since: cursor) else { return false }
            for event in events {
                cursor = max(cursor, event.id)
                guard event.id > initialCursor, event.type == "RemoteIndexUpdated",
                      case let .object(data)? = event.data,
                      case let .string(eventFolder)? = data["folder"], eventFolder == folderID,
                      case let .string(sender)? = data["device"], sender == deviceID,
                      case let .number(items)? = data["items"] else { continue }
                itemCount = Int(items)
                if itemCount > 0 { return true }
            }
            return false
        }
        return itemCount
    }

    private func remoteIndexUpdateItemCount(
        from peer: SelectiveSyncthingPeer,
        folderID: String,
        deviceID: String,
        after cursor: Int
    ) async throws -> Int {
        let events = try await peer.client.remoteIndexEvents(since: cursor)
        return events.reduce(into: 0) { total, event in
            guard event.id > cursor, event.type == "RemoteIndexUpdated",
                  case let .object(data)? = event.data,
                  case let .string(eventFolder)? = data["folder"], eventFolder == folderID,
                  case let .string(sender)? = data["device"], sender == deviceID,
                  case let .number(items)? = data["items"] else { return }
            total += Int(items)
        }
    }

    private func readRemoteFileRecord(
        from peer: SelectiveSyncthingPeer,
        folderID: String,
        deviceID: String,
        relativePath: String
    ) throws -> SelectiveRemoteFileRecordWitness {
        let home = peer.home.standardizedFileURL
        let canonicalHome = home.resolvingSymlinksInPath().standardizedFileURL
        let indexDirectory = home.appendingPathComponent("index-v2", isDirectory: true).standardizedFileURL
        let canonicalIndexDirectory = indexDirectory.resolvingSymlinksInPath().standardizedFileURL
        let expectedIndexDirectory = canonicalHome.appendingPathComponent("index-v2", isDirectory: true).standardizedFileURL
        guard canonicalIndexDirectory == expectedIndexDirectory else {
            throw SelectiveHarnessError.databaseReadFailed
        }
        let mainURL = indexDirectory.appendingPathComponent("main.db")
        let mainDatabase = try openReadOnlyDatabase(mainURL, containedBy: indexDirectory)
        defer { sqlite3_close(mainDatabase) }
        let databaseName = try sqliteText(
            from: mainDatabase,
            sql: "SELECT database_name FROM folders WHERE folder_id = ?1",
            bindings: [folderID]
        )
        guard !databaseName.isEmpty,
              URL(fileURLWithPath: databaseName).lastPathComponent == databaseName,
              !databaseName.contains("/") else {
            throw SelectiveHarnessError.databaseReadFailed
        }
        let folderDatabaseURL = indexDirectory.appendingPathComponent(databaseName).standardizedFileURL
        let folderDatabase = try openReadOnlyDatabase(folderDatabaseURL, containedBy: indexDirectory)
        defer { sqlite3_close(folderDatabase) }

        var statement: OpaquePointer?
        let sql = """
        SELECT f.sequence, f.remote_sequence, f.deleted, f.local_flags, v.version
        FROM files AS f
        INNER JOIN devices AS d ON d.idx = f.device_idx
        INNER JOIN file_names AS n ON n.idx = f.name_idx
        INNER JOIN file_versions AS v ON v.idx = f.version_idx
        WHERE d.device_id = ?1 AND n.name = ?2
        """
        guard sqlite3_prepare_v2(folderDatabase, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw SelectiveHarnessError.databaseReadFailed }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_text(statement, 1, deviceID, -1, sqliteTransientForSelectiveTests) == SQLITE_OK,
              sqlite3_bind_text(statement, 2, relativePath, -1, sqliteTransientForSelectiveTests) == SQLITE_OK else {
            throw SelectiveHarnessError.databaseReadFailed
        }

        var witness = SelectiveRemoteFileRecordWitness()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                witness.count += 1
                witness.sequence = sqlite3_column_int64(statement, 0)
                if sqlite3_column_type(statement, 1) != SQLITE_NULL {
                    witness.remoteSequence = sqlite3_column_int64(statement, 1)
                }
                witness.deleted = sqlite3_column_int(statement, 2) != 0
                let localFlags = sqlite3_column_int(statement, 3)
                witness.ignored = localFlags & 2 != 0 // v2.1.2 FlagLocalIgnored
                witness.invalid = localFlags & 64 != 0 // v2.1.2 FlagLocalRemoteInvalid
                if let version = sqlite3_column_text(statement, 4) {
                    witness.version = String(cString: version)
                    witness.emptyVersion = witness.version?.isEmpty == true
                }
            case SQLITE_DONE:
                return witness
            default:
                throw SelectiveHarnessError.databaseReadFailed
            }
        }
    }

    private func readLocalFileRecord(
        from peer: SelectiveSyncthingPeer,
        folderID: String,
        relativePath: String
    ) throws -> SelectiveRemoteFileRecordWitness {
        let home = peer.home.standardizedFileURL
        let canonicalHome = home.resolvingSymlinksInPath().standardizedFileURL
        let indexDirectory = home.appendingPathComponent("index-v2", isDirectory: true).standardizedFileURL
        let canonicalIndexDirectory = indexDirectory.resolvingSymlinksInPath().standardizedFileURL
        let expectedIndexDirectory = canonicalHome.appendingPathComponent("index-v2", isDirectory: true).standardizedFileURL
        guard canonicalIndexDirectory == expectedIndexDirectory else {
            throw SelectiveHarnessError.databaseReadFailed
        }
        let mainDatabase = try openReadOnlyDatabase(
            indexDirectory.appendingPathComponent("main.db"),
            containedBy: indexDirectory
        )
        defer { sqlite3_close(mainDatabase) }
        let databaseName = try sqliteText(
            from: mainDatabase,
            sql: "SELECT database_name FROM folders WHERE folder_id = ?1",
            bindings: [folderID]
        )
        guard !databaseName.isEmpty,
              URL(fileURLWithPath: databaseName).lastPathComponent == databaseName,
              !databaseName.contains("/") else {
            throw SelectiveHarnessError.databaseReadFailed
        }
        let folderDatabase = try openReadOnlyDatabase(
            indexDirectory.appendingPathComponent(databaseName).standardizedFileURL,
            containedBy: indexDirectory
        )
        defer { sqlite3_close(folderDatabase) }

        var statement: OpaquePointer?
        let sql = """
        SELECT f.sequence, f.remote_sequence, f.deleted, f.local_flags, v.version
        FROM files AS f
        INNER JOIN file_names AS n ON n.idx = f.name_idx
        INNER JOIN file_versions AS v ON v.idx = f.version_idx
        WHERE n.name = ?1 AND f.remote_sequence IS NULL
        """
        guard sqlite3_prepare_v2(folderDatabase, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw SelectiveHarnessError.databaseReadFailed }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_text(statement, 1, relativePath, -1, sqliteTransientForSelectiveTests) == SQLITE_OK else {
            throw SelectiveHarnessError.databaseReadFailed
        }

        var witness = SelectiveRemoteFileRecordWitness()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                witness.count += 1
                witness.sequence = sqlite3_column_int64(statement, 0)
                if sqlite3_column_type(statement, 1) != SQLITE_NULL {
                    witness.remoteSequence = sqlite3_column_int64(statement, 1)
                }
                witness.deleted = sqlite3_column_int(statement, 2) != 0
                let localFlags = sqlite3_column_int(statement, 3)
                witness.ignored = localFlags & 2 != 0
                witness.invalid = localFlags & (2 | 64) != 0
                if let version = sqlite3_column_text(statement, 4) {
                    witness.version = String(cString: version)
                    witness.emptyVersion = witness.version?.isEmpty == true
                }
            case SQLITE_DONE:
                return witness
            default:
                throw SelectiveHarnessError.databaseReadFailed
            }
        }
    }

    private func versionCountersMatch(databaseVersion: String?, restVersion: [String]?) -> Bool {
        guard let databaseVersion, let restVersion else { return false }
        func parsed(_ pairs: [String]) -> [String: UInt64]? {
            var counters: [String: UInt64] = [:]
            for pair in pairs {
                let components = pair.split(separator: ":", omittingEmptySubsequences: false)
                guard components.count == 2,
                      let value = UInt64(components[1]) else { return nil }
                let identifier = String(components[0]).uppercased()
                guard identifier.count == 7,
                      counters[identifier] == nil else { return nil }
                counters[identifier] = value
            }
            return counters
        }
        let restCounters = parsed(restVersion)
        let databasePairs = databaseVersion.isEmpty ? [] : databaseVersion.split(separator: ",").map(String.init)
        var databaseCounters: [String: UInt64] = [:]
        for pair in databasePairs {
            let components = pair.split(separator: ":", omittingEmptySubsequences: false)
            guard components.count == 2,
                  let fullID = UInt64(components[0], radix: 16),
                  let value = UInt64(components[1]) else { return false }
            var bigEndianID = fullID.bigEndian
            let bytes = withUnsafeBytes(of: &bigEndianID) { Array($0) }
            let identifier = Self.base32Prefix(bytes, characters: 7)
            guard identifier.count == 7,
                  databaseCounters[identifier] == nil else { return false }
            databaseCounters[identifier] = value
        }
        return restCounters == databaseCounters
    }

    private static func base32Prefix(_ bytes: [UInt8], characters: Int) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var output: [Character] = []
        output.reserveCapacity(characters)
        var accumulator: UInt32 = 0
        var bitCount = 0
        for byte in bytes {
            accumulator = (accumulator << 8) | UInt32(byte)
            bitCount += 8
            while bitCount >= 5, output.count < characters {
                bitCount -= 5
                let index = Int((accumulator >> UInt32(bitCount)) & 0x1f)
                output.append(alphabet[index])
            }
            if output.count == characters { break }
        }
        return String(output)
    }

    private func openReadOnlyDatabase(_ url: URL, containedBy root: URL) throws -> OpaquePointer {
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let standardizedURL = url.standardizedFileURL
        let canonicalURL = standardizedURL.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        let values = try? standardizedURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard canonicalURL.path.hasPrefix(rootPrefix),
              standardizedURL.path == canonicalURL.path,
              values?.isRegularFile == true,
              values?.isSymbolicLink != true,
              FileManager.default.fileExists(atPath: standardizedURL.path) else {
            throw SelectiveHarnessError.databaseReadFailed
        }
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(standardizedURL.path, &database, flags, nil) == SQLITE_OK,
              let database else {
            if let database { sqlite3_close(database) }
            throw SelectiveHarnessError.databaseReadFailed
        }
        guard sqlite3_busy_timeout(database, 5_000) == SQLITE_OK else {
            sqlite3_close(database)
            throw SelectiveHarnessError.databaseReadFailed
        }
        return database
    }

    private func sqliteText(from database: OpaquePointer, sql: String, bindings: [String]) throws -> String {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw SelectiveHarnessError.databaseReadFailed }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in bindings.enumerated() {
            guard sqlite3_bind_text(statement, Int32(offset + 1), value, -1, sqliteTransientForSelectiveTests) == SQLITE_OK else {
                throw SelectiveHarnessError.databaseReadFailed
            }
        }
        guard sqlite3_step(statement) == SQLITE_ROW,
              let text = sqlite3_column_text(statement, 0) else { return "" }
        return String(cString: text)
    }

    private func waitForFolderPausedEvent(
        from peer: SelectiveSyncthingPeer,
        folderID: String,
        after initialCursor: Int
    ) async throws {
        var cursor = initialCursor
        var observed = false
        try await waitUntil("the daemon emitted the matching FolderPaused stop barrier") {
            guard let events = try? await peer.client.events(since: cursor, timeout: 0) else { return false }
            for event in events {
                cursor = max(cursor, event.id)
                if event.type == "FolderPaused", Self.folderID(in: event) == folderID {
                    observed = true
                }
            }
            return observed
        }
    }

    private func waitForPausedQuiescence(from peer: SelectiveSyncthingPeer, folderID: String) async throws {
        var observation = "unavailable"
        do {
            try await waitUntil("paused configuration has no active file pull") {
                let folders = try? await peer.client.folders()
                guard folders?.first(where: { $0.id == folderID })?.paused == true else { return false }
                do {
                    let need = try await peer.client.need(folderID: folderID, perPage: 100)
                    observation = "progressCount=\(need.progress.count)"
                    return need.progress.isEmpty
                } catch SyncthingAPIError.http(let status, let message) {
                    let noRunnerError = status == 404 && message?.localizedCaseInsensitiveContains("no such folder") == true
                    observation = "httpStatus=\(status); noRunnerError=\(noRunnerError)"
                    return noRunnerError
                } catch {
                    observation = "otherRESTError"
                    return false
                }
            }
        } catch {
            XCTFail("Paused runner quiescence observation: \(observation)")
            throw error
        }
    }

    private func waitForPausedStartup(from peer: SelectiveSyncthingPeer, folderID: String) async throws {
        var observation = "unavailable"
        do {
            try await waitUntil("paused folder startup exposes no active file pull") {
                let folders = try? await peer.client.folders()
                guard folders?.first(where: { $0.id == folderID })?.paused == true else { return false }
                do {
                    let need = try await peer.client.need(folderID: folderID, perPage: 100)
                    observation = "progressCount=\(need.progress.count)"
                    return need.progress.isEmpty
                } catch SyncthingAPIError.http(let status, let message) {
                    let noRunnerError = status == 404 && message?.localizedCaseInsensitiveContains("no such folder") == true
                    observation = "httpStatus=\(status); noRunnerError=\(noRunnerError)"
                    return noRunnerError
                } catch {
                    observation = "otherRESTError"
                    return false
                }
            }
        } catch {
            XCTFail("Paused startup observation: \(observation)")
            throw error
        }
    }

    private static func folderID(in event: SyncthingEventDTO) -> String? {
        guard case let .object(data)? = event.data,
              case let .string(identifier)? = data["id"] else { return nil }
        return identifier
    }

    private func waitUntil(
        _ description: String,
        attempts: Int = 300,
        interval: Duration = .milliseconds(100),
        condition: () async throws -> Bool
    ) async throws {
        for _ in 0..<attempts {
            if try await condition() { return }
            try await Task.sleep(for: interval)
        }
        XCTFail("Timed out waiting for selective-sync condition: \(description)")
        throw SelectiveHarnessError.timedOut
    }

    private func hashFiles(_ files: [(String, Data)], under root: URL) throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: files.map { (relativePath, _) in
            (relativePath, try hashFile(root.appendingPathComponent(relativePath)))
        })
    }

    private func hashFile(_ url: URL) throws -> Data {
        Data(SHA256.hash(data: try Data(contentsOf: url)))
    }

    private func containsConflictCopy(for fileName: String, matching data: Data, under root: URL) throws -> Bool {
        let standardizedRoot = root.standardizedFileURL
        let rootPrefix = standardizedRoot.path.hasSuffix("/") ? standardizedRoot.path : standardizedRoot.path + "/"
        let fileURL = URL(fileURLWithPath: fileName)
        let stem = fileURL.deletingPathExtension().lastPathComponent
        let ext = fileURL.pathExtension
        let entries = try FileManager.default.contentsOfDirectory(
            at: standardizedRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        )
        for entry in entries {
            let canonicalEntry = entry.resolvingSymlinksInPath().standardizedFileURL
            let values = try? entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            let entryName = entry.lastPathComponent
            let isConflict = entryName.hasPrefix("\(fileName).sync-conflict")
                || (entryName.hasPrefix("\(stem).sync-conflict-") && (ext.isEmpty || entryName.hasSuffix(".\(ext)")))
            guard isConflict,
                  entry.path.hasPrefix(rootPrefix),
                  entry.path == canonicalEntry.path,
                  values?.isRegularFile == true,
                  values?.isSymbolicLink != true else { continue }
            if try Data(contentsOf: entry) == data { return true }
        }
        return false
    }

    private func assertNeverAcquiredLocalRecord(_ file: SyncthingFileDTO, at url: URL) throws {
        let local = try XCTUnwrap(file.local)
        XCTAssertEqual(local.name, "")
        XCTAssertEqual(local.size, 0)
        XCTAssertNotEqual(local.ignored, true)
        XCTAssertNotEqual(local.invalid, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    private func assertPreviouslyAcquiredIgnoredAbsent(
        _ file: SyncthingFileDTO,
        relativePath: String,
        expectedVersion: [String],
        at url: URL
    ) throws {
        let local = try XCTUnwrap(file.local)
        XCTAssertEqual(local.name, relativePath)
        XCTAssertEqual(local.size, 0)
        XCTAssertEqual(local.ignored, true)
        XCTAssertEqual(local.invalid, true)
        XCTAssertEqual(local.version, expectedVersion)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    private func deterministicData(count: Int, seed: UInt64) -> Data {
        var value = seed
        return Data((0..<count).map { _ in
            value ^= value << 13
            value ^= value >> 7
            value ^= value << 17
            return UInt8(truncatingIfNeeded: value)
        })
    }
}

/// The app's own REST client against a private engine. New devices get a loopback
/// address, because these engines run without discovery.
private struct LoopbackEnrollmentREST: ShareEnrollmentREST {
    let base: URLSessionShareEnrollmentREST
    let addresses: [String: String]

    init(peer: SelectiveSyncthingPeer, addresses: [String: String]) {
        let url = URL(string: "http://127.0.0.1:\(peer.guiPort)")!
        base = URLSessionShareEnrollmentREST(session: .shared) { (url, "private-test-api-key") }
        self.addresses = addresses
    }

    func get(_ path: String, query: [URLQueryItem]) async throws -> Data { try await base.get(path, query: query) }

    func send(_ path: String, query: [URLQueryItem], method: String, body: Data?) async throws {
        var body = body
        if method == "PUT", path.hasPrefix("rest/config/devices/"), let data = body,
           var device = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           let id = device["deviceID"] as? String, let address = addresses[id] {
            device["addresses"] = [address]
            body = try JSONSerialization.data(withJSONObject: device)
        }
        try await base.send(path, query: query, method: method, body: body)
    }
}

private struct SelectiveRemoteFileRecordWitness {
    var count = 0
    var sequence: Int64?
    var remoteSequence: Int64?
    var deleted = false
    var ignored = false
    var invalid = false
    var emptyVersion = false
    var version: String?
}

private struct SelectiveEvictionPrototypeJournal: Codable, Equatable {
    let relativePath: String
    let stage: String
}

private let sqliteTransientForSelectiveTests = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private struct SelectiveSyncthingPair {
    let source: SelectiveSyncthingPeer
    let receiver: SelectiveSyncthingPeer
    let sourceFolder: URL
    let receiverFolder: URL
    let folderID: String
    let sourceFolderType: String
    let receiverMaxReceiveKbps: Int?

    func waitForConnection() async throws {
        let sourceID = try await source.client.systemStatus().myID
        let receiverID = try await receiver.client.systemStatus().myID
        for _ in 0..<240 {
            let sourceConnections = try? await source.client.connections()
            let receiverConnections = try? await receiver.client.connections()
            if sourceConnections?.connections[receiverID]?.connected == true,
               receiverConnections?.connections[sourceID]?.connected == true { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("The isolated peers did not connect over loopback")
        throw SelectiveHarnessError.timedOut
    }

}

private actor PeerServiceManager: BackgroundSyncServiceManaging {
    let port: Int
    init(port: Int) { self.port = port }
    func state() async -> BackgroundServiceState { .running }
    func setEnabled(_ enabled: Bool) async throws {}
    func runtime() async throws -> SyncthingRuntimeInfo {
        SyncthingRuntimeInfo(apiBaseURL: URL(string: "http://127.0.0.1:\(port)")!, apiKey: "private-test-api-key",
                             processIdentifier: nil, version: "v2.1.2", startedAt: Date(), syncPort: nil)
    }
    func openApprovalSettings() async {}
}

private final class SelectiveSyncthingPeer {
    let home: URL
    let guiPort: Int
    let syncPort: Int
    let client: SyncthingRESTClient
    private let executable: URL
    private let apiKey = "private-test-api-key"
    private var process: Process?
    private var terminationObservation: ProcessTerminationObservation?
    private var auxiliaryProcesses: [(process: Process, observation: ProcessTerminationObservation)] = []

    init(root: URL) throws {
        let projectRoot = TestScratch.projectRoot
        executable = projectRoot.appendingPathComponent("Mississipeer/Vendor/Syncthing/syncthing")
        home = root.appendingPathComponent("home", isDirectory: true)
        if root.lastPathComponent.hasPrefix("source") {
            guiPort = Int.random(in: 31_000...34_000)
            syncPort = Int.random(in: 45_000...50_000)
        } else {
            guiPort = Int.random(in: 35_000...39_000)
            syncPort = Int.random(in: 51_000...58_000)
        }
        let apiBaseURL = URL(string: "http://127.0.0.1:\(guiPort)")!
        let apiKey = self.apiKey
        client = SyncthingRESTClient {
            SyncthingRuntimeInfo(
                apiBaseURL: apiBaseURL,
                apiKey: apiKey,
                processIdentifier: nil,
                version: "v2.1.2",
                startedAt: Date(),
                syncPort: nil
            )
        }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    func prepare() async throws {
        let generator = Process()
        generator.executableURL = executable
        generator.arguments = ["generate", "--no-port-probing", "--home=\(home.path)"]
        generator.standardOutput = FileHandle.nullDevice
        generator.standardError = FileHandle.nullDevice
        let generatorTermination = ProcessTerminationObservation(process: generator)
        try generator.run()
        auxiliaryProcesses.append((generator, generatorTermination))
        do {
            try await generatorTermination.wait(timeout: 15)
        } catch {
            try await terminateAndConfirm(generator, observation: generatorTermination, timeout: 5)
            throw error
        }
        auxiliaryProcesses.removeAll { $0.process === generator }
        guard generator.terminationStatus == 0 else { throw SelectiveHarnessError.homeGenerationFailed }
        try Self.configurePrivateHome(home, guiPort: guiPort, syncPort: syncPort)
    }

    func launch() throws {
        if process?.isRunning == true { return }
        guard process == nil else { throw SelectiveHarnessError.previousProcessNotReaped }
        let child = Process()
        child.executableURL = executable
        child.arguments = [
            "serve",
            "--home=\(home.path)",
            "--gui-address=127.0.0.1:\(guiPort)",
            "--gui-apikey=\(apiKey)",
            "--no-browser",
            "--no-port-probing",
            "--no-restart",
            "--no-upgrade"
        ]
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        let observation = ProcessTerminationObservation(process: child)
        try child.run()
        process = child
        terminationObservation = observation
    }

    func waitForHealth() async throws {
        for _ in 0..<180 {
            if (try? await client.health()) != nil { return }
            if process?.isRunning == false { throw SelectiveHarnessError.daemonExited }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw SelectiveHarnessError.timedOut
    }

    func restart() async throws {
        try await client.shutdown()
        try await waitForExit()
        try launch()
        try await waitForHealth()
    }

    func resetFolderForFeasibilityTest(folderID: String) async throws -> Int {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = guiPort
        components.path = "/rest/system/reset"
        components.queryItems = [URLQueryItem(name: "folder", value: folderID)]
        guard let url = components.url else { throw SelectiveHarnessError.homeConfigurationInvalid }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        request.timeoutInterval = 30
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw SelectiveHarnessError.unavailable }
        return response.statusCode
    }

    func runSelectiveMetadataDrop(
        scratchRoot: URL,
        folderID: String,
        sourceDeviceID: String,
        selectedPath: String,
        retainedPath: String
    ) async throws -> String {
        guard process?.isRunning != true else { throw SelectiveHarnessError.unavailable }
        let executable = TestScratch.projectRoot.appendingPathComponent(".build/selective-metadata-prototype")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw SelectiveHarnessError.unavailable
        }
        let command = Process()
        command.executableURL = executable
        let canonicalIndex = home
            .appendingPathComponent("index-v2", isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let canonicalScratch = scratchRoot.resolvingSymlinksInPath().standardizedFileURL
        command.arguments = [
            canonicalIndex.path,
            canonicalScratch.path,
            folderID,
            sourceDeviceID,
            selectedPath,
            retainedPath,
            "true"
        ]
        let output = Pipe()
        let errors = Pipe()
        command.standardOutput = output
        command.standardError = errors
        let observation = ProcessTerminationObservation(process: command)
        try command.run()
        auxiliaryProcesses.append((command, observation))
        do {
            try await observation.wait(timeout: 15)
        } catch {
            try await terminateAndConfirm(command, observation: observation, timeout: 5)
            throw error
        }
        auxiliaryProcesses.removeAll { $0.process === command }
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        let errorBytes = errors.fileHandleForReading.readDataToEndOfFile()
        let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard command.terminationStatus == 0 else {
            let stage = String(decoding: errorBytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw SelectiveHarnessError.metadataPrototypeFailed(stage)
        }
        return text
    }

    /// The engine can take more than 10 s to close its database and connections.
    func waitForExit(timeout: TimeInterval = 30) async throws {
        guard let process, let terminationObservation else { return }
        try await terminationObservation.wait(timeout: timeout)
        guard !process.isRunning else { throw SelectiveHarnessError.processTerminationUnconfirmed }
        self.process = nil
        self.terminationObservation = nil
    }

    func terminateConfirmed() async throws {
        var couldNotConfirmTermination = false
        if let process, let terminationObservation {
            if process.isRunning { process.terminate() }
            do {
                try await terminationObservation.wait(timeout: 10)
                guard !process.isRunning else { throw SelectiveHarnessError.processTerminationUnconfirmed }
                self.process = nil
                self.terminationObservation = nil
            } catch {
                couldNotConfirmTermination = true
            }
        }
        for child in Array(auxiliaryProcesses.reversed()) {
            do {
                try await terminateAndConfirm(child.process, observation: child.observation, timeout: 10)
                auxiliaryProcesses.removeAll { $0.process === child.process }
            } catch {
                couldNotConfirmTermination = true
            }
        }
        if couldNotConfirmTermination { throw SelectiveHarnessError.processTerminationUnconfirmed }
    }

    private static func configurePrivateHome(_ home: URL, guiPort: Int, syncPort: Int) throws {
        let configURL = home.appendingPathComponent("config.xml")
        let document = try XMLDocument(contentsOf: configURL, options: [.nodePreserveAll])
        guard let root = document.rootElement(),
              let options = root.elements(forName: "options").first,
              let gui = root.elements(forName: "gui").first else {
            throw SelectiveHarnessError.homeConfigurationInvalid
        }

        func replace(_ name: String, with value: String, in element: XMLElement) {
            for oldNode in element.elements(forName: name) { oldNode.detach() }
            element.addChild(XMLElement(name: name, stringValue: value))
        }
        replace("listenAddress", with: "tcp://127.0.0.1:\(syncPort)", in: options)
        replace("globalAnnounceEnabled", with: "false", in: options)
        replace("localAnnounceEnabled", with: "false", in: options)
        replace("relaysEnabled", with: "false", in: options)
        replace("natEnabled", with: "false", in: options)
        replace("address", with: "127.0.0.1:\(guiPort)", in: gui)
        if !options.elements(forName: "urAccepted").isEmpty {
            replace("urAccepted", with: "-1", in: options)
        }
        try document.xmlData(options: [.nodePrettyPrint]).write(to: configURL, options: .atomic)
    }
}

private final class ProcessTerminationObservation: @unchecked Sendable {
    private let condition = NSCondition()
    private var didTerminate = false

    init(process: Process) {
        process.terminationHandler = { [weak self] _ in self?.markTerminated() }
    }

    func wait(timeout: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .utility).async {
                let deadline = Date(timeIntervalSinceNow: timeout)
                self.condition.lock()
                while !self.didTerminate {
                    if !self.condition.wait(until: deadline), !self.didTerminate {
                        self.condition.unlock()
                        continuation.resume(throwing: SelectiveHarnessError.timedOut)
                        return
                    }
                }
                self.condition.unlock()
                continuation.resume()
            }
        }
    }

    private func markTerminated() {
        condition.lock()
        didTerminate = true
        condition.broadcast()
        condition.unlock()
    }
}

private func terminateAndConfirm(
    _ process: Process,
    observation: ProcessTerminationObservation,
    timeout: TimeInterval
) async throws {
    if process.isRunning { process.terminate() }
    try await observation.wait(timeout: timeout)
    guard !process.isRunning else { throw SelectiveHarnessError.processTerminationUnconfirmed }
}

private enum SelectiveHarnessError: Error {
    case unavailable
    case timedOut
    case daemonExited
    case homeGenerationFailed
    case homeConfigurationInvalid
    case databaseReadFailed
    case metadataPrototypeFailed(String)
    case previousProcessNotReaped
    case processTerminationUnconfirmed
}
#endif
