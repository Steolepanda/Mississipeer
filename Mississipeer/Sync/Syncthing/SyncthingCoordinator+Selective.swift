import Foundation
import PeerSyncKit

extension SyncthingCoordinator {
    // MARK: Selective sync (DEC-0031)

    /// Keeps each selective folder's ignore patterns equal to its saved
    /// selection, so a restart, reinstall or hand edit cannot leave the daemon
    /// downloading something nobody chose. Folders that are not selective are
    /// left alone.
    func reconcileSelectiveIgnores(_ configuration: SyncConfiguration) async {
        for var record in configuration.folders where record.isSelective && !record.isControlFolder {
            guard !onlineOnlyOperationsInFlight.contains(record.id) else { continue }
            if !record.pendingOnlineOnlyPaths.isEmpty {
                // A removal did not finish (the app quit or crashed). Choose its
                // paths again so no file is left here that has stopped syncing.
                guard let recovered = try? await restoreSelection(folderID: record.id, paths: record.pendingOnlineOnlyPaths) else { continue }
                record = recovered
            }
            let expected = SelectiveIgnorePatterns.patterns(selectedPaths: record.selectedPaths, onlineOnlyPaths: record.onlineOnlyPaths)
            guard let current = try? await client.loadIgnores(folderID: record.syncthingFolderID),
                  current.ignore != expected else { continue }
            _ = try? await client.setIgnores(folderID: record.syncthingFolderID, patterns: expected)
        }
    }

    func remoteEntries(folderID: UUID, directory: String) async throws -> [RemoteFolderEntry] {
        let record = try await folderRecord(id: folderID)
        if !directory.isEmpty, !SelectiveIgnorePatterns.isValid(directory) { throw SyncthingAPIError.invalidRelativePath }
        let entries = try await client.browse(folderID: record.syncthingFolderID, prefix: directory.isEmpty ? nil : directory, levels: 0)
        var result: [RemoteFolderEntry] = entries.compactMap { entry in
            guard !entry.name.isEmpty, !entry.name.hasPrefix("."), !entry.name.contains("/") else { return nil }
            let path = directory.isEmpty ? entry.name : "\(directory)/\(entry.name)"
            return RemoteFolderEntry(
                relativePath: path,
                name: entry.name,
                isDirectory: entry.type == "FILE_INFO_TYPE_DIRECTORY",
                byteCount: entry.size ?? 0,
                modifiedAt: entry.modTime
            )
        }
        await addTransferStates(to: &result, record: record)
        return result
    }

    /// Fills in where each wanted item that is not on this device stands:
    /// downloading now, queued, or waiting for a device that has it (DEC-0015).
    /// Bounded: the need list is read up to 5 pages of 200, and per-file holder
    /// lookups stop after 40; beyond that, folder connectivity decides.
    private func addTransferStates(to entries: inout [RemoteFolderEntry], record: ManagedSyncFolderRecord) async {
        let root = record.localURL
        let wanted = entries.indices.filter { index in
            let path = entries[index].relativePath
            let isWanted = !record.isSelective || SelectiveIgnorePatterns.isSelected(
                path, selected: record.selectedPaths, onlineOnly: record.onlineOnlyPaths
            ) || (entries[index].isDirectory && record.selectedPaths.contains { $0.hasPrefix(path + "/") })
            guard isWanted else { return false }
            guard let root else { return true }
            return !FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
        }
        guard !wanted.isEmpty else { return }
        var inProgress = Set<String>()
        var queued = Set<String>()
        for page in 1...5 {
            guard let need = try? await client.need(folderID: record.syncthingFolderID, page: page, perPage: 200) else { break }
            inProgress.formUnion(need.progress.map(\.name))
            queued.formUnion((need.queued + need.rest).map(\.name))
            if need.allEntries.count < 200 { break }
        }
        let connected = Set((try? await client.connections())?.connections.filter { $0.value.connected }.keys.map { $0 } ?? [])
        let folderPeers = Set(record.sharedWithSyncthingDeviceIDs)
        let folderHasConnectedPeer = folderPeers.isEmpty ? !connected.isEmpty : !connected.isDisjoint(with: folderPeers)
        var lookups = 0
        for index in wanted {
            let path = entries[index].relativePath
            if entries[index].isDirectory {
                if inProgress.contains(where: { $0.hasPrefix(path + "/") }) {
                    entries[index].transfer = .downloading
                } else {
                    entries[index].transfer = folderHasConnectedPeer ? .queued : .waitingForDevice
                }
                continue
            }
            if inProgress.contains(path) {
                entries[index].transfer = .downloading
            } else if lookups < 40, queued.contains(path) || folderHasConnectedPeer {
                lookups += 1
                let holders = (try? await client.fileInfo(folderID: record.syncthingFolderID, relativePath: path))?
                    .availability?.map(\.id) ?? []
                entries[index].transfer = connected.isDisjoint(with: holders) ? .waitingForDevice : .queued
            } else {
                entries[index].transfer = folderHasConnectedPeer ? .queued : .waitingForDevice
            }
        }
    }

