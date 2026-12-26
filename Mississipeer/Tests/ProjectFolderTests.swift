import Foundation
import PeerSyncKit
import XCTest
@testable import Mississipeer

/// Project folders and agent holds (DEC-0040).
final class ProjectFolderTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func make(_ paths: [String]) throws -> URL {
        let root = TestScratch.makeDirectory()
        for path in paths {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        return root
    }

    // MARK: Skip rules

    func testGitAndGeneratedFilesAreSkippedByDefaultAndAmbiguousNamesAreNot() {
        let patterns = ProjectFolderRules.patterns(ProjectFolderSettings())
        for name in [".git", "node_modules", ".build", "DerivedData", ".next", ".venv", "__pycache__", "xcuserdata", ".claude/worktrees"] {
            XCTAssertTrue(patterns.contains(name), name)
        }
        for name in ["build", "dist", "target", ".env"] { XCTAssertFalse(patterns.contains(name), name) }
        XCTAssertFalse(patterns.contains { $0.contains("(?d)") }, "A skipped item must never be deletable by a peer")
        XCTAssertFalse(ProjectFolderRules.patterns(ProjectFolderSettings(includesGit: true)).contains(".git"))
    }

    func testChosenPathsAreAnchoredEscapedAndUnsafeOnesDropped() {
        let settings = ProjectFolderSettings(skippedPaths: ["a [1]/build", "../x", "/abs", "two\nlines", "a//b", ".stfolder", "back\\slash"])
        let patterns = ProjectFolderRules.patterns(settings)
        XCTAssertEqual(patterns.filter { $0.hasPrefix("/") }, ["/.sync", "/a \\[1\\]/build"])
        XCTAssertFalse(patterns.contains { $0.contains("\n") || $0.contains("..") })
    }

    func testMergeKeepsTheOwnersLinesAndIsStable() {
        let owner = ["*.log", "!keep.log"]
        let first = ProjectFolderRules.merged(existing: owner, settings: ProjectFolderSettings())
        XCTAssertEqual(first.first, ProjectFolderRules.blockStart)
        XCTAssertEqual(Array(first.suffix(2)), owner)
        XCTAssertEqual(ProjectFolderRules.merged(existing: first, settings: ProjectFolderSettings()), first)
        let changed = ProjectFolderRules.merged(existing: first, settings: ProjectFolderSettings(includesGit: true))
        XCTAssertFalse(changed.contains(".git"))
        XCTAssertEqual(ProjectFolderRules.merged(existing: changed, settings: nil), owner)
        // A block whose end was deleted by hand must not swallow owner lines.
        XCTAssertEqual(ProjectFolderRules.merged(existing: [ProjectFolderRules.blockStart] + owner, settings: nil), owner)
    }

