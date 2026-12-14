import Foundation

extension SyncthingCoordinator {
    /// Private mode (DEC-0033). The flag is device-local and never reaches the
    /// engine's sharing, ignore patterns or peers. On iPhone and iPad the folder
    /// also moves by rename between `Documents/Mississipeer` (listed in Files)
    /// and the private root under `Library/` (listed nowhere). The engine folder
    /// is paused across the move; a folder whose path is briefly missing has no
    /// `.stfolder` marker, which Syncthing treats as an error, never as deletions.
    func setFolderPrivate(folderID: UUID, isPrivate: Bool) async throws {
        let configuration = try await configurationStore.load()
        guard let record = configuration.folders.first(where: { $0.id == folderID && !$0.isControlFolder }) else {
            throw SyncConfigurationError.missingFolder
        }
        guard record.isPrivate != isPrivate || record.pendingPrivacyMoveURL != nil else { return }
        #if os(iOS)
        if let source = record.localURL, ManagedFolderRoot.contains(source),
           ManagedFolderRoot.isInPrivateDirectory(source) != isPrivate {
            try await moveFolderForPrivacy(record, from: source, toPrivate: isPrivate)
            await refresh()
            return
        }
        #endif
        _ = try await configurationStore.update { latest in
            guard let index = latest.folders.firstIndex(where: { $0.id == folderID }) else {
                throw SyncConfigurationError.missingFolder
            }
            latest.folders[index].isPrivate = isPrivate
        }
        await refresh()
    }

    #if os(iOS)
    private func moveFolderForPrivacy(
        _ record: ManagedSyncFolderRecord,
        from source: URL,
        toPrivate: Bool
    ) async throws {
        let fileManager = FileManager.default
        let target = try ManagedFolderRoot.relocationTarget(for: source, toPrivate: toPrivate, fileManager: fileManager)
        // 1. Record the intent, so an interrupted move is resolved at launch.
        _ = try await configurationStore.update { latest in
            guard let index = latest.folders.firstIndex(where: { $0.id == record.id }) else {
                throw SyncConfigurationError.missingFolder
            }
            latest.folders[index].pendingPrivacyMoveURL = target
        }
        // 2. Pause the engine's folder. Without a running engine there is
        //    nothing to pause; the next reconcile pushes the new path.
        var engineFolder = try? await rawFolder(for: record)
        if var paused = engineFolder {
            paused.paused = true
            Self.applyManagedPullOrder(to: &paused)
            do { try await client.putFolder(paused) } catch { engineFolder = nil }
        }
        // 3. Move by rename: one atomic step on the same volume, contents and
        //    the backup flag unchanged.
        do {
            try fileManager.moveItem(at: source, to: target)
        } catch {
            _ = try? await configurationStore.update { latest in
                guard let index = latest.folders.firstIndex(where: { $0.id == record.id }) else { return }
                latest.folders[index].pendingPrivacyMoveURL = nil
            }
            if engineFolder != nil { try? await putFolder(record) }
            throw error
        }
        // 4. Commit the new location and flag, then point the engine at it with
        //    the folder's own pause state.
        let updated = try await configurationStore.update { latest in
            guard let index = latest.folders.firstIndex(where: { $0.id == record.id }) else {
                throw SyncConfigurationError.missingFolder
            }
            latest.folders[index].localURL = target
            latest.folders[index].isPrivate = toPrivate
            latest.folders[index].pendingPrivacyMoveURL = nil
        }
        if let moved = updated.folders.first(where: { $0.id == record.id }) {
            if engineFolder != nil { try? await putFolder(moved) }
            if let libraryID = moved.libraryID { await indexer.relocateLibrary(id: libraryID, to: target) }
        }
    }

    /// Finishes or abandons a privacy move cut short by a crash or kill. The
    /// folder is wherever its directory actually is; privacy follows location.
    func recoverInterruptedPrivacyMoves() async {
        guard let configuration = try? await configurationStore.load() else { return }
        let fileManager = FileManager.default
        for record in configuration.folders {
            guard let target = record.pendingPrivacyMoveURL else { continue }
            let source = record.localURL
            let sourceExists = source.map { fileManager.fileExists(atPath: $0.path) } ?? false
            let targetExists = fileManager.fileExists(atPath: target.path)
            let moved = !sourceExists && targetExists && ManagedFolderRoot.contains(target)
            _ = try? await configurationStore.update { latest in
                guard let index = latest.folders.firstIndex(where: { $0.id == record.id }) else { return }
                if moved {
                    latest.folders[index].localURL = target
                    latest.folders[index].isPrivate = ManagedFolderRoot.isInPrivateDirectory(target)
                }
                latest.folders[index].pendingPrivacyMoveURL = nil
            }
            if moved, let libraryID = record.libraryID {
                await indexer.relocateLibrary(id: libraryID, to: target)
            }
        }
    }
    #endif
}