    func downloadItems(folderID: UUID, relativePaths: [String], prioritize: Bool) async throws {
        let paths = relativePaths.filter(SelectiveIgnorePatterns.isValid)
        guard !paths.isEmpty else { throw SyncthingAPIError.invalidRelativePath }
        var record = try await folderRecord(id: folderID)
        if record.isSelective {
            let configuration = try await configurationStore.update { latest in
                guard let index = latest.folders.firstIndex(where: { $0.id == folderID }) else {
                    throw SyncConfigurationError.missingFolder
                }
                let next = SelectiveIgnorePatterns.choosing(
                    paths, selected: latest.folders[index].selectedPaths, onlineOnly: latest.folders[index].onlineOnlyPaths
                )
                latest.folders[index].selectedPaths = next.selected
                latest.folders[index].onlineOnlyPaths = next.onlineOnly
            }
            guard let updated = configuration.folders.first(where: { $0.id == folderID }) else { throw SyncConfigurationError.missingFolder }
            record = updated
            _ = try await client.setIgnores(
                folderID: record.syncthingFolderID,
                patterns: SelectiveIgnorePatterns.patterns(selectedPaths: record.selectedPaths, onlineOnlyPaths: record.onlineOnlyPaths)
            )
        }
        if prioritize {
            // The daemon needs a moment to queue newly un-ignored files; a
            // prioritised item that is not queued yet is retried once.
            for path in paths.reversed() where !(try await prioritizeQueued(record: record, path: path)) {
                try? await client.scan(folderID: record.syncthingFolderID)
                try await Task.sleep(for: .seconds(1))
                _ = try await prioritizeQueued(record: record, path: path)
            }
        }
        await refresh()
    }

    /// Selective off: every file in the folder downloads. The device counts as
    /// a full copy again only once everything is here (DEC-0060).
    func downloadEverything(folderID: UUID) async throws {
        let record = try await folderRecord(id: folderID)
        guard record.isSelective else { return }
        _ = try await configurationStore.update { latest in
            guard let index = latest.folders.firstIndex(where: { $0.id == folderID }) else {
                throw SyncConfigurationError.missingFolder
            }
            latest.folders[index].isSelective = false
            latest.folders[index].onlineOnlyPaths = []
            latest.folders[index].isRestoringFullCopy = true
            latest.folders[index].selectiveReadyAt = nil
        }
        _ = try await client.setIgnores(folderID: record.syncthingFolderID, patterns: [])
        await refresh()
    }