    func testIgnoreFileIsWrittenOnDiskAndRemovalLeavesOwnerLines() throws {
        let root = try make(["Package.swift"])
        let file = root.appendingPathComponent(".stignore")
        try ProjectFolderRules.writeIgnoreFile(in: root, settings: nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try Data("*.log\n".utf8).write(to: file)
        try ProjectFolderRules.writeIgnoreFile(in: root, settings: ProjectFolderSettings())
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("\n.git\n"))
        try ProjectFolderRules.writeIgnoreFile(in: root, settings: nil)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "*.log\n")
    }

    // MARK: Detection and suggestions

    func testDetectionFindsProjectsAndLeavesMediaAlone() throws {
        XCTAssertTrue(ProjectFolderRules.looksLikeProject(try make(["package.json"])))
        XCTAssertTrue(ProjectFolderRules.looksLikeProject(try make(["App.xcodeproj/project.pbxproj"])))
        XCTAssertTrue(ProjectFolderRules.looksLikeProject(try make(["Code/App/.git/HEAD"])), "A folder of projects")
        XCTAssertFalse(ProjectFolderRules.looksLikeProject(try make(["Albums/One/track.mp3", "Films/a.mkv"])))
        XCTAssertFalse(ProjectFolderRules.looksLikeProject(try make(["a/b/c/d/.git/HEAD"])), "Too deep to look for")
    }

    func testSuggestionsComeFromUsualNamesAndPlainGitignoreEntries() throws {
        let root = try make([
            "build/a", "web/dist/b", "node_modules/pkg/dist/c", "evidence/run.txt", "test folder/film.mp4", "out.xcresult/Info.plist", "src/main.swift"
        ])
        try Data("# c\n.build/\n/test folder/\nevidence/\n*.p12\n!keep\nmissing/\n../up\n".utf8)
            .write(to: root.appendingPathComponent(".gitignore"))
        XCTAssertEqual(ProjectFolderRules.suggestions(in: root), ["build", "evidence", "out.xcresult", "test folder", "web/dist"])
    }

    func testNestedGitignoresCountAndSizesAndWarningsAreShown() throws {
        let root = try make([
            "server/out/a.txt", "server/out/b.txt", "server/src/a.swift", "takes/one.wav", "takes/.DS_Store", "takes/two.wav",
            "release/App.dSYM/Info.plist", "release/App.xcarchive/Info.plist", "dist/x.js", "build/lib/.git/HEAD"
        ])
        try Data("out/\n".utf8).write(to: root.appendingPathComponent("server/.gitignore"))
        try Data("takes/\nrelease/\n".utf8).write(to: root.appendingPathComponent(".gitignore"))
        let found = Dictionary(uniqueKeysWithValues: ProjectFolderRules.measuredSuggestions(in: root).map { ($0.path, $0) })
        XCTAssertEqual(Set(found.keys), ["server/out", "takes", "release", "dist", "build"])
        XCTAssertEqual(found["server/out"]?.files, 2)
        XCTAssertEqual(found["takes"]?.caution, .recordings(2), "Files after a skipped file still count")
        XCTAssertEqual(found["release"]?.caution, .appArchives)
        XCTAssertEqual(found["build"]?.caution, .gitRepository)
        XCTAssertEqual(ProjectFolderRules.plainOutputPaths(in: root), ["dist", "server/out"], "Only plain output is skipped without asking")
    }

    func testNewerToolCachesAreSkippedAndHistoryCopiesAreNot() {
        for name in [".svelte-kit", ".turbo", ".pytest_cache", ".DS_Store", ".venv", ".venv312", "Film.mkv.!sync"] {
            XCTAssertTrue(ProjectFolderRules.isGeneratedName(name), name)
        }
        for name in [".swiftpm", ".wrangler", "build", ProjectFolderRules.gitHistoryName, ".gitignore"] {
            XCTAssertFalse(ProjectFolderRules.isGeneratedName(name), name)
        }
    }

    func testQuietCheckIgnoresSkippedItems() throws {
        let root = try make(["src/main.swift", ".git/index", "node_modules/x"])
        let old = Date(timeIntervalSinceNow: -1_000)
        for path in ["src/main.swift", "src"] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: root.appendingPathComponent(path).path)
        }
        XCTAssertNil(ProjectFolderRules.recentChange(in: root, period: 120, now: Date()))
        try Data("y".utf8).write(to: root.appendingPathComponent("src/main.swift"))
        XCTAssertNotNil(ProjectFolderRules.recentChange(in: root, period: 120, now: Date().addingTimeInterval(1)))
    }

    // MARK: Hold store

    func testTimingConstants() {
        XCTAssertEqual(AgentHold.lifetime, 1800)
        XCTAssertEqual(AgentHold.renewInterval, 60)
        XCTAssertEqual(AgentHold.quietPeriod, 120)
        XCTAssertEqual(ProjectFolderRules.watcherDelay, 120)
        XCTAssertEqual(ProjectFolderRules.watcherTimeout, 1800)
    }

    func testFolderIsFreeOnlyAfterTheLastAgentReleases() throws {
        let store = AgentHoldStore(directory: TestScratch.makeDirectory()), folder = UUID()
        XCTAssertTrue(try store.acquire(folder: folder, session: "a", agent: "One", now: now))
        XCTAssertTrue(try store.acquire(folder: folder, session: "b", agent: "Two\n\u{7}", now: now))
        XCTAssertEqual(try store.load().holds.map(\.agent), ["One", "Two"])
        XCTAssertEqual(try store.release(session: "a"), [])
        XCTAssertTrue(store.isHeld(folder))
        XCTAssertEqual(try store.release(session: "b"), [folder])
        XCTAssertEqual(try store.load().resuming, [folder], "Remembered until the engine confirms")
        XCTAssertEqual(try store.release(session: "b"), [])
        let mode = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        XCTAssertThrowsError(try store.acquire(folder: folder, session: "bad session", agent: "x"))
    }

    func testOwnersSyncNowBeatsAWorkingAgentUntilItGetsNewWork() throws {
        let store = AgentHoldStore(directory: TestScratch.makeDirectory()), folder = UUID()
        try store.acquire(folder: folder, session: "a", agent: "One", now: now)
        try store.overrideHolds(on: folder, now: now)
        XCTAssertFalse(store.isHeld(folder))
        XCTAssertFalse(try store.acquire(folder: folder, session: "a", agent: "One", explicit: false, now: now))
        XCTAssertFalse(store.isHeld(folder))
        XCTAssertTrue(try store.acquire(folder: folder, session: "a", agent: "One", explicit: true, now: now))
        XCTAssertTrue(store.isHeld(folder))
    }

    func testNewerOrUnreadableListHoldsNothingAndIsNotOverwritten() throws {
        let store = AgentHoldStore(directory: TestScratch.makeDirectory()), folder = UUID()
        let newer = Data(#"{"version":2,"holds":[],"resuming":[],"overrides":[]}"#.utf8)
        try newer.write(to: store.fileURL)
        XCTAssertFalse(store.isHeld(folder))
        XCTAssertThrowsError(try store.acquire(folder: folder, session: "a", agent: "One"))
        XCTAssertNoThrow(try store.overrideHolds(on: folder), "The owner can always resume")
        XCTAssertEqual(try Data(contentsOf: store.fileURL), newer)
    }

    // MARK: Enforcer

    private func enforcer(_ store: AgentHoldStore, _ rest: HoldREST, folder: UUID, root: URL?, ownerPaused: Bool = false) -> AgentHoldEnforcer {
        AgentHoldEnforcer(store: store, rest: rest) {
            [AgentHoldFolderFacts(id: folder, syncthingFolderID: "project", localURL: root, isPaused: ownerPaused)]
        }
    }

    func testEnforcerPausesHeldFoldersAndFinishesAnInterruptedRelease() async throws {
        let store = AgentHoldStore(directory: TestScratch.makeDirectory()), folder = UUID(), rest = HoldREST()
        let enforcer = enforcer(store, rest, folder: folder, root: nil)
        try await enforcer.reconcile(now: now)
        var requests = await rest.requests
        XCTAssertEqual(requests, 0, "Nothing is asked of the engine while nothing is held")

        try store.acquire(folder: folder, session: "a", agent: "One", now: now)
        try await enforcer.reconcile(now: now)
        var paused = await rest.paused
        XCTAssertTrue(paused)

        _ = try store.release(session: "a") // the CLI stopped here
        try await enforcer.reconcile(now: now)
        paused = await rest.paused
        XCTAssertFalse(paused)
        XCTAssertEqual(try store.load().resuming, [])
        requests = await rest.requests
        try await enforcer.reconcile(now: now)
        let after = await rest.requests
        XCTAssertEqual(after, requests)
    }

    func testReleaseNeverResumesAFolderTheOwnerPaused() async throws {
        let store = AgentHoldStore(directory: TestScratch.makeDirectory()), folder = UUID(), rest = HoldREST()
        await rest.set(paused: true)
        try store.acquire(folder: folder, session: "a", agent: "One", now: now)
        _ = try store.release(session: "a")
        try await enforcer(store, rest, folder: folder, root: nil, ownerPaused: true).reconcile(now: now)
        let paused = await rest.paused
        XCTAssertTrue(paused)
        XCTAssertEqual(try store.load().resuming, [])
    }

    func testAnExpiredHoldWaitsForQuietFilesThenResumes() async throws {
        let store = AgentHoldStore(directory: TestScratch.makeDirectory()), folder = UUID(), rest = HoldREST()
        let root = try make(["main.swift"])
        let changed = now.addingTimeInterval(1_750)
        for path in [root.path, root.appendingPathComponent("main.swift").path] {
            try FileManager.default.setAttributes([.modificationDate: changed], ofItemAtPath: path)
        }
        let enforcer = enforcer(store, rest, folder: folder, root: root)
        try store.acquire(folder: folder, session: "a", agent: "One", now: now)
        try await enforcer.reconcile(now: now.addingTimeInterval(1_799))
        XCTAssertTrue(store.isHeld(folder), "Not expired yet")
        try await enforcer.reconcile(now: now.addingTimeInterval(1_800))
        XCTAssertTrue(store.isHeld(folder), "Expired, but a file changed 50 s ago")
        try await enforcer.reconcile(now: now.addingTimeInterval(1_871))
        XCTAssertFalse(store.isHeld(folder))
        let paused = await rest.paused
        XCTAssertFalse(paused)
    }

    func testALiveHoldKeepsTheFolderWhenAnotherExpires() async throws {
        let store = AgentHoldStore(directory: TestScratch.makeDirectory()), folder = UUID(), rest = HoldREST()
        try store.acquire(folder: folder, session: "old", agent: "One", now: now)
        try store.acquire(folder: folder, session: "live", agent: "Two", now: now.addingTimeInterval(1_000))
        try await enforcer(store, rest, folder: folder, root: nil).reconcile(now: now.addingTimeInterval(1_900))
        XCTAssertEqual(try store.load().holds.map(\.session), ["live"])
        let paused = await rest.paused
        XCTAssertTrue(paused)
    }

    // MARK: Persistence and presentation

    func testProjectSettingsSurviveARoundTripAndAHelperRewrite() async throws {
        let url = TestScratch.makeDirectory().appendingPathComponent("configuration.json")
        let store = SyncConfigurationStore(fileURL: url)
        var record = ManagedSyncFolderRecord(
            id: UUID(), syncthingFolderID: "project", libraryID: nil, name: "App", localURL: url.deletingLastPathComponent(),
            mode: .sendOnly, sharedWithSyncthingDeviceIDs: [], isControlFolder: false, createdAt: now
        )
        record.project = ProjectFolderSettings(includesGit: true, skippedPaths: ["dist"])
        try await store.save(SyncConfiguration(folders: [record]))
        let loaded = try await SyncConfigurationStore(fileURL: url).load()
        XCTAssertEqual(loaded.folders.first?.project, record.project)

        let original = try Data(contentsOf: url)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var folders = try XCTUnwrap(object["folders"] as? [[String: Any]])
        folders[0]["project"] = nil // the helper does not model this key
        object["folders"] = folders
        let merged = try ConfigurationDocumentMerge.preservingUnmodelledKeys(
            from: original, in: JSONSerialization.data(withJSONObject: object),
            modelledKeys: ["folders"], modelledFolderKeys: ["id", "name"]
        )
        XCTAssertTrue(String(decoding: merged, as: UTF8.self).contains("\"skippedPaths\""))
    }

    func testEngineRecordIsUpdatedOnlyWhenTheQuietTimeDiffers() {
        func folder(_ delay: Double?, _ timeout: Double?) -> SyncthingFolderConfigurationDTO {
            SyncthingFolderConfigurationDTO(id: "p", label: "", path: "/p", type: "sendonly", devices: [],
                                            fsWatcherDelayS: delay, fsWatcherTimeoutS: timeout)
        }
        XCTAssertFalse(SyncthingCoordinator.folderConfigurationNeedsUpdate(current: folder(10, 0), desired: folder(nil, nil)))
        XCTAssertTrue(SyncthingCoordinator.folderConfigurationNeedsUpdate(current: folder(10, 0), desired: folder(120, 1800)))
        XCTAssertFalse(SyncthingCoordinator.folderConfigurationNeedsUpdate(current: folder(120, 1800), desired: folder(120, 1800)))
        XCTAssertTrue(SyncthingCoordinator.folderConfigurationNeedsUpdate(current: folder(120, 1800), desired: folder(nil, nil)))
    }

    @MainActor
    func testPauseAllCoversHeldFoldersAndResumeAllLeavesAgentsAlone() {
        func folder(paused: Bool, hold: SyncFolderAgentHold? = nil) -> SyncFolder {
            var folder = SyncFolder(
                id: UUID(), syncthingFolderID: "f", libraryID: nil, name: "F", localURL: nil, mode: .sendOnly, health: .healthy,
                progress: 1, totalBytes: 0, totalItems: 0, sharedWithDeviceIDs: [], conflictCount: 0, isPaused: paused, isRemoteOnly: false
            )
            folder.agentHold = hold
            return folder
        }
        let held = folder(paused: true, hold: SyncFolderAgentHold(agents: ["Claude Code"], isPausedByOwner: false))
        let active = folder(paused: false), paused = folder(paused: true)
        var snapshot = SyncSnapshot.disabled
        snapshot.serviceState = .running
        snapshot.folders = [held, active, paused]
        XCTAssertEqual(Set(SyncViewModel.foldersToChange(allPaused: true, in: snapshot).map(\.id)), [held.id, active.id])
        XCTAssertEqual(SyncViewModel.foldersToChange(allPaused: false, in: snapshot).map(\.id), [paused.id])
        XCTAssertEqual(SyncViewModel.statusSummary(for: snapshot), "Up to date · 1 waiting for an agent · 1 paused")
        snapshot.folders = [held]
        XCTAssertFalse(SyncViewModel.isEverythingPaused(snapshot))
        XCTAssertEqual(held.agentHold?.label, "Claude Code working")
        XCTAssertEqual(SyncFolderAgentHold(agents: ["Agent"], isPausedByOwner: false).label, "Agent working")
        XCTAssertEqual(SyncFolderAgentHold(agents: ["A", "B"], isPausedByOwner: false).label, "2 agents working")
    }

    #if os(macOS)
    func testSetupTextNamesEveryHookAndQuotesThePath() throws {
        let ctl = "/Apps/🎵 it's/mississipeerctl"
        let settings = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(AgentSetupGuide.claudeCodeSettings(ctl: ctl).utf8)) as? [String: [String: [[String: Any]]]])
        let hooks = try XCTUnwrap(settings["hooks"])
        XCTAssertEqual(Set(hooks.keys), ["UserPromptSubmit", "PreToolUse", "Stop", "SessionEnd"])
        let command = (hooks["Stop"]?.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String
        XCTAssertEqual(command, #"'/Apps/🎵 it'\''s/mississipeerctl' claude-hook"#)
        let text = AgentSetupGuide.instructions(ctl: ctl)
        for word in ["hold --path", "renew --hold", "release --hold"] { XCTAssertTrue(text.contains(word)) }
    }
    #endif
}