    /// Removes this device's copy of chosen items, which stay on the other
    /// devices and become online only (DEC-0032). Fails with nothing changed if
    /// any file's copy is not safe to remove; see `SelectiveEviction`.
    func makeOnlineOnly(folderID: UUID, relativePaths: [String]) async throws {
        let root = try await folderRecord(id: folderID).localURL
        // The whole folder is asked for by its top-level items, so that files
        // added later still sync.
        let requested = relativePaths.flatMap { path in
            path == SelectiveIgnorePatterns.wholeFolder ? SelectiveEviction.topLevelNames(in: root) : [path]
        }.filter(SelectiveIgnorePatterns.isValid)
        guard !requested.isEmpty else { throw SyncthingAPIError.invalidRelativePath }
        guard !onlineOnlyOperationsInFlight.contains(folderID) else { throw SelectiveEvictionError.busy }
        onlineOnlyOperationsInFlight.insert(folderID)
        defer { onlineOnlyOperationsInFlight.remove(folderID) }

        let record = try await folderRecord(id: folderID)
        guard record.isSelective else { throw SelectiveEvictionError.notSelective }
        guard record.mode != .sendOnly else { throw SelectiveEvictionError.sourceFolder }
        if let readyAt = record.selectiveReadyAt, readyAt > ShareMemberList.milliseconds(Date()) {
            throw SelectiveEvictionError.settling
        }
        guard let root = record.localURL else { throw SyncConfigurationError.missingFolder }
        let status = try await client.folders().first { $0.id == record.syncthingFolderID }
        guard status?.paused != true, !record.isPaused else { throw SelectiveEvictionError.paused }
        // Only paths that download now, or directories with something chosen
        // inside; the rest are already online only.
        let paths = requested.filter { path in
            SelectiveIgnorePatterns.isSelected(path, selected: record.selectedPaths, onlineOnly: record.onlineOnlyPaths)
                || record.selectedPaths.contains { $0.hasPrefix(path + "/") }
        }
        guard !paths.isEmpty else { return }
        let localDeviceID = try await client.systemStatus().myID
        // Only devices known to keep the whole folder count (DEC-0032, DEC-0060).
        let configuration = try await configurationStore.load()
        let trusted = FolderCopyAnnouncement.trustedHolders(
            of: record, sources: Self.shareSources(of: folderID, in: configuration), pending: try await client.pendingFolders()
        )
        guard !trusted.isEmpty else { throw SelectiveEvictionError.noSource }

        // 1. Check every local copy before changing anything. A file that is
        //    open, has unsynced changes, or is not on the source is kept and stays
        //    chosen; the rest can go. Nothing changes if every file must stay.
        let allFiles = try await Task.detached(priority: .userInitiated) {
            try SelectiveEviction.localFiles(under: paths, root: root)
        }.value
        var removalLeases: [SelectiveFileRemovalLease] = []
        defer { for lease in removalLeases { lease.release() } }
        var leased: [SelectiveEviction.LocalFile] = []
        var kept: [(file: SelectiveEviction.LocalFile, reason: SelectiveEvictionError)] = []
        if let libraryID = record.libraryID {
            for file in allFiles {
                if let lease = await SelectiveFileUseLeaseRegistry.shared.beginRemoval(
                    libraryID: libraryID, relativePath: file.relativePath
                ) {
                    removalLeases.append(lease)
                    leased.append(file)
                } else {
                    kept.append((file, .inUse(file.url.lastPathComponent)))
                }
            }
        } else {
            leased = allFiles
        }
        let checked = try await SelectiveEviction.partition(
            leased, folderID: record.syncthingFolderID, localDeviceID: localDeviceID, trustedHolders: trusted, daemon: client
        )
        kept += checked.kept
        let files = checked.removable
        if files.isEmpty, let first = kept.first { throw first.reason }
        let keptPaths = kept.map(\.file.relativePath)

        // 2. Record the intent, then ignore the paths, choosing kept files again
        //    with deeper rules so they keep syncing.
        let updated = try await updateOnlineOnly(folderID: folderID) { latest in
            var next = SelectiveIgnorePatterns.makingOnlineOnly(paths, selected: latest.selectedPaths, onlineOnly: latest.onlineOnlyPaths)
            if !keptPaths.isEmpty {
                next = SelectiveIgnorePatterns.choosing(keptPaths, selected: next.selected, onlineOnly: next.onlineOnly)
            }
            latest.selectedPaths = next.selected
            latest.onlineOnlyPaths = next.onlineOnly
            latest.pendingOnlineOnlyPaths = Array(Set(latest.pendingOnlineOnlyPaths + paths)).sorted()
        }
        do {
            _ = try await client.setIgnores(
                folderID: record.syncthingFolderID,
                patterns: SelectiveIgnorePatterns.patterns(selectedPaths: updated.selectedPaths, onlineOnlyPaths: updated.onlineOnlyPaths)
            )
            // 3. Wait until the engine records every file as ignored.
            try await SelectiveEviction.waitUntilRecordedAsIgnored(
                files, folderID: record.syncthingFolderID, scanPaths: paths, daemon: client
            )
        } catch {
            _ = try? await restoreSelection(folderID: folderID, paths: paths)
            throw (error as? SelectiveEvictionError) ?? SelectiveEvictionError.notConfirmed
        }

        // 4. Keep their Media rows and playback positions, then remove the
        // copies that have not changed; choose any that did again.
        if let libraryID = record.libraryID {
            await indexer.markOnlineOnly(libraryID: libraryID, relativePaths: files.map(\.relativePath))
        }
        let changed = await Task.detached(priority: .userInitiated) { () -> [String] in
            let changed = SelectiveEviction.removeUnchanged(files)
            SelectiveEviction.removeEmptyDirectories(under: paths, root: root)
            return changed
        }.value
        _ = try await updateOnlineOnly(folderID: folderID) { latest in
            if !changed.isEmpty {
                let next = SelectiveIgnorePatterns.choosing(changed, selected: latest.selectedPaths, onlineOnly: latest.onlineOnlyPaths)
                latest.selectedPaths = next.selected
                latest.onlineOnlyPaths = next.onlineOnly
            }
            latest.pendingOnlineOnlyPaths.removeAll { paths.contains($0) }
        }
        if !changed.isEmpty {
            let latest = try await folderRecord(id: folderID)
            _ = try? await client.setIgnores(
                folderID: record.syncthingFolderID,
                patterns: SelectiveIgnorePatterns.patterns(selectedPaths: latest.selectedPaths, onlineOnlyPaths: latest.onlineOnlyPaths)
            )
        }
        if let libraryID = record.libraryID { await indexer.rescan(libraryID: libraryID) }
        await refresh()
        if !changed.isEmpty { throw SelectiveEvictionError.changedDuringRemoval(changed.count) }
        if let first = kept.first {
            throw SelectiveEvictionError.keptSome(count: kept.count, reason: first.reason.errorDescription ?? "")
        }
    }