private actor HoldREST: ShareEnrollmentREST {
    private(set) var paused = false
    private(set) var requests = 0
    func set(paused: Bool) { self.paused = paused }
    func get(_ path: String, query: [URLQueryItem]) async throws -> Data {
        requests += 1
        return try JSONSerialization.data(withJSONObject: [["id": "project", "paused": paused] as [String: Any]])
    }
    func send(_ path: String, query: [URLQueryItem], method: String, body: Data?) async throws {
        requests += 1
        XCTAssertEqual(path, "rest/config/folders/project")
        XCTAssertEqual(method, "PATCH")
        let object = try JSONSerialization.jsonObject(with: body ?? Data()) as? [String: Bool]
        paused = try XCTUnwrap(object?["paused"])
    }
}

#if os(macOS)
/// The coordinator against a fake daemon that remembers what it is sent.
final class ProjectFolderCoordinatorTests: XCTestCase {
    override func tearDown() { ProjectDaemonURLProtocol.reset(); super.tearDown() }

    private func makeCoordinator(root: URL, records: [ManagedSyncFolderRecord] = []) async throws
        -> (SyncthingCoordinator, SyncConfigurationStore) {
        let store = SyncConfigurationStore(fileURL: root.appendingPathComponent("state/configuration.json"))
        try await store.save(SyncConfiguration(folders: records))
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [ProjectDaemonURLProtocol.self]
        let coordinator = SyncthingCoordinator(
            configurationStore: store,
            identityStore: DeviceIdentityStore(localTestIdentityFileURL: root.appendingPathComponent("state/identity.json")),
            serviceManager: ProjectServiceManager(),
            indexer: MockMediaLibraryIndexer(),
            manifestRepository: SignedManifestRepository(
                directoryURL: root.appendingPathComponent("state/manifests", isDirectory: true),
                sequenceStateURL: root.appendingPathComponent("state/manifest-state.json")
            ),
            session: URLSession(configuration: session)
        )
        return (coordinator, store)
    }

    private func makeProject(_ root: URL) throws -> URL {
        let folder = root.appendingPathComponent("App", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".git"), withIntermediateDirectories: true)
        return folder
    }

    private func record(_ folder: URL, project: ProjectFolderSettings? = ProjectFolderSettings()) -> ManagedSyncFolderRecord {
        var record = ManagedSyncFolderRecord(
            id: UUID(), syncthingFolderID: "project", libraryID: nil, name: "App", localURL: folder, mode: .sendOnly,
            sharedWithSyncthingDeviceIDs: [], isControlFolder: false, createdAt: Date()
        )
        record.project = project
        return record
    }

    func testAddingAProjectWritesTheRulesBeforeTheEngineHearsOfTheFolder() async throws {
        let root = TestScratch.makeDirectory()
        let folder = try makeProject(root)
        let (coordinator, store) = try await makeCoordinator(root: root)
        try await coordinator.addFolder(at: folder, mode: .sendOnly)
        let saved = try await store.load()
        XCTAssertEqual(saved.folders.first?.project, ProjectFolderSettings(savesGitHistory: true))
        XCTAssertEqual(ProjectDaemonURLProtocol.rulesOnDiskAtFirstPut(), true)
        let sent = try XCTUnwrap(ProjectDaemonURLProtocol.folder())
        XCTAssertEqual(sent["fsWatcherDelayS"] as? Double, 120)
        XCTAssertEqual(sent["fsWatcherTimeoutS"] as? Double, 1800)
    }

    /// DEC-0048: each folder on its own, in one group, and one that fails does
    /// not stop the others.
    func testAddingSeveralFoldersPutsThemInOneGroup() async throws {
        let root = TestScratch.makeDirectory()
        let folder = try makeProject(root)
        for path in ["App/build", "Music"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try Data("x".utf8).write(to: folder.appendingPathComponent("build/a.o"))
        let (coordinator, store) = try await makeCoordinator(root: root)
        let blue = SyncFolderGroup.defaults[4].id
        let failures = await coordinator.addFolders([
            FolderAddition(url: folder, groupID: blue, skipsOutput: true),
            FolderAddition(url: root.appendingPathComponent("Missing"), groupID: blue),
            FolderAddition(url: folder.appendingPathComponent("build"), groupID: blue),
            FolderAddition(url: root.appendingPathComponent("Music"), mode: .sendReceive, groupID: UUID())
        ])
        XCTAssertEqual(failures.map(\.name), ["Missing", "build"])
        XCTAssertFalse(failures.contains { $0.message.contains("/") }, "No path is shown")
        let saved = try await store.load().folders
        XCTAssertEqual(saved.map(\.name), ["App", "Music"])
        XCTAssertEqual(saved.map(\.groupID), [blue, nil])
        XCTAssertNotNil(saved.first?.groupChangedAt)
        XCTAssertEqual(saved.map(\.mode), [.sendOnly, .sendReceive])
        XCTAssertEqual(saved.first?.project, ProjectFolderSettings(skippedPaths: ["build"], savesGitHistory: true))
        XCTAssertNil(saved.last?.project)
        XCTAssertEqual(ProjectDaemonURLProtocol.rulesOnDiskAtFirstPut(), true)
    }

    func testAcceptingSeveralFoldersUsesCopiesAlreadyHere() async throws {
        let root = TestScratch.makeDirectory()
        let existing = try makeProject(root)
        try Data("*.log\n".utf8).write(to: existing.appendingPathComponent(".stignore"))
        let (coordinator, store) = try await makeCoordinator(root: root)
        func offer(_ id: String, _ name: String) -> PendingFolder {
            PendingFolder(syncthingFolderID: id, name: name, offeredBySyncthingDeviceID: "PEER")
        }
        let failures = await coordinator.acceptFolders([
            FolderAcceptance(folder: offer("offered-app", "App"), destination: existing, mode: .sendReceive, isProject: false),
            FolderAcceptance(folder: offer("offered-app", "Again"), destination: root.appendingPathComponent("Again"), isProject: true),
            FolderAcceptance(folder: offer("offered-new", "New"), destination: root.appendingPathComponent("New"), isProject: true)
        ])
        let saved = try await store.load().folders
        XCTAssertTrue(saved.contains { $0.syncthingFolderID == "offered-app" && $0.localURL?.lastPathComponent == "App" })
        XCTAssertTrue(saved.contains { $0.syncthingFolderID == "offered-new" })
        XCTAssertFalse(saved.contains { $0.localURL?.lastPathComponent == "Again" })
        XCTAssertEqual(failures.map(\.name), ["Again"])
        for record in saved {
            XCTAssertEqual(record.project, ProjectFolderSettings(), "The device that added a project saves its history")
        }
        let rules = try String(contentsOf: existing.appendingPathComponent(".stignore"), encoding: .utf8)
        XCTAssertTrue(rules.contains("\n.git\n") && rules.hasSuffix("*.log\n"))
        XCTAssertEqual(ProjectDaemonURLProtocol.rulesOnDiskAtFirstPut(), true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Again").path), "Nothing is left of a refused folder")
    }

    func testRefreshRestoresRulesAndKeepsTheOwnersLines() async throws {
        let root = TestScratch.makeDirectory()
        let folder = try makeProject(root)
        ProjectDaemonURLProtocol.set(ignores: ["*.log"])
        let (coordinator, _) = try await makeCoordinator(root: root, records: [record(folder)])
        try await coordinator.synchronize()
        let lines = ProjectDaemonURLProtocol.ignores()
        XCTAssertTrue(lines.contains(".git"))
        XCTAssertEqual(lines.last, "*.log")
    }

    func testAHeldFolderStaysPausedThroughRefreshUntilTheOwnerSyncsNow() async throws {
        let root = TestScratch.makeDirectory()
        let item = record(try makeProject(root))
        let (coordinator, store) = try await makeCoordinator(root: root, records: [item])
        try store.holds.acquire(folder: item.id, session: "s", agent: "Claude Code")
        try await coordinator.synchronize()
        XCTAssertEqual(ProjectDaemonURLProtocol.folder()?["paused"] as? Bool, true)
        var shown = await coordinator.snapshot().folders.first
        XCTAssertEqual(shown?.agentHold, SyncFolderAgentHold(agents: ["Claude Code"], isPausedByOwner: false))
        var saved = try await store.load()
        XCTAssertEqual(saved.folders.first?.isPaused, false, "The owner's own pause is untouched")

        try await coordinator.setFolderPaused(folderID: item.id, paused: false)
        XCTAssertEqual(ProjectDaemonURLProtocol.folder()?["paused"] as? Bool, false)
        XCTAssertEqual(ProjectDaemonURLProtocol.folder()?["fsWatcherDelayS"] as? Double, 120, "Resuming keeps the quiet time")
        XCTAssertFalse(store.holds.isHeld(item.id))
        shown = await coordinator.snapshot().folders.first
        XCTAssertNil(shown?.agentHold)
        saved = try await store.load()
        XCTAssertEqual(saved.folders.first?.isPaused, false)
    }

    func testTurningProjectOffRemovesOnlyOurRulesAndSelectiveFoldersRefuse() async throws {
        let root = TestScratch.makeDirectory()
        let item = record(try makeProject(root))
        ProjectDaemonURLProtocol.set(ignores: ["*.log"])
        let (coordinator, store) = try await makeCoordinator(root: root, records: [item])
        try await coordinator.synchronize()
        try await coordinator.setProjectSettings(folderID: item.id, settings: nil)
        XCTAssertEqual(ProjectDaemonURLProtocol.ignores(), ["*.log"])
        XCTAssertEqual(ProjectDaemonURLProtocol.folder()?["fsWatcherDelayS"] as? Double ?? 10, 10)
        let saved = try await store.load()
        XCTAssertNil(saved.folders.first?.project)

        _ = try await store.update { $0.folders[0].isSelective = true }
        do {
            try await coordinator.setProjectSettings(folderID: item.id, settings: ProjectFolderSettings())
            XCTFail("Expected a refusal")
        } catch SyncConfigurationError.selectiveProjectFolder {}
    }
}

private actor ProjectServiceManager: BackgroundSyncServiceManaging {
    func state() async -> BackgroundServiceState { .running }
    func setEnabled(_ enabled: Bool) async throws { _ = enabled }
    func runtime() async throws -> SyncthingRuntimeInfo {
        SyncthingRuntimeInfo(apiBaseURL: URL(string: "http://127.0.0.1:18388")!, apiKey: "project-test-api-key",
                             processIdentifier: nil, version: "v2.1.2", startedAt: Date(), syncPort: nil)
    }
    func openApprovalSettings() async {}
}

private final class ProjectDaemonURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var stored: [String: Any]?
    private static var lines: [String] = []
    private static var rulesAtFirstPut: Bool?

    static func reset() { lock.withLock { stored = nil; lines = []; rulesAtFirstPut = nil } }
    static func set(ignores: [String]) { lock.withLock { lines = ignores } }
    static func ignores() -> [String] { lock.withLock { lines } }
    static func folder() -> [String: Any]? { lock.withLock { stored } }
    static func rulesOnDiskAtFirstPut() -> Bool? { lock.withLock { rulesAtFirstPut } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        var sent = request.httpBody ?? Data()
        if sent.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { sent.append(buffer, count: count) }
        }
        var status = 200
        var body = Data("{}".utf8)
        Self.lock.withLock {
            switch (request.httpMethod ?? "GET", url.path) {
            case ("GET", "/rest/system/status"):
                body = Data(#"{"myID":"AIBAEAQ-CAIBAEC-AQCAIBA-EAQCAIA-BAEAQCA-IBAEAQC-CAIBAEA-QCAIBA7"}"#.utf8)
            case ("GET", "/rest/system/version"): body = Data(#"{"version":"v2.1.2"}"#.utf8)
            case ("GET", "/rest/config/devices"): body = Data("[]".utf8)
            case ("GET", "/rest/system/connections"): body = Data(#"{"connections":{}}"#.utf8)
            case ("GET", "/rest/cluster/pending/devices"), ("GET", "/rest/cluster/pending/folders"): break
            case ("GET", "/rest/config/folders"):
                body = try! JSONSerialization.data(withJSONObject: Self.stored.map { [$0] } ?? [])
            case ("PUT", let path) where path.hasPrefix("/rest/config/folders/"):
                let folder = try! JSONSerialization.jsonObject(with: sent) as! [String: Any]
                if Self.rulesAtFirstPut == nil {
                    let file = URL(fileURLWithPath: folder["path"] as! String).appendingPathComponent(".stignore")
                    Self.rulesAtFirstPut = (try? String(contentsOf: file, encoding: .utf8))?.contains("\n.git\n") ?? false
                }
                Self.stored = folder
            case ("GET", "/rest/db/ignores"):
                body = try! JSONSerialization.data(withJSONObject: ["ignore": Self.lines])
            case ("POST", "/rest/db/ignores"):
                Self.lines = try! JSONDecoder().decode(SyncthingIgnorePatternsDTO.self, from: sent).ignore
                body = sent
            case ("POST", "/rest/db/scan"), ("PUT", _), ("PATCH", _): break
            default: status = 503
            }
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
#endif