    /// Chooses `paths` again and clears them from the pending removals, then
    /// applies the patterns. Used to undo a removal that did not finish.
    private func restoreSelection(folderID: UUID, paths: [String]) async throws -> ManagedSyncFolderRecord {
        let record = try await updateOnlineOnly(folderID: folderID) { latest in
            let next = SelectiveIgnorePatterns.choosing(paths, selected: latest.selectedPaths, onlineOnly: latest.onlineOnlyPaths)
            latest.selectedPaths = next.selected
            latest.onlineOnlyPaths = next.onlineOnly
            latest.pendingOnlineOnlyPaths.removeAll { paths.contains($0) }
        }
        _ = try await client.setIgnores(
            folderID: record.syncthingFolderID,
            patterns: SelectiveIgnorePatterns.patterns(selectedPaths: record.selectedPaths, onlineOnlyPaths: record.onlineOnlyPaths)
        )
        return record
    }

    private func updateOnlineOnly(
        folderID: UUID, _ change: (inout ManagedSyncFolderRecord) -> Void
    ) async throws -> ManagedSyncFolderRecord {
        let configuration = try await configurationStore.update { latest in
            guard let index = latest.folders.firstIndex(where: { $0.id == folderID }) else {
                throw SyncConfigurationError.missingFolder
            }
            change(&latest.folders[index])
        }
        guard let record = configuration.folders.first(where: { $0.id == folderID }) else { throw SyncConfigurationError.missingFolder }
        return record
    }

    /// Moves a queued file, or every queued file under a directory, to the
    /// front of the download queue. Returns whether anything was queued.
    /// Syncthing's priority call reorders single files only, so a directory
    /// is expanded from the need list (bounded to its first pages).
    private func prioritizeQueued(record: ManagedSyncFolderRecord, path: String) async throws -> Bool {
        var matches: [String] = []
        for page in 1...10 {
            let need = try await client.need(folderID: record.syncthingFolderID, page: page, perPage: 200)
            let entries = need.allEntries
            matches += entries.map(\.name).filter { $0 == path || $0.hasPrefix(path + "/") }
            if entries.count < 200 { break }
        }
        // Each call moves a file to the front, so go backwards to keep the
        // folder's own order among the prioritised files.
        for name in matches.prefix(500).reversed() {
            _ = try await client.prioritize(folderID: record.syncthingFolderID, relativePath: name)
        }
        return !matches.isEmpty
    }

    func folderRecord(id: UUID) async throws -> ManagedSyncFolderRecord {
        guard let record = try await configurationStore.load().folders.first(where: { $0.id == id }) else {
            throw SyncConfigurationError.missingFolder
        }
        return record
    }
}
